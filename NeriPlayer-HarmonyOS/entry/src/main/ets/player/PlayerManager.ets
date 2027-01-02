// SPDX-License-Identifier: GPL-3.0
// Ported from the Android upstream project NeriPlayer (github.com/cwuom/NeriPlayer).

import { media } from '@kit.MediaKit';
import { AnnualSoundtrackCore, AnnualTransport, AnnualClip } from './annual/AnnualSoundtrackCore';
import { audio } from '@kit.AudioKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { Logger } from '../app/Logger';
import { SongItem } from '../model/SongItem';
import { QueueState } from '../model/QueueState';
import { MusicPlatform } from '../model/MusicPlatform';
import { stableKeyOf } from '../model/SongIdentity';
import { StreamResolver } from '../network/StreamResolver';
import { playbackHeaders } from './annual/PlaybackSource';
import { DownloadEngine } from '../download/DownloadEngine';
import { DownloadStorage } from '../download/DownloadStorage';
import { HistoryRepository } from '../data/HistoryRepository';
import { PlaybackStatsRepository } from '../data/PlaybackStatsRepository';
import { PlaybackStateRepository } from '../data/PlaybackStateRepository';
import { AppPreferences } from '../data/AppPreferences';
import {
  PersistedPlaybackState,
  filterPersistedShufflePlan,
  validateShuffleFuture,
  validateShufflePlan
} from '../model/PersistedPlaybackState';
import { ShuffleTasteRepository } from '../data/ShuffleTasteRepository';
import {
  albumKey,
  DepartureTasteOutcome,
  primaryArtistKey,
  resolveDepartureTasteOutcome
} from './queue/ShuffleTaste';
import {
  ShuffleCandidate,
  ShuffleRng,
  buildWeightedShuffleOrder,
  pickInsertSlot,
  pickWeightedStartIndex
} from './queue/WeightedShufflePlanner';
import { AVSessionManager, SessionControlListener } from './AVSessionManager';
import { AutoSongMatcher, AutoMatchPlaybackEnv } from './AutoSongMatcher';
import { BackgroundTaskRunner } from './BackgroundTaskRunner';
import { CoverArtColorCache } from '../view/theme/CoverArtColorCache';
import { LyricLineTracker } from '../lyrics/LyricLineTracker';
import { LyricLine } from '../model/LyricLine';
import { LocalPlaylistRepository } from '../data/LocalPlaylistRepository';
import { window } from '@kit.ArkUI';
import { openLocalAudioSource, closeAudioFile } from './LocalAudioSource';
import { CastHost, CastPlaybackCoordinator, CastTrack } from './cast/CastPlaybackCoordinator';
import { CastPort, CastRouteEvents } from './cast/CastTypes';
import { CastSource, CastResource } from './cast/CastSource';
import { SettingsRepository } from '../data/SettingsRepository';
import { QueueEngine, TrackEndAction } from './queue/QueueEngine';
import {
  EnhancedShufflePlanContext,
  ListenTogetherShuffleSyncResult,
  applyListenTogetherShuffleSync,
  dropEnhancedShufflePlan,
  shouldDropEnhancedShufflePlan
} from './queue/EnhancedShufflePolicy';
import { AudioInterruptPolicy, InterruptAction, InterruptValues } from './AudioInterruptPolicy';
import { SleepTimer, SleepTimerMode } from './SleepTimer';
import { PlaybackConstants, PlaybackStatus, RepeatMode } from './PlaybackConstants';
import { effectivePlaybackRate, toPlaybackSpeedStep } from './PlaybackSpeedMap';
import { VolumeFader, FADE_IN_DURATION_MS, FADE_OUT_DURATION_MS } from './VolumeFader';
import { AvPlaylistBridge } from './AvPlaylistBridge';
import { advanceForceFor, peekNextIndex, shouldPrimeNext } from './AvPlaylistPolicy';
import { decideLoadFailureAction, LoadFailureAction } from './PlaybackFailurePolicy';
import { PlaybackStallDetector } from './PlaybackStallPolicy';
import { PlaybackCacheManager } from './PlaybackCacheManager';
import {
  resolveSongUrlOrWaitForAuthoritativeStream,
  retrySongUrlResolution
} from './SongUrlResolutionRetry';
import {
  ListenTogetherPlaybackCommand,
  ListenTogetherPlaybackCommandSource,
  createListenTogetherPlaybackCommand
} from '../listentogether/control/ListenTogetherPlaybackCommand';
import { shouldHoldListenTogetherPlaybackForSafetyPause } from '../listentogether/playback/ListenTogetherListenerSafetyPausePolicy';
import {
  shouldMuteListenTogetherListenerForAudioRouteLoss,
  shouldRestoreListenTogetherRouteMuteVolume,
  volumeWhileListenTogetherRouteMuted
} from '../listentogether/playback/ListenTogetherListenerSafetyPausePolicy';

/**
 * Reconciliation slack for the AVPlayer's reported duration: VBR/late-demux
 * re-estimates can drift a few hundred ms between reads, and re-publishing
 * each drift would churn AppStorage and the media session for no visible change.
 */
const DURATION_RECONCILE_TOLERANCE_MS = 300;

export interface PlayerListener {
  onSnapshotChanged(): void;
}

interface AnnualEnginePause {
  current: () => boolean;
  playRequested: boolean;
  restoreRevision: number;
}

/**
 * Resolved stream for one load chain: the player URL plus the download
 * catalog provenance. The caller commits `catalogKey` only after its own
 * generation check — assigning it inside the resolver would let a superseded
 * chain overwrite the live chain's key and make a later failure self-heal
 * delete the wrong download.
 */
interface ResolvedStream {
  url: string;
  catalogKey: string;
  /**
   * Upstream 89a8694c `SongUrlResult.WaitingForAuthoritativeStream`: a
   * listener waiting for the room link resolves to nothing — the load stays
   * pending until LINK_READY / the authoritative room state lands.
   */
  waitingForAuthoritativeStream?: boolean;
}

/** Bridges AutoSongMatcher back into the queue without a circular import at
 * call sites (loadSong hands it over fire-and-forget). */
class PlayerManagerAutoMatchEnv implements AutoMatchPlaybackEnv {
  isCurrentSong(candidate: SongItem): boolean {
    const current = PlayerManager.getCurrentSong();
    return current !== null && stableKeyOf(current) === stableKeyOf(candidate);
  }

  applyToPlayerQueue(updated: SongItem): void {
    PlayerManager.applySongMetadataUpdate(updated);
  }
}

/**
 * Observes transport commands issued by the local user. Remote-sync commands
 * are filtered out before delivery (upstream `emitPlaybackCommand`), so a
 * session manager never echoes the room's own decisions back into the room.
 */
export interface PlayerCommandListener {
  onPlaybackCommand(command: ListenTogetherPlaybackCommand): void;
}

/**
 * The questions the player asks back about the listen-together session, answered
 * by the session manager once one exists (and by nobody before that). Keeping the
 * seam here avoids player -> session imports: upstream reaches the session
 * singleton directly, which this port cannot do without a dependency cycle.
 */
export interface ListenTogetherPlaybackDelegate {
  isListenTogetherActive(): boolean;
  isCurrentUserController(): boolean;
  /** Upstream `shouldUseListenTogetherListenerSafetyPause()` against live state. */
  shouldUseListenerSafetyPause(): boolean;
  /** Upstream `SessionManager.resumeListenerAfterSafetyPause()`. */
  requestListenerSafetyResume(): void;
  /** Upstream `shouldWaitForListenTogetherAuthoritativeStream(song)`. */
  shouldWaitForAuthoritativeStream(song: SongItem): boolean;
  resolveAuthoritativeStreamUrls(song: SongItem): string[];
  /**
   * Upstream #359 `isListenTogetherAuthoritativeStreamConfirmedUnavailable(song)`:
   * the controller confirmed twice it cannot share a link for this track.
   */
  isAuthoritativeStreamConfirmedUnavailable(song: SongItem): boolean;
}

class PlayerControlListener implements SessionControlListener {
  onPlay(): void {
    // Upstream #359: the notification's play control restores the captured
    // volume when the listener is route-muted, mirroring the play button.
    if (PlayerManager.isListenTogetherAudioRouteMuteSuppressed()) {
      PlayerManager.restoreListenTogetherAudioRouteMute();
    }
    PlayerManager.play();
  }

  onPause(): void {
    PlayerManager.pause();
  }

  onStop(): void {
    PlayerManager.pause();
  }

  onNext(): void {
    PlayerManager.systemSkip(1);
  }

  onPrevious(): void {
    PlayerManager.systemSkip(-1);
  }

  onSeek(timeMs: number): void {
    PlayerManager.seekTo(timeMs);
  }

  onSpeed(speed: number): void {
    if (speed > 0) {
      PlayerManager.setSpeed(speed);
    }
  }

  onLoopMode(mode: RepeatMode): void {
    PlayerManager.setRepeatMode(mode);
  }

  onToggleFavorite(assetId: string): void {
    PlayerManager.toggleFavoriteByAssetId(assetId);
  }
}

/**
 * Playback core: queue, shuffle/repeat, stream resolution, failure recovery and
 * stats collection. Mirrors PlayerManager + AudioPlayerService in the Android app.
 */
export class PlayerManager {
  private static context: common.UIAbilityContext | null = null;
  private static player: media.AVPlayer | null = null;
  // Keeps the opened local audio file descriptor alive while AVPlayer reads it.
  private static localFile: fileIo.File | null = null;
  // Descriptor for the current local source, consumed by loadSong via the
  // player's fdSrc property (MediaSourceWithUrl cannot carry a raw fd).
  private static pendingLocalDescriptor: media.AVFileDescriptor | null = null;
  private static listeners: PlayerListener[] = [];
  private static queue: SongItem[] = [];
  private static engine: QueueEngine = new QueueEngine();
  // True only when the current track was drawn automatically from the planned
  // shuffle bag (not from user pick, previous/history, future or restore).
  private static shuffleSmartOrigin: boolean = false;
  // Bumped on every track selection; progressTrackToken records which
  // selection the current positionMs/durationMs belong to, so a departure
  // during a pending fade-out never settles the incoming track with the
  // previous track's progress.
  private static trackSelectionToken: number = 0;
  private static progressTrackToken: number = 0;
  // Transition setup alone does not mean the selected source ever played.
  private static startedTrackToken: number = -1;
  private static shuffleTasteLoadStarted: boolean = false;
  private static readonly shuffleProdRng: ShuffleRng = new ShuffleRng();
  private static speed: number = 1.0;
  private static status: PlaybackStatus = PlaybackStatus.IDLE;
  private static positionMs: number = 0;
  private static durationMs: number = 0;
  private static errorAttempts: number = 0;
  // Consecutive auto-skips after load failures, reset on every successful
  // start and on user-driven queue moves; bounds the skip path in
  // PlaybackFailurePolicy so a fully broken queue stops instead of wrapping.
  private static autoSkipFailures: number = 0;
  // Generation whose load failure is currently being recovered: the AVPlayer
  // error callback and the rejected load chain both report the same failure,
  // and handling it twice double-incremented the retry budget and raced two
  // recovery chains onto one AVPlayer.
  private static failureGeneration: number = -1;
  // Catalog provenance of the currently loaded fd:// source: a failure while
  // reading it means the local copy is broken and must be dropped (self-heal).
  private static catalogSourceKey: string = '';
  // The fd:// URL the key was committed with. The AVPlayer 'error' event
  // carries no source identity, so self-heal only fires when the error
  // surfaced against exactly this URL — a late error from a superseded load
  // must not delete the newer song's catalog row.
  private static catalogSourceUrl: string = '';
  /**
   * Supersession token for in-flight loads: listener state application can
   * trigger several loadSong calls in quick succession (join snapshot, then
   * LINK_READY, then a heartbeat re-seek), and two chains interleaving on the
   * one AVPlayer produced 5400102 "not idle, unsupport setMediaSource" churn
   * on device. A superseded chain stops at its next await and must not retry.
   */
  private static loadGeneration: number = 0;
  private static listenedMs: number = 0;
  private static lastTimeMs: number = 0;
  private static lastPublishMs: number = 0;
  // ---- Listen-together support surface (upstream PlayerManager fields) ----
  private static commandListeners: PlayerCommandListener[] = [];
  private static listenTogetherDelegate: ListenTogetherPlaybackDelegate | null = null;
  // Listener safety pause: set when an output-device loss pauses a pinned
  // listener; playback stays down until the room's authoritative resume.
  private static safetyPausePendingResume: boolean = false;
  private static safetyResumeInFlight: boolean = false;
  // A play has been issued but may not have been observed to start yet
  // (upstream `playWhenReadyFlow`). LOADING covers the same idea for stall
  // detection, but the applier needs the intent flag separately.
  private static playWhenReady: boolean = false;
  // Soft drift correction, upstream `listenTogetherSyncPlaybackRate`. API 24
  // quantizes AVPlayer speeds to fixed steps, so sub-step rates land on 1.00x;
  // the value is still tracked so the surface (and any future finer engine
  // path) behaves like upstream.
  private static listenTogetherSyncPlaybackRate: number = 1.0;
  // The stream URL the current song was last resolved to (upstream
  // `currentMediaUrlFlow`), used to detect stale controller-shared links.
  private static currentMediaUrl: string | null = null;
  // Position restored from disk, consumed by the first play() after restore.
  private static restoredPositionMs: number = 0;
  private static persistTimer: number = -1;
  private static lastProgressPersistMs: number = 0;
  // Auto-resume intent: set when the system force-paused us transiently and
  // we were playing; cleared by permanent loss, device unplug or user pause.
  private static resumeOnFocusRegain: boolean = false;
  private static sleepTimer: SleepTimer = new SleepTimer(
    () => Date.now(),
    undefined,
    () => {
      PlayerManager.pause();
    },
    () => {
      PlayerManager.publishSleepState();
    }
  );
  // Volume fade behind play/pause/track-switch. Every interpolated step is
  // routed into the live AVPlayer through the applier below.
  private static volumeFader: VolumeFader = new VolumeFader(
    (volume: number) => {
      PlayerManager.applyPlayerVolume(volume);
    },
    () => Date.now()
  );
  // Supersession token for fade-out pauses: play() and loadSong() bump it so
  // a stale fade completion can never pause freshly started playback.
  private static pauseGeneration: number = 0;

  private static cast: CastPlaybackCoordinator | null = null;
  private static castSource: CastSource | null = null;
  private static castUrl: string = '';
  private static castRate: number = 1;
  private static castReturnToken: number = -1;
  private static automaticReturnLoad: number = -1;
  private static sessionGeneration: number = 0;
  private static shutdownBarrier: Promise<void> | null = null;
  private static castConfirmedMs: number = 0;
  private static statsKey: string = '';
  private static lastSkip: number = 0;
  private static lastDelta: number = 0;
  private static localSilence: Promise<void> = Promise.resolve();

  static isCasting(): boolean {
    return PlayerManager.cast?.active() ?? false;
  }

  static returnFromCast(): Promise<boolean> {
    if (!PlayerManager.isCasting() && AppStorage.get<string>(PlaybackConstants.CAST_PHASE) === 'connecting') {
      return AVSessionManager.stopCast().then((): boolean => !PlayerManager.isCasting() &&
        AppStorage.get<string>(PlaybackConstants.CAST_PHASE) !== 'connecting');
    }
    return PlayerManager.cast?.leave(true) ?? Promise.resolve(true);
  }

  static cancelCast(): Promise<boolean> {
    if (!PlayerManager.isCasting()) {
      return PlayerManager.returnFromCast();
    }
    return PlayerManager.cast?.leave(false) ?? Promise.resolve(true);
  }

  static systemSkip(delta: number): void {
    const now = Date.now();
    if (PlayerManager.isCasting()) {
      if (PlayerManager.lastDelta === delta && now - PlayerManager.lastSkip < 350) {
        return;
      }
      PlayerManager.lastSkip = now;
      PlayerManager.lastDelta = delta;
    }
    if (delta > 0) {
      void PlayerManager.next(false);
    } else {
      void PlayerManager.previous();
    }
  }

  private static castProblem(kind: string): void {
    const context = PlayerManager.context;
    if (context === null) {
      return;
    }
    let message: Resource = $r('app.string.cast_error');
    if (kind === 'seek') {
      message = $r('app.string.cast_seek_unsupported');
    } else if (kind === 'speed') {
      message = $r('app.string.cast_speed_unsupported');
    } else if (kind === 'disconnect') {
      message = $r('app.string.cast_disconnected');
    } else if (kind === 'source' && PlayerManager.getCurrentSong()?.platform === MusicPlatform.LOCAL) {
      message = $r('app.string.cast_local_unavailable');
    }
    window.getLastWindow(context).then((target: window.Window) => {
      target.getUIContext().getPromptAction().showToast({ message: message });
    }).catch(() => Logger.warn('Cast feedback unavailable'));
  }

  private static castPhase(name: string, device: string, progress: number): void {
    if (name === 'connecting') {
      AnnualSoundtrackCore.interrupt();
    }
    AppStorage.setOrCreate(PlaybackConstants.CAST_DEVICE, device);
    AppStorage.setOrCreate(PlaybackConstants.CAST_PROGRESS, progress);
    AppStorage.setOrCreate(PlaybackConstants.CAST_PHASE, name);
  }

  private static initCast(context: common.UIAbilityContext, generation: number): void {
    const active = (): boolean => generation === PlayerManager.sessionGeneration;
    AppStorage.setOrCreate(PlaybackConstants.CAST_AVAILABLE, false);
    PlayerManager.castPhase('local', '', -1);
    const source = new CastSource(context.cacheDir);
    PlayerManager.castSource = source;
    source.sweep();
    const host: CastHost = {
      valid: (selection: number): boolean => active() && selection === PlayerManager.trackSelectionToken &&
        !PlayerManager.isListenTogetherActive() && PlayerManager.context === context,
      cancelSource: (): void => source.cancel(),
      // Disposal still owns the old route while UI callbacks are retired.
      stopRoute: (): Promise<void> => PlayerManager.cast === cast ? AVSessionManager.stopCast() : Promise.resolve(),
      phase: (name: string, device: string, progress: number): void => {
        if (active()) {
          PlayerManager.castPhase(name, device, progress);
        }
      },
      capabilities: (seek: boolean, speed: boolean): void => {
        if (!active()) {
          return;
        }
        AppStorage.setOrCreate(PlaybackConstants.CAST_CAN_SEEK, seek);
        AppStorage.setOrCreate(PlaybackConstants.CAST_CAN_SPEED, speed);
      },
      playback: (playing: boolean): void => {
        if (active()) {
          PlayerManager.castPlayback(playing);
        }
      },
      progress: PlayerManager.castProgress,
      skip: PlayerManager.systemSkip,
      end: (): void => {
        PlayerManager.flushPlaybackStatsAsync();
        void PlayerManager.handleCompletion();
      },
      local: (ms: number, resume: boolean, unexpected: boolean): void => {
        if (active()) {
          PlayerManager.resumeLocal(ms, resume, unexpected);
        }
      },
      problem: (kind: string): void => {
        if (active()) {
          PlayerManager.castProblem(kind);
        }
      }
    };
    const cast = new CastPlaybackCoordinator(host);
    PlayerManager.cast = cast;
    const events: CastRouteEvents = {
      available: (value: boolean): void => {
        if (active()) {
          AppStorage.setOrCreate(PlaybackConstants.CAST_AVAILABLE, value);
        }
      },
      connecting: (connecting: boolean): void => {
        if (active() && !cast.active()) {
          PlayerManager.castPhase(connecting ? 'connecting' : 'local', '', -1);
        }
      },
      connected: (device: string, port: CastPort): void => {
        if (!active()) {
          void port.release().catch(() => {});
          return;
        }
        const song = PlayerManager.getCurrentSong();
        if (song === null || PlayerManager.isListenTogetherActive()) {
          void port.release().catch(() => {});
          void AVSessionManager.stopCast().catch(() => {});
          return;
        }
        const switching = cast.active();
        if (!switching) {
          PlayerManager.localSilence = PlayerManager.silenceLocal();
        }
        if (cast.attach(device, port, PlayerManager.localSilence)) {
          const changed = PlayerManager.progressTrackToken !== PlayerManager.trackSelectionToken;
          const offset = switching ? PlayerManager.castConfirmedMs : PlayerManager.positionMs;
          if (changed) {
            PlayerManager.beginTrackTransition(song, 0);
          }
          void PlayerManager.castSong(song, changed ? 0 : offset);
        }
      },
      retire: (): void => cast.retire(),
      disconnected: (): void => {
        cast.disconnected();
        if (active() && !cast.active()) {
          PlayerManager.castPhase('local', '', -1);
        }
      },
      failed: (): void => {
        if (!active()) {
          return;
        }
        if (!cast.active()) {
          PlayerManager.castConfirmedMs = PlayerManager.positionMs;
          PlayerManager.localSilence = PlayerManager.silenceLocal();
          PlayerManager.localSilence.catch(() => Logger.warn('Local release failed'));
        }
        cast.fail();
      }
    };
    AVSessionManager.configureCast(events);
  }

  private static updateCastEligibility(): void {
    const song = PlayerManager.getCurrentSong();
    const eligible = song !== null && !PlayerManager.isListenTogetherActive() &&
      (song.platform !== MusicPlatform.LOCAL || song.localFilePath.length > 0 || song.mediaUri.length > 0);
    AVSessionManager.allowCast(eligible);
  }

  private static async silenceLocal(): Promise<void> {
    // A restored route can attach without a preceding connecting event.
    AnnualSoundtrackCore.interrupt();
    PlayerManager.loadGeneration++;
    PlayerManager.pauseGeneration++;
    PlayerManager.annualEnginePause = null;
    PlayerManager.annualPauseResult?.(false);
    PlayerManager.resumeOnFocusRegain = false;
    PlayerManager.volumeFader.cancel();
    AvPlaylistBridge.abandon();
    PlayerManager.rejectStateWaiters('Playback route changed');
    PlayerManager.updateStallWatchdog(PlaybackStatus.PAUSED);
    const player = PlayerManager.player;
    const file = PlayerManager.localFile;
    PlayerManager.player = null;
    PlayerManager.localFile = null;
    PlayerManager.pendingLocalDescriptor = null;
    try {
      if (player !== null) {
        await player.release();
      }
    } finally {
      if (file !== null) {
        closeAudioFile(file);
      }
    }
  }

  private static async castSong(song: SongItem, position: number): Promise<void> {
    const source = PlayerManager.castSource;
    const cast = PlayerManager.cast;
    if (!cast || !source || !cast.canSelect() || PlayerManager.isListenTogetherActive()) {
      return;
    }
    const url = PlayerManager.castUrl;
    PlayerManager.castConfirmedMs = position;
    PlayerManager.castRate = 1;
    AppStorage.setOrCreate(PlaybackConstants.KEY_SPEED, 1);
    PlayerManager.publishStatus(PlayerManager.playWhenReady ? PlaybackStatus.LOADING : PlaybackStatus.PAUSED);
    const track: CastTrack = {
      selection: PlayerManager.trackSelectionToken, title: song.displayName, artist: song.displayArtist,
      album: song.album, duration: PlayerManager.durationMs, position: position, lyric: AVSessionManager.castLyric(song),
      open: (progress: (percent: number) => void, protocols: number): Promise<CastResource> =>
        source.resolve(song, url, progress, protocols)
    };
    await cast.select(track, PlayerManager.playWhenReady);
  }

  private static castPlayback(playing: boolean): void {
    PlayerManager.playWhenReady = playing;
    if (playing) {
      PlayerManager.startedTrackToken = PlayerManager.trackSelectionToken;
      PlayerManager.autoSkipFailures = 0;
      if (PlayerManager.context !== null) {
        BackgroundTaskRunner.start(PlayerManager.context);
      }
    } else {
      PlayerManager.flushPlaybackStatsAsync(false);
      PlayerManager.stopContinuousTask();
      PlayerManager.schedulePersist(0);
    }
    PlayerManager.publishStatus(playing ? PlaybackStatus.PLAYING : PlaybackStatus.PAUSED);
  }

  private static castProgress(ms: number, duration: number, rate: number, listened: number, confirmed: boolean): void {
    PlayerManager.listenedMs += listened;
    PlayerManager.positionMs = ms;
    PlayerManager.lastTimeMs = ms;
    if (duration > 0 && PlayerManager.durationMs !== duration) {
      PlayerManager.durationMs = duration;
      PlayerManager.publishDuration();
    }
    const rateChanged = PlayerManager.castRate !== rate;
    if (rateChanged) {
      PlayerManager.castRate = rate;
      AppStorage.setOrCreate(PlaybackConstants.KEY_SPEED, rate);
    }
    PlayerManager.publishPosition();
    if (confirmed) {
      PlayerManager.castConfirmedMs = ms;
      if (Date.now() - PlayerManager.lastProgressPersistMs > 15000) {
        PlayerManager.lastProgressPersistMs = Date.now();
        PlayerManager.schedulePersist(250);
      }
    }
    if (confirmed || rateChanged) {
      PlayerManager.publishSessionPlaybackState();
    }
  }

  private static resumeLocal(position: number, resume: boolean, unexpected: boolean): void {
    const song = PlayerManager.getCurrentSong();
    PlayerManager.stopContinuousTask();
    AppStorage.setOrCreate(PlaybackConstants.KEY_SPEED, PlayerManager.speed);
    if (song === null) {
      return;
    }
    if (PlayerManager.isListenTogetherActive()) {
      PlayerManager.playWhenReady = false;
      PlayerManager.publishStatus(PlaybackStatus.PAUSED);
      return;
    }
    if (PlayerManager.progressTrackToken !== PlayerManager.trackSelectionToken) {
      // A selection deferred during disconnect owns neither the previous
      // position nor its stats key. Publish it even if the user then paused.
      const play = PlayerManager.playWhenReady && !unexpected;
      PlayerManager.castReturnToken = -1;
      PlayerManager.playWhenReady = play;
      if (play) {
        void PlayerManager.loadSong(0);
      } else {
        PlayerManager.beginTrackTransition(song, 0);
        PlayerManager.castReturnToken = PlayerManager.trackSelectionToken;
        PlayerManager.publishStatus(PlaybackStatus.PAUSED);
      }
      PlayerManager.persistNow();
      return;
    }
    PlayerManager.playWhenReady = resume;
    PlayerManager.restoredPositionMs = unexpected ? position : PlayerManager.castConfirmedMs;
    PlayerManager.positionMs = PlayerManager.restoredPositionMs;
    PlayerManager.lastTimeMs = PlayerManager.positionMs;
    PlayerManager.castReturnToken = PlayerManager.trackSelectionToken;
    PlayerManager.publishPosition();
    PlayerManager.publishStatus(PlaybackStatus.PAUSED);
    PlayerManager.persistNow();
    if (unexpected) {
      PlayerManager.castProblem('disconnect');
    }
    if (resume) {
      void PlayerManager.loadSong(PlayerManager.positionMs, false, true);
    }
  }

  static shutdown(): Promise<void> {
    PlayerManager.sessionGeneration++;
    if (PlayerManager.shutdownBarrier !== null) {
      return PlayerManager.shutdownBarrier;
    }
    const cleanup = PlayerManager.releaseSession().finally((): void => {
      PlayerManager.shutdownBarrier = null;
    });
    PlayerManager.shutdownBarrier = cleanup;
    return cleanup;
  }

  private static async releaseSession(): Promise<void> {
    const cast = PlayerManager.cast;
    PlayerManager.playWhenReady = false;
    PlayerManager.stopContinuousTask();
    PlayerManager.sleepTimer.cancel();
    LyricLineTracker.getInstance().setLinesListener(null);
    PlayerManager.context = null;
    AVSessionManager.detachControls();
    try {
      await Promise.all([cast?.dispose() ?? Promise.resolve(), PlayerManager.silenceLocal().catch(() => {})]);
    } finally {
      PlayerManager.cast = null;
      PlayerManager.castSource = null;
      await AVSessionManager.release();
    }
  }

  static initialize(context: common.UIAbilityContext): void {
    const generation = ++PlayerManager.sessionGeneration;
    const barrier = PlayerManager.shutdownBarrier;
    if (barrier === null) {
      PlayerManager.startSession(context, generation);
      return;
    }
    // Keep the retiring route bound until its disconnect or timeout. Only
    // the latest Ability may bind after that session has been destroyed.
    barrier.catch(() => Logger.warn('Previous playback cleanup failed')).then((): void => {
      if (generation === PlayerManager.sessionGeneration) {
        PlayerManager.startSession(context, generation);
      }
    });
  }

  private static startSession(context: common.UIAbilityContext, generation: number): void {
    PlayerManager.context = context;
    PlayerManager.publishDefaults();
    PlayerManager.initCast(context, generation);
    const restore = PlayerManager.restoreFromDisk();
    const session = AVSessionManager.init(context, new PlayerControlListener());
    Promise.all([restore, session]).then(() => {
      if (generation !== PlayerManager.sessionGeneration) {
        return;
      }
      const current = PlayerManager.getCurrentSong();
      PlayerManager.updateCastEligibility();
      if (current !== null) {
        PlayerManager.refreshSessionMetadata(current);
        PlayerManager.publishSessionPlaybackState();
      }
    }).catch(() => Logger.warn('Initial playback state unavailable'));
    BackgroundTaskRunner.init(context);
    // Lyrics are fetched by the UI layer; subscribe to the shared tracker so
    // the whole-song LRC reaches AVMetadata.lyric (scrolling lyrics in the
    // media control center) without duplicating the fetch here.
    LyricLineTracker.getInstance().setLinesListener((lines: LyricLine[]) => {
      PlayerManager.publishLyrics(lines);
    });
  }

  static addListener(listener: PlayerListener): void {
    PlayerManager.listeners.push(listener);
  }

  static removeListener(listener: PlayerListener): void {
    const index = PlayerManager.listeners.indexOf(listener);
    if (index >= 0) {
      PlayerManager.listeners.splice(index, 1);
    }
  }

  // --------------------------------------------------------------------------
  // Listen-together support surface
  // --------------------------------------------------------------------------

  static addCommandListener(listener: PlayerCommandListener): void {
    PlayerManager.commandListeners.push(listener);
  }

  static removeCommandListener(listener: PlayerCommandListener): void {
    const index = PlayerManager.commandListeners.indexOf(listener);
    if (index >= 0) {
      PlayerManager.commandListeners.splice(index, 1);
    }
  }

  static setListenTogetherDelegate(delegate: ListenTogetherPlaybackDelegate | null): void {
    // 会话结束（delegate 置空）时解除路由丢失静音（含 #359 的显式恢复态）：
    // 强制清理并回放捕获音量（上游无此清理，属鸿蒙侧补强——否则退出房间
    // 后一直哑音）。
    if (delegate === null && PlayerManager.audioRouteMuteRestoreVolume >= 0) {
      PlayerManager.clearListenTogetherAudioRouteMute('session_end');
    }
    PlayerManager.listenTogetherDelegate = delegate;
    if (PlayerManager.isListenTogetherActive()) {
      AnnualSoundtrackCore.interrupt();
    }
  }

  /** Upstream `emitPlaybackCommand`: only user-initiated commands are published. */
  private static emitPlaybackCommand(command: ListenTogetherPlaybackCommand): void {
    if (command.source !== ListenTogetherPlaybackCommandSource.LOCAL) {
      return;
    }
    for (const listener of PlayerManager.commandListeners) {
      listener.onPlaybackCommand(command);
    }
  }

  private static localCommand(type: string): ListenTogetherPlaybackCommand {
    return createListenTogetherPlaybackCommand(
      type,
      ListenTogetherPlaybackCommandSource.LOCAL,
      Date.now()
    );
  }

  /**
   * Upstream `playImpl`'s first gate: while a safety resume is pending, a local
   * play is consumed as the request to resume instead of starting playback.
   */
  private static consumeLocalPlayForSafetyResume(source: ListenTogetherPlaybackCommandSource): boolean {
    if (source !== ListenTogetherPlaybackCommandSource.LOCAL ||
      PlayerManager.listenTogetherDelegate === null) {
      return false;
    }
    if (!PlayerManager.requestListenTogetherSafetyPauseResume()) {
      return false;
    }
    Logger.info('PlayerManager local play consumed by listen-together safety resume');
    return true;
  }

  static markListenTogetherSafetyPausePendingResume(): void {
    AnnualSoundtrackCore.interrupt();
    PlayerManager.safetyPausePendingResume = true;
    PlayerManager.safetyResumeInFlight = false;
  }

  static shouldHoldListenTogetherPlaybackForSafetyPause(causeType: string | null): boolean {
    return shouldHoldListenTogetherPlaybackForSafetyPause(
      PlayerManager.safetyPausePendingResume,
      causeType
    );
  }

  static clearListenTogetherSafetyPause(): void {
    PlayerManager.safetyPausePendingResume = false;
    PlayerManager.safetyResumeInFlight = false;
  }

  /** Keeps the pending flag so the next local play can retry the resume. */
  static retryListenTogetherSafetyPauseResume(): void {
    PlayerManager.safetyResumeInFlight = false;
  }

  static completeListenTogetherSafetyPauseResume(): void {
    PlayerManager.safetyPausePendingResume = false;
    PlayerManager.safetyResumeInFlight = false;
  }

  /**
   * Upstream `requestListenTogetherSafetyPauseResume`: true when the caller must
   * not start playback because the resume handshake took over.
   */
  static requestListenTogetherSafetyPauseResume(): boolean {
    if (!PlayerManager.safetyPausePendingResume) {
      return false;
    }
    const delegate = PlayerManager.listenTogetherDelegate;
    const active = delegate !== null && delegate.isListenTogetherActive();
    const controller = delegate !== null && delegate.isCurrentUserController();
    if (!active || controller) {
      PlayerManager.clearListenTogetherSafetyPause();
      return false;
    }
    if (PlayerManager.safetyResumeInFlight) {
      return true;
    }
    PlayerManager.safetyResumeInFlight = true;
    if (delegate !== null) {
      delegate.requestListenerSafetyResume();
    }
    return true;
  }

  /** Upstream `setListenTogetherSyncPlaybackRate`, clamped to [0.95, 1.05]. */
  static setListenTogetherSyncPlaybackRate(rate: number): void {
    const resolved = Math.min(1.05, Math.max(0.95, rate));
    if (Math.abs(PlayerManager.listenTogetherSyncPlaybackRate - resolved) < 0.001) {
      return;
    }
    PlayerManager.listenTogetherSyncPlaybackRate = resolved;
    PlayerManager.applyEffectiveSpeed();
  }

  static resetListenTogetherSyncPlaybackRate(): void {
    PlayerManager.setListenTogetherSyncPlaybackRate(1.0);
  }

  static getListenTogetherSyncPlaybackRate(): number {
    return PlayerManager.listenTogetherSyncPlaybackRate;
  }

  /** Applies speed * sync rate to the engine; API 24 quantizes to fixed steps. */
  private static applyEffectiveSpeed(): void {
    if (PlayerManager.player === null) {
      return;
    }
    try {
      PlayerManager.player.setSpeed(
        PlayerManager.toPlaybackSpeed(PlayerManager.speed * PlayerManager.listenTogetherSyncPlaybackRate)
      );
      // Like a seek, this moves the extrapolation baseline's slope without
      // changing `status`, so the session needs the new rate pushed to it.
      PlayerManager.publishSessionPlaybackState();
    } catch (error) {
      const e = error as Error;
      Logger.warn(`applyEffectiveSpeed failed: ${e.message}`);
    }
  }

  /**
   * Upstream `applyListenTogetherPlaybackModeImpl`: applies only the parts the
   * room actually specifies, persists like the user-facing setters, and never
   * publishes a PLAYBACK_MODE command (the room already knows).
   */
  static applyListenTogetherPlaybackMode(repeatMode: number | null, shuffleEnabled: boolean | null): void {
    let normalizedRepeatMode: RepeatMode | null = null;
    if (repeatMode !== null) {
      normalizedRepeatMode =
        repeatMode === RepeatMode.OFF || repeatMode === RepeatMode.ONE || repeatMode === RepeatMode.ALL
          ? repeatMode as RepeatMode
          : RepeatMode.OFF;
    }
    if (normalizedRepeatMode !== null && normalizedRepeatMode !== PlayerManager.engine.repeatMode) {
      PlayerManager.engine.setRepeatMode(normalizedRepeatMode);
      AppStorage.setOrCreate(PlaybackConstants.KEY_REPEAT_MODE, normalizedRepeatMode);
      PlayerManager.schedulePersist(0);
      PlayerManager.notify();
    }
    const shuffleSync = applyListenTogetherShuffleSync(
      PlayerManager.engine,
      shuffleEnabled,
      PlayerManager.buildEnhancedShuffleContext()
    );
    if (shuffleSync !== ListenTogetherShuffleSyncResult.NONE) {
      // Includes dropping a leftover personal plan when enhanced shuffle is
      // inactive in the room even though the shuffle flag already matches.
      PlayerManager.shuffleSmartOrigin = false;
      PlayerManager.publishQueue();
    }
  }

  static shouldWaitForListenTogetherAuthoritativeStream(song: SongItem): boolean {
    const delegate = PlayerManager.listenTogetherDelegate;
    return delegate !== null && delegate.shouldWaitForAuthoritativeStream(song);
  }

  /**
   * Upstream #359: the player is still resolving this very track — an
   * authoritative-stream verdict racing that load must neither reload nor hold
   * playback (the local resolution may be about to land on the same url).
   */
  static isListenTogetherLocalResolutionPendingFor(song: SongItem): boolean {
    if (PlayerManager.status !== PlaybackStatus.LOADING) {
      return false;
    }
    const current = PlayerManager.getCurrentSong();
    return current !== null && stableKeyOf(current) === stableKeyOf(song);
  }

  /** Upstream #359: the controller twice-confirmed no shareable link. */
  static isListenTogetherAuthoritativeStreamConfirmedUnavailable(song: SongItem): boolean {
    const delegate = PlayerManager.listenTogetherDelegate;
    return delegate !== null && delegate.isAuthoritativeStreamConfirmedUnavailable(song);
  }

  /**
   * Upstream #359: the current playback depends on the room's link — the local
   * media url is missing (or, upstream, only a preview clip). This port has no
   * preview-clip tier, so a missing/blank url is the whole condition.
   */
  static currentPlaybackRequiresListenTogetherAuthoritativeStream(): boolean {
    const url = PlayerManager.currentMediaUrl;
    return url === null || url.trim().length === 0;
  }

  /** Upstream `isTransportActive()` mapped onto this port's state model. */
  static isTransportActive(): boolean {
    return PlayerManager.getCurrentSong() !== null &&
      (PlayerManager.playWhenReady ||
        PlayerManager.status === PlaybackStatus.PLAYING ||
        PlayerManager.status === PlaybackStatus.LOADING);
  }

  static isPlayWhenReady(): boolean {
    return PlayerManager.playWhenReady;
  }

  static getCurrentMediaUrl(): string | null {
    return PlayerManager.currentMediaUrl;
  }

  static getShareableListenTogetherStreamUrls(): string[] {
    const url = (PlayerManager.currentMediaUrl ?? '').trim();
    if (url.length === 0) {
      return [];
    }
    const lowered = url.toLowerCase();
    return lowered.startsWith('http://') || lowered.startsWith('https://') ? [url] : [];
  }

  static async resolveShareableListenTogetherStreamUrls(song: SongItem): Promise<string[]> {
    const current = PlayerManager.getCurrentSong();
    if (current !== null && stableKeyOf(current) === stableKeyOf(song)) {
      const currentUrls = PlayerManager.getShareableListenTogetherStreamUrls();
      if (currentUrls.length > 0) {
        return currentUrls;
      }
    }
    // Share probes run outside a load chain and need http(s) only: resolve
    // the network paths directly. A *usable* offline copy short-circuits to
    // [] (its fd:// URLs are not shareable, and resolving would recycle the
    // file descriptor live playback holds); a stale, deleted or corrupt row
    // falls through to the network resolvers so sharing keeps working.
    if (song.platform === MusicPlatform.LOCAL) {
      return [];
    }
    const downloaded = await DownloadStorage.findCatalogEntry(song);
    if (downloaded !== null) {
      const localPath = DownloadStorage.resolveFilePath(downloaded.audioPath);
      if (localPath.length > 0 && DownloadStorage.fileSize(localPath) > 0
        && DownloadStorage.hasPlausibleAudioHeader(localPath)) {
        return [];
      }
    }
    const authoritativeUrls = PlayerManager.listenTogetherDelegate?.resolveAuthoritativeStreamUrls(song) ?? [];
    if (authoritativeUrls.length > 0) {
      return PlayerManager.httpShareableOnly(authoritativeUrls[0]);
    }
    // Upstream 89a8694c: the controller's shareable-link resolution retries on
    // transient failures (5x, 250ms·n) before publishing LINK_UNAVAILABLE.
    const resolvedUrl = await retrySongUrlResolution<string>(
      (): Promise<string> => StreamResolver.resolveWithNeteaseAutoFallback(song),
      (url: string): boolean => url.length === 0
    );
    return PlayerManager.httpShareableOnly(resolvedUrl);
  }

  private static httpShareableOnly(url: string): string[] {
    const trimmed = url.trim();
    const lowered = trimmed.toLowerCase();
    return lowered.startsWith('http://') || lowered.startsWith('https://') ? [trimmed] : [];
  }

  private static setCurrentMediaUrl(url: string | null): void {
    PlayerManager.currentMediaUrl = url;
    PlayerManager.castUrl = PlayerManager.isListenTogetherActive() ? '' : (url ?? '');
  }

  static getCurrentSong(): SongItem | null {
    const queueIndex = PlayerManager.engine.getCurrentQueueIndex();
    if (queueIndex < 0 || queueIndex >= PlayerManager.queue.length) {
      return null;
    }
    return PlayerManager.queue[queueIndex];
  }

  static getQueue(): SongItem[] {
    return PlayerManager.queue;
  }

  /**
   * Applies user-edited metadata (custom name/artist/cover) to the queue
   * entries with the same stable key and republishes the current song, so
   * every surface reflects the edit immediately. Playback state is untouched.
   */
  static applySongMetadataUpdate(song: SongItem): void {
    const key = stableKeyOf(song);
    for (let index = 0; index < PlayerManager.queue.length; index++) {
      if (stableKeyOf(PlayerManager.queue[index]) === key) {
        PlayerManager.queue[index] = song;
      }
    }
    // Updating display fields does not transfer playback authority.
    PlayerManager.publishQueueSnapshot();
    const current = PlayerManager.getCurrentSong();
    if (current !== null && stableKeyOf(current) === key) {
      PlayerManager.publishCurrentSong(song);
      PlayerManager.refreshSessionMetadata(song);
    }
  }

  private static refreshSessionMetadata(song: SongItem): void {
    AVSessionManager.updateMetadata(song, PlayerManager.durationMs).catch((error: Error) => {
      Logger.warn(`refreshSessionMetadata failed: ${error.message}`);
    });
  }

  static getStatus(): PlaybackStatus {
    return PlayerManager.status;
  }

  static getRepeatMode(): RepeatMode {
    return PlayerManager.engine.repeatMode;
  }

  static isShuffleEnabled(): boolean {
    return PlayerManager.engine.shuffle;
  }

  // --------------------------------------------------------------------------
  // Enhanced (taste-weighted) shuffle
  // --------------------------------------------------------------------------

  static canReplayAnnual(): boolean {
    return !PlayerManager.isCasting() && AppStorage.get<string>(PlaybackConstants.CAST_PHASE) !== 'connecting' &&
      PlayerManager.canResumeLocalAfterAnnual();
  }

  private static canResumeLocalAfterAnnual(): boolean {
    return !PlayerManager.isListenTogetherActive() && !PlayerManager.safetyPausePendingResume &&
      !PlayerManager.safetyResumeInFlight && !PlayerManager.isListenTogetherAudioRouteMuteSuppressed();
  }

  // Separate from the loader's state waiter: an annual handoff must never
  // replace a pending initialized/prepared wait or emit a room command.
  private static annualPauseResult: ((paused: boolean) => void) | null = null;
  // The preview may time out before AVPlayer actually pauses. A PLAY arriving on either
  // side of that deadline still belongs to this engine request until the state event.
  private static annualEnginePause: AnnualEnginePause | null = null;

  static annualTransport(factory: () => AnnualClip): AnnualTransport {
    const transport: AnnualTransport = {
      allowed: (): boolean => PlayerManager.canReplayAnnual() && !PlayerManager.resumeOnFocusRegain &&
        !PlayerManager.isSleepTimerActive() && PlayerManager.status !== PlaybackStatus.LOADING &&
        !PlayerManager.volumeFader.isFadingOut() && PlayerManager.getTargetVolume() > 0,
      selection: (): string => {
        const song = PlayerManager.getCurrentSong();
        return `${PlayerManager.trackSelectionToken}:${PlayerManager.loadGeneration}:` +
          `${PlayerManager.engine.getCurrentQueueIndex()}:${song === null ? '' : stableKeyOf(song)}`;
      },
      playing: (): boolean => PlayerManager.status === PlaybackStatus.PLAYING && PlayerManager.playWhenReady &&
        PlayerManager.progressTrackToken === PlayerManager.trackSelectionToken &&
        PlayerManager.getCurrentSong() !== null && PlayerManager.player?.state === 'playing',
      quiet: (): boolean => !PlayerManager.playWhenReady && PlayerManager.status !== PlaybackStatus.PLAYING &&
        PlayerManager.player?.state !== 'playing',
      pause: (): Promise<boolean> => PlayerManager.pauseForAnnual(),
      resume: async (): Promise<void> => {
        if (PlayerManager.status !== PlaybackStatus.PAUSED || PlayerManager.player?.state !== 'paused') {
          return;
        }
        PlayerManager.volumeFader.snapTo(PlayerManager.getTargetVolume());
        PlayerManager.playWhenReady = true;
        await PlayerManager.resumeIfPrepared(PlayerManager.trackSelectionToken, false);
      },
      createClip: factory
    };
    return transport;
  }

  private static pauseForAnnual(): Promise<boolean> {
    const player = PlayerManager.player;
    if (player === null || PlayerManager.annualPauseResult !== null) {
      return Promise.resolve(false);
    }
    const generation = ++PlayerManager.pauseGeneration;
    const selection = PlayerManager.trackSelectionToken;
    const load = PlayerManager.loadGeneration;
    const originalRevision = AnnualSoundtrackCore.controlRevision();
    const wasPlaying = PlayerManager.playWhenReady;
    const request: AnnualEnginePause = {
      current: (): boolean => generation === PlayerManager.pauseGeneration && selection === PlayerManager.trackSelectionToken &&
        load === PlayerManager.loadGeneration && player === PlayerManager.player,
      playRequested: false,
      restoreRevision: -1
    };
    PlayerManager.annualEnginePause = request;
    PlayerManager.volumeFader.cancel();
    PlayerManager.playWhenReady = false;
    return new Promise<boolean>((resolve) => {
      const finish = (paused: boolean): void => {
        if (PlayerManager.annualPauseResult !== finish) {
          return;
        }
        clearTimeout(timeout);
        PlayerManager.annualPauseResult = null;
        const current = request.current();
        if (!paused && current && PlayerManager.annualEnginePause === request &&
          PlayerManager.status === PlaybackStatus.PLAYING && (player.state === 'playing' || player.state === 'paused') &&
          (request.playRequested || (wasPlaying && originalRevision === AnnualSoundtrackCore.controlRevision()))) {
          PlayerManager.playWhenReady = true;
          PlayerManager.volumeFader.snapTo(PlayerManager.getTargetVolume());
        }
        resolve(paused && current && player.state === 'paused');
      };
      const timeout = setTimeout(() => {
        // The lease expires, not the AVPlayer request. Its state can precede the callback.
        if (wasPlaying) {
          request.restoreRevision = originalRevision;
        }
        finish(false);
      }, 2000);
      PlayerManager.annualPauseResult = finish;
      const rejected = (): void => {
        finish(false);
        if (PlayerManager.annualEnginePause === request) {
          PlayerManager.annualEnginePause = null;
        }
      };
      try {
        player.pause().catch(rejected);
      } catch (_) {
        rejected();
      }
    });
  }

  private static isListenTogetherActive(): boolean {
    const delegate = PlayerManager.listenTogetherDelegate;
    return delegate !== null && delegate.isListenTogetherActive();
  }

  /** Enhanced shuffle runs only on local shuffle with the setting on. */
  private static isSmartShuffleActive(): boolean {
    return PlayerManager.engine.shuffle &&
      SettingsRepository.getBoolean(SettingsRepository.KEY_ENHANCED_SHUFFLE, true) &&
      !PlayerManager.isListenTogetherActive();
  }

  private static ensureShuffleTasteLoaded(): void {
    if (!PlayerManager.shuffleTasteLoadStarted) {
      PlayerManager.shuffleTasteLoadStarted = true;
      ShuffleTasteRepository.load();
    }
  }

  private static buildSmartCandidates(excludeIndex: number): ShuffleCandidate[] {
    const candidates: ShuffleCandidate[] = [];
    const reserved = new Set<number>(PlayerManager.engine.getFuture());
    for (let i = 0; i < PlayerManager.queue.length; i++) {
      if (i === excludeIndex || reserved.has(i)) {
        continue;
      }
      const song = PlayerManager.queue[i];
      candidates.push(new ShuffleCandidate(
        i, stableKeyOf(song), primaryArtistKey(song), albumKey(song)));
    }
    return candidates;
  }

  /** Generates and installs a fresh weighted cycle around the current track. */
  private static refreshSmartShufflePlan(): void {
    if (!PlayerManager.isSmartShuffleActive() || PlayerManager.queue.length === 0) {
      return;
    }
    PlayerManager.ensureShuffleTasteLoaded();
    const currentIndex = PlayerManager.engine.getCurrentQueueIndex();
    const order = buildWeightedShuffleOrder(
      PlayerManager.buildSmartCandidates(currentIndex),
      ShuffleTasteRepository.peekState(),
      Date.now(),
      PlayerManager.shuffleProdRng
    );
    PlayerManager.engine.setShuffleOrder(order);
  }

  private static maybeRefillSmartShufflePlan(force: boolean): void {
    if (PlayerManager.isSmartShuffleActive() &&
      PlayerManager.queue.length > 1 &&
      PlayerManager.engine.getFuture().length === 0 &&
      PlayerManager.engine.getBag().length === 0 &&
      (force || PlayerManager.engine.repeatMode === RepeatMode.ALL)) {
      PlayerManager.refreshSmartShufflePlan();
    }
  }

  /**
   * Departure settlement for enhanced shuffle. Must run BEFORE currentIndex
   * changes. Natural auto-advance (auto=true) is never negative feedback and
   * does not double-count plays (handleCompletion records natural plays).
   */
  private static recordDeparture(auto: boolean): void {
    if (!PlayerManager.isSmartShuffleActive()) {
      return;
    }
    const song = PlayerManager.getCurrentSong();
    if (song === null) {
      return;
    }
    const key = stableKeyOf(song);
    const now = Date.now();
    // During fade-out or source resolution, neither stale progress nor a
    // zero-position placeholder is a signal about the incoming song.
    const trackStarted = PlayerManager.startedTrackToken === PlayerManager.trackSelectionToken;
    const outcome = resolveDepartureTasteOutcome(
      PlayerManager.shuffleSmartOrigin,
      !auto,
      PlayerManager.positionMs,
      PlayerManager.durationMs,
      trackStarted
    );
    if (outcome === DepartureTasteOutcome.SKIP) {
      ShuffleTasteRepository.noteSkip(key, now);
    } else if (outcome === DepartureTasteOutcome.PLAYED) {
      ShuffleTasteRepository.notePlayed(key, now);
    }
  }

  /**
   * Initial track index for playlist "shuffle play" actions. Weighted by local
   * freshness/skip taste when enhanced shuffle is enabled, uniform otherwise.
   * Synchronous; returns -1 for empty lists and 0 when shuffle is disabled.
   */
  static resolveShuffleStartIndex(songs: SongItem[], shuffleEnabled: boolean): number {
    if (songs.length === 0) {
      return -1;
    }
    if (!shuffleEnabled) {
      return 0;
    }
    PlayerManager.ensureShuffleTasteLoaded();
    if (SettingsRepository.getBoolean(SettingsRepository.KEY_ENHANCED_SHUFFLE, true) &&
      !PlayerManager.isListenTogetherActive()) {
      const candidates: ShuffleCandidate[] = [];
      for (let i = 0; i < songs.length; i++) {
        const song = songs[i];
        candidates.push(new ShuffleCandidate(
          i, stableKeyOf(song), primaryArtistKey(song), albumKey(song)));
      }
      return pickWeightedStartIndex(
        candidates, ShuffleTasteRepository.peekState(), Date.now(), PlayerManager.shuffleProdRng);
    }
    return Math.floor(Math.random() * songs.length);
  }

  /** Called after the enhanced-shuffle setting (or cleared taste) changes. */
  static onEnhancedShuffleSettingChanged(): void {
    PlayerManager.shuffleSmartOrigin = false;
    if (PlayerManager.isSmartShuffleActive()) {
      PlayerManager.refreshSmartShufflePlan();
    } else if (PlayerManager.engine.shuffle && PlayerManager.engine.isPlannedShuffle()) {
      // Drop the planned bag immediately and rebuild a uniform shuffle bag.
      PlayerManager.engine.setShuffle(true);
    }
    PlayerManager.publishQueue();
  }

  private static buildEnhancedShuffleContext(): EnhancedShufflePlanContext {
    const context = new EnhancedShufflePlanContext();
    context.listenTogetherActive = PlayerManager.isListenTogetherActive();
    context.enhancedShuffleEnabled =
      SettingsRepository.getBoolean(SettingsRepository.KEY_ENHANCED_SHUFFLE, true);
    context.shuffleEnabled = PlayerManager.engine.shuffle;
    context.plannedShuffle = PlayerManager.engine.isPlannedShuffle();
    return context;
  }

  /**
   * Reconciles the enhanced-shuffle plan with listen-together membership. In a
   * room enhanced shuffle is inactive (room state arbitrates playback), so any
   * leftover local plan is dropped; after leaving, the plan is rebuilt per
   * settings.
   */
  static onListenTogetherRoomStateChanged(): void {
    AnnualSoundtrackCore.interrupt();
    PlayerManager.castUrl = '';
    PlayerManager.updateCastEligibility();
    if (PlayerManager.isListenTogetherActive()) {
      void PlayerManager.cancelCast();
    }
    PlayerManager.shuffleSmartOrigin = false;
    if (PlayerManager.isListenTogetherActive()) {
      if (shouldDropEnhancedShufflePlan(PlayerManager.buildEnhancedShuffleContext())) {
        dropEnhancedShufflePlan(PlayerManager.engine);
        PlayerManager.publishQueue();
      }
      return;
    }
    if (PlayerManager.isSmartShuffleActive()) {
      // Clear room-era shuffle stacks before installing the weighted cycle.
      PlayerManager.engine.setShuffle(true);
      PlayerManager.refreshSmartShufflePlan();
      PlayerManager.publishQueue();
      return;
    }
    if (shouldDropEnhancedShufflePlan(PlayerManager.buildEnhancedShuffleContext())) {
      dropEnhancedShufflePlan(PlayerManager.engine);
      PlayerManager.publishQueue();
    }
  }

  static async playPlaylist(
    songs: SongItem[],
    startIndex: number,
    source: ListenTogetherPlaybackCommandSource = ListenTogetherPlaybackCommandSource.LOCAL
  ): Promise<void> {
    AnnualSoundtrackCore.interrupt();
    if (songs.length === 0) {
      return;
    }
    PlayerManager.queue = songs.slice();
    PlayerManager.engine.setQueueSize(songs.length);
    PlayerManager.engine.start(startIndex, PlayerManager.engine.shuffle, PlayerManager.engine.repeatMode);
    PlayerManager.trackSelectionToken += 1;
    PlayerManager.shuffleSmartOrigin = false;
    if (PlayerManager.isSmartShuffleActive()) {
      PlayerManager.refreshSmartShufflePlan();
    }
    PlayerManager.autoSkipFailures = 0;
    PlayerManager.publishQueue();
    PlayerManager.playWhenReady = true;
    const command = createListenTogetherPlaybackCommand('PLAY_PLAYLIST', source, Date.now());
    command.queue = songs.slice();
    command.currentIndex = startIndex;
    command.shouldPlay = true;
    PlayerManager.emitPlaybackCommand(command);
    await PlayerManager.loadSong();
  }

  static async play(
    source: ListenTogetherPlaybackCommandSource = ListenTogetherPlaybackCommandSource.LOCAL
  ): Promise<void> {
    AnnualSoundtrackCore.interrupt();
    if (PlayerManager.consumeLocalPlayForSafetyResume(source)) {
      return;
    }
    PlayerManager.playWhenReady = true;
    const command = createListenTogetherPlaybackCommand('PLAY', source, Date.now());
    command.positionMs = Math.max(0, PlayerManager.positionMs);
    PlayerManager.emitPlaybackCommand(command);
    if (PlayerManager.isCasting()) {
      if (PlayerManager.cast?.canSelect() && PlayerManager.status === PlaybackStatus.PAUSED) {
        PlayerManager.publishStatus(PlaybackStatus.LOADING);
      }
      await PlayerManager.cast?.setPlaying(true);
      return;
    }
    const player = PlayerManager.player;
    const pending = PlayerManager.annualEnginePause;
    if (pending !== null && pending.current() && PlayerManager.status === PlaybackStatus.PLAYING) {
      pending.playRequested = true;
      return;
    }
    if (player !== null && PlayerManager.progressTrackToken === PlayerManager.trackSelectionToken &&
      (PlayerManager.status === PlaybackStatus.PAUSED || PlayerManager.volumeFader.isFadingOut())) {
      const selection = PlayerManager.trackSelectionToken;
      // Resume, or reverse a fade-out pause that has not landed yet. The
      // generation bumps also abort a track-switch fade, so play() keeps the
      // current song instead of letting its load chain reset it.
      PlayerManager.pauseGeneration++;
      PlayerManager.loadGeneration++;
      AvPlaylistBridge.abandon();
      PlayerManager.volumeFader.cancel();
      const fadeInMs = PlayerManager.getFadeInMs();
      // With a fade armed: paused audio is silent anyway, so snapping to 0 is
      // inaudible and playback starts from true silence. Without one, land
      // directly on the set volume.
      PlayerManager.volumeFader.snapTo(fadeInMs > 0 ? 0 : PlayerManager.getTargetVolume());
      try {
        await player.play();
        if (player !== PlayerManager.player || selection !== PlayerManager.trackSelectionToken) {
          return;
        }
        PlayerManager.startedTrackToken = selection;
        if (fadeInMs > 0) {
          PlayerManager.volumeFader.fadeTo(PlayerManager.getTargetVolume(), fadeInMs);
        }
        // Publish immediately so the UI toggles without waiting for the
        // async AVPlayer stateChange event (which may lag on some streams).
        PlayerManager.publishStatus(PlaybackStatus.PLAYING);
        return;
      } catch (error) {
        const e = error as Error;
        if (player !== PlayerManager.player) {
          return;
        }
        Logger.warn(`PlayerManager.play failed: ${e.message}`);
        // A failed resume must not leave the player muted at the fade start.
        PlayerManager.volumeFader.snapTo(PlayerManager.getTargetVolume());
      }
    }
    if (PlayerManager.getCurrentSong() === null) {
      if (PlayerManager.queue.length > 0) {
        PlayerManager.engine.playAt(0);
        PlayerManager.trackSelectionToken += 1;
        await PlayerManager.loadSong();
      }
      return;
    }
    if (PlayerManager.status === PlaybackStatus.COMPLETED && PlayerManager.player === null) {
      PlayerManager.restoredPositionMs = 0;
    }
    if (PlayerManager.player === null) {
      // Queue restored from disk but not loaded into AVPlayer yet: resume
      // from the persisted position.
      const resumeMs = PlayerManager.restoredPositionMs;
      await PlayerManager.loadSong(resumeMs);
      return;
    }
    if (PlayerManager.status === PlaybackStatus.ERROR) {
      // ERROR 是播放键的死角：下方分支只处理 PAUSED/COMPLETED，队列加
      // 载全失败停下后（如本地文件授权失效导致整队列跳完）点播放键会
      // 直接穿帮返回。重载当前曲，把播放键恢复成「失败后可重试」。
      await PlayerManager.loadSong(PlayerManager.castReturnToken === PlayerManager.trackSelectionToken ?
        PlayerManager.restoredPositionMs : 0);
      return;
    }
    if (PlayerManager.status === PlaybackStatus.COMPLETED) {
      const selection = PlayerManager.trackSelectionToken;
      await PlayerManager.seekTo(0, source);
      await PlayerManager.resumeIfPrepared(selection);
    }
  }

  static async pause(
    source: ListenTogetherPlaybackCommandSource = ListenTogetherPlaybackCommandSource.LOCAL
  ): Promise<void> {
    AnnualSoundtrackCore.interrupt();
    PlayerManager.annualEnginePause = null;
    // User-facing pause cancels any pending auto-resume intent.
    PlayerManager.resumeOnFocusRegain = false;
    PlayerManager.playWhenReady = false;
    const command = createListenTogetherPlaybackCommand('PAUSE', source, Date.now());
    command.positionMs = Math.max(0, PlayerManager.positionMs);
    PlayerManager.emitPlaybackCommand(command);
    if (PlayerManager.isCasting()) {
      await PlayerManager.cast?.setPlaying(false);
      if (PlayerManager.status === PlaybackStatus.LOADING) {
        PlayerManager.castPlayback(false);
      }
      return;
    }
    const player = PlayerManager.player;
    if (player === null) {
      return;
    }
    const fadeOutMs = PlayerManager.getFadeOutMs();
    if (PlayerManager.isAudiblyPlaying() && fadeOutMs > 0) {
      // Fade to silence first; the real pause lands when the fade completes.
      // Status stays PLAYING until then so the surfaces keep describing the
      // audio that is still audible (the stateChange event confirms later).
      const generation = ++PlayerManager.pauseGeneration;
      PlayerManager.volumeFader.fadeTo(0, fadeOutMs, (completed: boolean) => {
        if (!completed || generation !== PlayerManager.pauseGeneration ||
          PlayerManager.player !== player) {
          return;
        }
        player.pause().catch((error: Object) => {
          Logger.warn(`fade-out pause failed: ${(error as Error).message}`);
        });
      });
      return;
    }
    try {
      await player.pause();
      if (player !== PlayerManager.player) {
        return;
      }
      // Publish immediately (see play()); the AVPlayer stateChange event
      // re-confirms the same value later.
      PlayerManager.publishStatus(PlaybackStatus.PAUSED);
    } catch (error) {
      const e = error as Error;
      Logger.warn(`PlayerManager.pause failed: ${e.message}`);
    }
  }

  static async togglePlayPause(): Promise<void> {
    // Upstream #359 `togglePlayPauseImpl`: while the listener is route-muted,
    // the button restores the captured volume instead of pausing the room.
    if (PlayerManager.isListenTogetherAudioRouteMuteSuppressed()) {
      PlayerManager.restoreListenTogetherAudioRouteMute();
      return;
    }
    if (PlayerManager.status === PlaybackStatus.PLAYING || (PlayerManager.isCasting() && PlayerManager.playWhenReady)) {
      await PlayerManager.pause();
    } else {
      await PlayerManager.play();
    }
  }

  static async next(
    auto: boolean = false,
    source: ListenTogetherPlaybackCommandSource = ListenTogetherPlaybackCommandSource.LOCAL
  ): Promise<void> {
    AnnualSoundtrackCore.interrupt();
    // Force (wrap/rebuild) is only legitimate under repeat-all or explicit
    // skip-after-failure, mirroring Android nextImpl(force).
    if (PlayerManager.isSmartShuffleActive()) {
      PlayerManager.recordDeparture(auto);
    }
    const force = auto && PlayerManager.engine.repeatMode === RepeatMode.ALL;
    PlayerManager.maybeRefillSmartShufflePlan(force);
    const futureBefore = PlayerManager.engine.getFuture().length;
    const currentBefore = PlayerManager.engine.getCurrentQueueIndex();
    const target = PlayerManager.engine.next(force);
    if (target < 0) {
      PlayerManager.shuffleSmartOrigin = false;
      const selection = PlayerManager.trackSelectionToken;
      const generation = PlayerManager.loadGeneration;
      if (!auto) {
        await PlayerManager.pause(source);
        if (selection !== PlayerManager.trackSelectionToken || generation !== PlayerManager.loadGeneration) {
          return;
        }
      }
      await PlayerManager.finishPlayback();
      return;
    }
    PlayerManager.trackSelectionToken += 1;
    PlayerManager.shuffleSmartOrigin = PlayerManager.isSmartShuffleActive() &&
      PlayerManager.engine.isPlannedShuffle() && futureBefore === 0 && target !== currentBefore;
    PlayerManager.playWhenReady = true;
    if (!auto) {
      PlayerManager.autoSkipFailures = 0;
    }
    const command = createListenTogetherPlaybackCommand('NEXT', source, Date.now());
    command.positionMs = Math.max(0, PlayerManager.positionMs);
    PlayerManager.emitPlaybackCommand(command);
    await PlayerManager.loadSong();
  }

  static async previous(
    source: ListenTogetherPlaybackCommandSource = ListenTogetherPlaybackCommandSource.LOCAL
  ): Promise<void> {
    AnnualSoundtrackCore.interrupt();
    if (PlayerManager.engine.hasPrevious()) {
      PlayerManager.recordDeparture(false);
    }
    const target = PlayerManager.engine.previous();
    if (target < 0) {
      return;
    }
    PlayerManager.trackSelectionToken += 1;
    PlayerManager.shuffleSmartOrigin = false;
    PlayerManager.playWhenReady = true;
    PlayerManager.autoSkipFailures = 0;
    const command = createListenTogetherPlaybackCommand('PREVIOUS', source, Date.now());
    command.positionMs = Math.max(0, PlayerManager.positionMs);
    PlayerManager.emitPlaybackCommand(command);
    await PlayerManager.loadSong();
  }

  /**
   * Jumps to a specific queue position (used by the queue sheet).
   */
  static async playAt(
    queueIndex: number,
    source: ListenTogetherPlaybackCommandSource = ListenTogetherPlaybackCommandSource.LOCAL
  ): Promise<void> {
    AnnualSoundtrackCore.interrupt();
    if (queueIndex >= 0 && queueIndex < PlayerManager.queue.length &&
      queueIndex !== PlayerManager.engine.getCurrentQueueIndex()) {
      PlayerManager.recordDeparture(false);
    }
    PlayerManager.engine.playAt(queueIndex);
    PlayerManager.trackSelectionToken += 1;
    PlayerManager.shuffleSmartOrigin = false;
    PlayerManager.playWhenReady = true;
    PlayerManager.autoSkipFailures = 0;
    const command = createListenTogetherPlaybackCommand('PLAY_FROM_QUEUE', source, Date.now());
    command.currentIndex = queueIndex;
    PlayerManager.emitPlaybackCommand(command);
    await PlayerManager.loadSong();
  }

  static getCurrentQueueIndex(): number {
    return PlayerManager.engine.getCurrentQueueIndex();
  }

  /**
   * Reverses the whole queue order while the current track keeps playing
   * (queue sheet "倒序播放"): every engine index is remapped to its mirrored
   * position, so next()/previous() continue from the same song in the
   * flipped order. No-op for queues with fewer than two songs.
   */
  static reverseQueue(): void {
    if (PlayerManager.queue.length < 2) {
      return;
    }
    PlayerManager.queue.reverse();
    PlayerManager.engine.reverse();
    PlayerManager.publishQueue();
  }

  /**
   * Empties the queue and stops playback (queue sheet "清空列表"). The load
   * generation is bumped first so an in-flight loadSong cannot repopulate
   * player state after the clear.
   */
  static async clearQueue(): Promise<void> {
    AnnualSoundtrackCore.interrupt();
    PlayerManager.annualEnginePause = null;
    PlayerManager.flushPlaybackStatsAsync();
    PlayerManager.playWhenReady = false;
    PlayerManager.trackSelectionToken++;
    PlayerManager.queue = [];
    PlayerManager.setCurrentMediaUrl(null);
    AVSessionManager.clearMetadata();
    const clearing = PlayerManager.cancelCast();
    PlayerManager.loadGeneration++;
    PlayerManager.pauseGeneration++;
    PlayerManager.volumeFader.cancel();
    AvPlaylistBridge.abandon();
    const player = PlayerManager.player;
    if (player !== null) {
      try {
        await player.stop();
        await player.reset();
      } catch (error) {
        const e = error as Error;
        Logger.warn(`clearQueue stop failed: ${e.message}`);
      }
    }
    PlayerManager.closeLocalFile();
    PlayerManager.positionMs = 0;
    PlayerManager.durationMs = 0;
    PlayerManager.shuffleSmartOrigin = false;
    PlayerManager.engine.reset();
    PlayerManager.stopContinuousTask();
    PlayerManager.publishDefaults();
    PlayerManager.publishStatus(PlaybackStatus.IDLE);
    PlayerManager.persistNow();
    await clearing;
  }

  // --------------------------------------------------------------------------
  // Queue edits（UPSTREAM_SYNC_PLAN F-1：下一首播放 / 加入队列 / 拖拽排序 / 移除，
  // 语义镜像上游 addToQueueNextImpl/addToQueueEndImpl 与 PlayerQueueEditOwner）
  // --------------------------------------------------------------------------

  /**
   * 「下一首播放」：插入到当前曲目之后（已在队列中的同身份曲目先移除再
   * 前移，去重语义），并把新位置压入 shuffle future 栈顶——随机模式下也
   * 严格作为下一首播出。空队列回退为直接播放（上游 addToQueueNextImpl
   * 同款行为）。
   */
  static async insertNext(song: SongItem): Promise<boolean> {
    if (PlayerManager.queue.length === 0) {
      await PlayerManager.playPlaylist([song], 0);
      return true;
    }
    const currentSong = PlayerManager.getCurrentSong();
    const existingIndex = PlayerManager.indexOfQueueSong(song);
    let insertIndex = Math.min(Math.max(PlayerManager.engine.getCurrentQueueIndex() + 1, 0), PlayerManager.queue.length);
    if (existingIndex >= 0) {
      if (existingIndex < insertIndex) {
        insertIndex -= 1;
      }
      PlayerManager.queue.splice(existingIndex, 1);
    }
    insertIndex = Math.min(Math.max(insertIndex, 0), PlayerManager.queue.length);
    PlayerManager.queue.splice(insertIndex, 0, song);
    PlayerManager.engine.applyQueueEdit(
      existingIndex, insertIndex, insertIndex,
      PlayerManager.queue.length,
      PlayerManager.resolveCurrentIndexAfterEdit(currentSong),
      false
    );
    PlayerManager.publishQueue();
    PlayerManager.emitQueueUpdateCommand();
    return true;
  }

  /**
   * 「加入队列末尾」：去重后追加到队尾；随机模式下重建 shuffle 袋（上游
   * addToQueueEndImpl 行为）。空队列回退为直接播放。
   */
  static async addToQueueEnd(song: SongItem): Promise<boolean> {
    if (PlayerManager.queue.length === 0) {
      await PlayerManager.playPlaylist([song], 0);
      return true;
    }
    const currentSong = PlayerManager.getCurrentSong();
    const existingIndex = PlayerManager.indexOfQueueSong(song);
    if (existingIndex >= 0) {
      PlayerManager.queue.splice(existingIndex, 1);
    }
    PlayerManager.queue.push(song);
    const smartPlanned = PlayerManager.isSmartShuffleActive() && PlayerManager.engine.shuffle;
    PlayerManager.engine.applyQueueEdit(
      existingIndex, -1, -1,
      PlayerManager.queue.length,
      PlayerManager.resolveCurrentIndexAfterEdit(currentSong),
      !smartPlanned
    );
    if (smartPlanned && PlayerManager.queue.length > 0) {
      if (PlayerManager.engine.isPlannedShuffle()) {
        // Insert the appended song at a random position of the remaining cycle
        // instead of rebuilding the whole bag or parking it at the tail.
        PlayerManager.engine.insertIntoShuffleBag(
          PlayerManager.queue.length - 1,
          pickInsertSlot(PlayerManager.engine.getBag().length, PlayerManager.shuffleProdRng)
        );
      } else {
        // No maintainable planned bag (e.g. a single-track replay rebuilt the
        // uniform bag and cleared the planned flag): build a fresh planned
        // cycle that includes the appended song instead of leaving it stranded.
        PlayerManager.refreshSmartShufflePlan();
      }
    }
    PlayerManager.publishQueue();
    PlayerManager.emitQueueUpdateCommand();
    return true;
  }

  /**
   * 队列面板拖拽排序：把 fromIndex 项移动到 toIndex，引擎当前下标经
   * currentIndexAfterMove 重解析后仍指向同一首歌。
   */
  static moveQueueItem(fromIndex: number, toIndex: number): void {
    const size = PlayerManager.queue.length;
    if (size < 2 || fromIndex < 0 || fromIndex >= size || toIndex < 0 || toIndex >= size || fromIndex === toIndex) {
      return;
    }
    const moved = PlayerManager.queue.splice(fromIndex, 1)[0];
    PlayerManager.queue.splice(toIndex, 0, moved);
    PlayerManager.engine.applyQueueEdit(
      fromIndex, toIndex, -1, size,
      QueueEngine.currentIndexAfterMove(size, PlayerManager.engine.getCurrentQueueIndex(), fromIndex, toIndex),
      false
    );
    PlayerManager.publishQueue();
    PlayerManager.emitQueueUpdateCommand();
  }

  /**
   * 队列面板移除单项。移除非当前曲不影响播放；移除当前曲则把播放推进到
   * 补位歌曲（上游 RemovedQueuePlaybackAction：队列清空时 STOP，否则
   * PLAY_NEXT；暂停态移除当前曲同样装载补位曲以保持引擎与播放器一致）。
   */
  static async removeQueueItem(index: number): Promise<void> {
    const size = PlayerManager.queue.length;
    if (index < 0 || index >= size) {
      return;
    }
    const wasCurrent = index === PlayerManager.engine.getCurrentQueueIndex();
    // Upstream 89a8694c: removing the current track tells the room whether
    // playback continues onto the replacement (true) or stops (false).
    const continuePlayback = wasCurrent &&
      (PlayerManager.playWhenReady || PlayerManager.status === PlaybackStatus.PLAYING);
    PlayerManager.queue.splice(index, 1);
    if (PlayerManager.queue.length === 0) {
      await PlayerManager.clearQueue();
      PlayerManager.emitQueueUpdateCommand(false);
      return;
    }
    PlayerManager.engine.applyQueueEdit(
      index, -1, -1, PlayerManager.queue.length,
      QueueEngine.currentIndexAfterRemoval(size, PlayerManager.engine.getCurrentQueueIndex(), index),
      false
    );
    if (wasCurrent) {
      PlayerManager.trackSelectionToken += 1;
      PlayerManager.shuffleSmartOrigin = false;
    }
    PlayerManager.publishQueue();
    if (wasCurrent) {
      // 补位曲按队列位置选出，并非增强随机抽取。
      await PlayerManager.loadSong();
    }
    PlayerManager.emitQueueUpdateCommand(wasCurrent ? continuePlayback : null);
  }

  /** 队列内同身份曲目下标（stableKeyOf），无则 -1。 */
  private static indexOfQueueSong(song: SongItem): number {
    const key = stableKeyOf(song);
    for (let i = 0; i < PlayerManager.queue.length; i++) {
      if (stableKeyOf(PlayerManager.queue[i]) === key) {
        return i;
      }
    }
    return -1;
  }

  // --------------------------------------------------------------------------
  // 一起听全量队列同步（上游 89a8694c）
  // --------------------------------------------------------------------------

  /**
   * Upstream `emitQueueUpdateCommand`: every local queue edit publishes a
   * SET_QUEUE command so the room mirrors the full queue (the event factory
   * turns it into a V2 mutation or a legacy snapshot as the server allows).
   */
  private static emitQueueUpdateCommand(shouldPlay: boolean | null = null): void {
    const command = createListenTogetherPlaybackCommand(
      'SET_QUEUE', ListenTogetherPlaybackCommandSource.LOCAL, Date.now());
    command.queue = PlayerManager.queue.slice();
    command.currentIndex = PlayerManager.engine.getCurrentQueueIndex();
    command.positionMs = Math.max(0, PlayerManager.positionMs);
    command.shouldPlay = shouldPlay;
    PlayerManager.emitPlaybackCommand(command);
  }

  /**
   * Upstream `applyRemoteQueueUpdateImpl`: replace the queue from an
   * authoritative room state without reloading the current track — the
   * listener's player keeps playing while the queue lands around it. An empty
   * queue stops playback and clears the engine.
   */
  static applyRemoteListenTogetherQueueUpdate(queue: SongItem[], currentIndexInQueue: number): void {
    if (queue.length === 0) {
      // Reuses the queue-clear path (stop + engine reset + defaults); the
      // extra media-url drop matches upstream clearMediaUrl=true.
      PlayerManager.setCurrentMediaUrl(null);
      PlayerManager.clearQueue().catch((error: Object): void => {
        Logger.warn(`applyRemoteQueueUpdate clear failed: ${(error as Error).message}`);
      });
      return;
    }
    PlayerManager.queue = queue.slice();
    const clamped = Math.min(Math.max(currentIndexInQueue, 0), queue.length - 1);
    PlayerManager.engine.setQueueSize(queue.length);
    PlayerManager.engine.start(clamped, PlayerManager.engine.shuffle, PlayerManager.engine.repeatMode);
    PlayerManager.shuffleSmartOrigin = false;
    PlayerManager.publishQueue();
    PlayerManager.persistNow();
  }

  /**
   * 队列结构编辑后按身份重解析当前下标（上游 queueIndexOf(currentSong)
   * 回退 coerceIn 的同款逻辑）：当前曲还在队列中就指回它，否则夹取到
   * 合法区间。
   */
  private static resolveCurrentIndexAfterEdit(currentSong: SongItem | null): number {
    if (currentSong !== null) {
      const key = stableKeyOf(currentSong);
      for (let i = 0; i < PlayerManager.queue.length; i++) {
        if (stableKeyOf(PlayerManager.queue[i]) === key) {
          return i;
        }
      }
    }
    const previous = PlayerManager.engine.getCurrentQueueIndex();
    return Math.min(Math.max(previous, 0), Math.max(PlayerManager.queue.length - 1, 0));
  }

  static async seekTo(
    timeMs: number,
    source: ListenTogetherPlaybackCommandSource = ListenTogetherPlaybackCommandSource.LOCAL
  ): Promise<void> {
    AnnualSoundtrackCore.interrupt();
    if (PlayerManager.isCasting()) {
      await PlayerManager.cast?.seek(timeMs);
      return;
    }
    const player = PlayerManager.player;
    if (player === null) {
      return;
    }
    // The bar and lyrics scale seek targets by the catalog-declared duration,
    // which can exceed the resolved stream's real length (NetEase -> Bilibili
    // fallback). A target past the real end drops the AVPlayer on its final
    // frame and instantly fires 'completed', so a drag reads as a skip —
    // clamp to the player-known duration before anything consumes the value.
    const targetMs = PlayerManager.clampSeekTarget(Math.max(0, timeMs));
    Logger.debug(`seekTo: requested=${Math.round(timeMs)} target=${targetMs}`);
    const command = createListenTogetherPlaybackCommand('SEEK', source, Date.now());
    command.positionMs = targetMs;
    PlayerManager.emitPlaybackCommand(command);
    try {
      // seek() returns void on this API level (no promise overload to await).
      player.seek(targetMs, media.SeekMode.SEEK_PREV_SYNC);
      // A seek moves the extrapolation baseline while `status` is unchanged,
      // so nothing else would push it to the session and the control center
      // would keep counting from the pre-seek datum until the next play/pause.
      PlayerManager.positionMs = targetMs;
      // Rebase the listened-time accumulator too: onTimeUpdate credits
      // `timeMs - lastTimeMs` to listenedMs, so a forward seek would otherwise
      // bank the skipped span as if it had been played.
      PlayerManager.lastTimeMs = PlayerManager.positionMs;
      PlayerManager.publishSessionPlaybackState();
    } catch (error) {
      const e = error as Error;
      Logger.warn(`PlayerManager.seekTo failed: ${e.message}`);
    }
  }

  /**
   * Caps a seek target at the AVPlayer's real stream length: `durationMs` may
   * still hold the catalog-declared value (reconcileStreamDuration trues it up
   * asynchronously), and seeking past the real end completes the track.
   */
  private static clampSeekTarget(targetMs: number): number {
    const player = PlayerManager.player;
    if (player === null) {
      return targetMs;
    }
    try {
      const realDurationMs = player.duration;
      if (realDurationMs > 0 && targetMs > realDurationMs) {
        return realDurationMs;
      }
    } catch (error) {
      const e = error as Error;
      Logger.debug(`read AVPlayer duration for seek clamp failed: ${e.message}`);
    }
    return targetMs;
  }

  /**
   * Trues the published duration up with the AVPlayer's real stream length.
   * loadSong seeds the UI with the catalog-declared `durationMs`; some sources
   * (notably the NetEase -> Bilibili fallback) resolve to a stream whose real
   * length differs and is only reported after prepare, leaving the play page's
   * bar scaled by a wrong total — a drag past the real end then instantly
   * completes the track and reads as an unintended skip. Callers must already
   * know the player belongs to the current song (the load chain after prepare,
   * a 'playing' transition, or a timeUpdate while PLAYING): a stale timeUpdate
   * from the previous track during a load transition must not re-seed the next
   * song's duration.
   */
  private static reconcileStreamDuration(): void {
    const player = PlayerManager.player;
    if (player === null) {
      return;
    }
    try {
      const realDurationMs = player.duration;
      if (realDurationMs > 0 &&
        Math.abs(realDurationMs - PlayerManager.durationMs) > DURATION_RECONCILE_TOLERANCE_MS) {
        PlayerManager.durationMs = realDurationMs;
        PlayerManager.publishDuration();
      }
    } catch (error) {
      const e = error as Error;
      Logger.debug(`reconcile AVPlayer duration failed: ${e.message}`);
    }
  }

  static setShuffle(
    enabled: boolean,
    source: ListenTogetherPlaybackCommandSource = ListenTogetherPlaybackCommandSource.LOCAL
  ): void {
    PlayerManager.engine.setShuffle(enabled);
    PlayerManager.shuffleSmartOrigin = false;
    if (PlayerManager.isSmartShuffleActive()) {
      PlayerManager.refreshSmartShufflePlan();
    }
    PlayerManager.publishQueue();
    const command = createListenTogetherPlaybackCommand('PLAYBACK_MODE', source, Date.now());
    command.repeatMode = PlayerManager.engine.repeatMode;
    command.shuffleEnabled = enabled;
    PlayerManager.emitPlaybackCommand(command);
  }

  static setRepeatMode(mode: RepeatMode): void {
    AnnualSoundtrackCore.interrupt();
    PlayerManager.engine.setRepeatMode(mode);
    AppStorage.setOrCreate(PlaybackConstants.KEY_REPEAT_MODE, mode);
    PlayerManager.schedulePersist(0);
    PlayerManager.notify();
    const command = PlayerManager.localCommand('PLAYBACK_MODE');
    command.repeatMode = mode;
    command.shuffleEnabled = PlayerManager.engine.shuffle;
    PlayerManager.emitPlaybackCommand(command);
  }

  /**
   * One-button play-mode cycle for the now-playing page:
   * 顺序播放 -> 列表循环 -> 单曲循环 -> 随机播放 -> 顺序播放. Each step fully
   * defines both axes (repeat + shuffle), so a state left behind by AVSession
   * or Listen-Together sync simply falls into the nearest step on next tap.
   */
  static cyclePlayMode(
    source: ListenTogetherPlaybackCommandSource = ListenTogetherPlaybackCommandSource.LOCAL
  ): void {
    const engine = PlayerManager.engine;
    if (engine.shuffle) {
      PlayerManager.applyPlayMode(false, RepeatMode.OFF, source);
    } else if (engine.repeatMode === RepeatMode.OFF) {
      PlayerManager.applyPlayMode(false, RepeatMode.ALL, source);
    } else if (engine.repeatMode === RepeatMode.ALL) {
      PlayerManager.applyPlayMode(false, RepeatMode.ONE, source);
    } else {
      PlayerManager.applyPlayMode(true, RepeatMode.ALL, source);
    }
  }

  private static applyPlayMode(
    shuffle: boolean,
    mode: RepeatMode,
    source: ListenTogetherPlaybackCommandSource
  ): void {
    PlayerManager.engine.setRepeatMode(mode);
    PlayerManager.engine.setShuffle(shuffle);
    PlayerManager.shuffleSmartOrigin = false;
    if (PlayerManager.isSmartShuffleActive()) {
      PlayerManager.refreshSmartShufflePlan();
    }
    // publishQueue re-publishes both mode keys, persists the session and
    // notifies listeners, so the cycle emits exactly one PLAYBACK_MODE command.
    PlayerManager.publishQueue();
    const command = createListenTogetherPlaybackCommand('PLAYBACK_MODE', source, Date.now());
    command.repeatMode = mode;
    command.shuffleEnabled = shuffle;
    PlayerManager.emitPlaybackCommand(command);
  }

  static setSpeed(speed: number): void {
    AnnualSoundtrackCore.interrupt();
    if (PlayerManager.isCasting()) {
      PlayerManager.cast?.speed(speed);
      return;
    }
    PlayerManager.speed = speed;
    AppStorage.setOrCreate(PlaybackConstants.KEY_SPEED, speed);
    PlayerManager.schedulePersist(0);
    PlayerManager.applyEffectiveSpeed();
  }

  /**
   * App-level soft volume (np.playback_volume, 0..1): persisted through the
   * settings store and applied live when a player exists; every freshly
   * prepared source re-applies it in loadSong. The system volume curve is
   * untouched.
   */
  static setVolume(volume: number): void {
    AnnualSoundtrackCore.interrupt();
    const clamped = Math.min(1, Math.max(0, volume));
    SettingsRepository.setNumber(SettingsRepository.KEY_PLAYBACK_VOLUME, clamped);
    // An explicit volume change cancels any fade in flight and lands on the
    // requested value through the fader, so its internal state stays in sync
    // with what the player actually renders.
    PlayerManager.volumeFader.snapTo(clamped);
  }

  /** Routes one interpolated fade step into the live AVPlayer (any state). */
  private static applyPlayerVolume(volume: number): void {
    const player = PlayerManager.player;
    if (player === null) {
      return;
    }
    // 一起听听友路由丢失静音期间，一切音量施加（滑条/淡入淡出/恢复快照）
    // 都被压到 0，静音不被旁路（上游 #318 volumeWhileAudioRouteMuted）。
    const effective = volumeWhileListenTogetherRouteMuted(volume,
      PlayerManager.audioRouteMuteRestoreVolume >= 0);
    try {
      player.setVolume(effective);
    } catch (error) {
      const e = error as Error;
      Logger.debug(`apply fade volume failed: ${e.message}`);
    }
  }

  /** The persisted app-level soft volume (np.playback_volume), clamped. */
  private static getTargetVolume(): number {
    return Math.min(1, Math.max(0, SettingsRepository.getNumber(SettingsRepository.KEY_PLAYBACK_VOLUME, 1.0)));
  }

  /** Volume fade master switch (np.playback_fade, Android playback_fade_in). */
  private static isFadeEnabled(): boolean {
    return SettingsRepository.getBoolean(SettingsRepository.KEY_PLAYBACK_FADE, true);
  }

  /**
   * Effective fade-in length. A 0ms duration (or master off) disables the
   * fade entirely, mirroring Android's shouldFade* duration gate.
   */
  private static getFadeInMs(): number {
    if (!PlayerManager.isFadeEnabled()) {
      return 0;
    }
    return Math.max(0, Math.round(
      SettingsRepository.getNumber(SettingsRepository.KEY_PLAYBACK_FADE_IN_MS, FADE_IN_DURATION_MS)
    ));
  }

  private static getFadeOutMs(): number {
    if (!PlayerManager.isFadeEnabled()) {
      return 0;
    }
    return Math.max(0, Math.round(
      SettingsRepository.getNumber(SettingsRepository.KEY_PLAYBACK_FADE_OUT_MS, FADE_OUT_DURATION_MS)
    ));
  }

  /**
   * True only when audio is actually sounding: the published PLAYING status
   * alone is stale between the 'completed' event and the next track's start
   * (auto-advance fallback), where a fade-out would only delay the switch.
   */
  private static isAudiblyPlaying(): boolean {
    if (PlayerManager.status !== PlaybackStatus.PLAYING) {
      return false;
    }
    const player = PlayerManager.player;
    if (player === null) {
      return false;
    }
    try {
      return player.state === 'playing';
    } catch (error) {
      const e = error as Error;
      Logger.debug(`read AVPlayer state for fade gate failed: ${e.message}`);
      return false;
    }
  }

  // --------------------------------------------------------------------------
  // Sleep timer
  // --------------------------------------------------------------------------

  static setSleepCountdown(minutes: number, finishCurrentOnExpiry: boolean = false): void {
    AnnualSoundtrackCore.interrupt();
    PlayerManager.sleepTimer.startCountdown(minutes, finishCurrentOnExpiry);
  }

  static setSleepFinishCurrent(): void {
    AnnualSoundtrackCore.interrupt();
    PlayerManager.sleepTimer.startFinishCurrent();
  }

  static setSleepFinishPlaylist(): void {
    AnnualSoundtrackCore.interrupt();
    PlayerManager.sleepTimer.startFinishPlaylist();
  }

  static cancelSleepTimer(): void {
    AnnualSoundtrackCore.interrupt();
    PlayerManager.sleepTimer.cancel();
    PlayerManager.publishSleepState();
  }

  static isSleepTimerActive(): boolean {
    return PlayerManager.sleepTimer.getState().isActive;
  }

  private static publishSleepState(): void {
    const state = PlayerManager.sleepTimer.getState();
    AppStorage.setOrCreate(PlaybackConstants.KEY_SLEEP_ACTIVE, state.isActive);
    const remainingMin = state.isActive && state.mode === SleepTimerMode.COUNTDOWN
      ? Math.max(1, Math.ceil(state.remainingMs / 60000))
      : 0;
    AppStorage.setOrCreate(PlaybackConstants.KEY_SLEEP_REMAINING_MIN, remainingMin);
  }

  static getPositionMs(): number {
    return PlayerManager.positionMs;
  }

  static getDurationMs(): number {
    return PlayerManager.durationMs;
  }

  /**
   * Flushes the listened-time increment since the last flush. Terminal
   * flushes (track change/completion, countPlay=true) also count the play;
   * checkpoint flushes (pause/interrupt, countPlay=false) persist listenMs
   * only so pause/resume cycles on one track count as a single play and a
   * crash still cannot lose the listened window (upstream #499).
   */
  static flushPlaybackStatsAsync(countPlay: boolean = true): void {
    const song = PlayerManager.getCurrentSong();
    if (song === null || PlayerManager.listenedMs <= 0) {
      return;
    }
    const key = PlayerManager.statsKey || stableKeyOf(song);
    const listenMs = PlayerManager.listenedMs;
    PlayerManager.listenedMs = 0;
    PlaybackStatsRepository.recordPlay(key, listenMs, countPlay);
  }

  // -------------------------------------------------------------------------
  // Internals
  // -------------------------------------------------------------------------

  private static publishDefaults(): void {
    AppStorage.setOrCreate(PlaybackConstants.KEY_CURRENT_SONG, '');
    AppStorage.setOrCreate(PlaybackConstants.KEY_STATUS, PlaybackStatus.IDLE);
    AppStorage.setOrCreate(PlaybackConstants.KEY_POSITION_MS, 0);
    AppStorage.setOrCreate(PlaybackConstants.KEY_DURATION_MS, 0);
    AppStorage.setOrCreate(PlaybackConstants.KEY_QUEUE_INDEX, -1);
    AppStorage.setOrCreate(PlaybackConstants.KEY_REPEAT_MODE, PlayerManager.engine.repeatMode);
    AppStorage.setOrCreate(PlaybackConstants.KEY_SHUFFLE, PlayerManager.engine.shuffle);
    AppStorage.setOrCreate(PlaybackConstants.KEY_SPEED, PlayerManager.speed);
    AppStorage.setOrCreate(PlaybackConstants.KEY_QUEUE_JSON, '');
    AppStorage.setOrCreate(PlaybackConstants.KEY_FAVORITE, false);
  }

  /**
   * Restores the persisted session from preferences. Mirrors the Android
   * applyRestoredStateSnapshot: only fills in-memory state (queue, modes,
   * position) and stays paused; actual playback resumes when the user
   * presses play, continuing from the restored position.
   */
  private static async restoreFromDisk(): Promise<void> {
    const initialSelection = PlayerManager.trackSelectionToken;
    const session = PlayerManager.sessionGeneration;
    // Load taste weights before restoring so any plan regeneration uses them.
    PlayerManager.shuffleTasteLoadStarted = true;
    await ShuffleTasteRepository.load();
    const state = await PlaybackStateRepository.load();
    if (state === null || PlayerManager.trackSelectionToken !== initialSelection || session !== PlayerManager.sessionGeneration) {
      return;
    }
    PlayerManager.applyRestoredState(state);
    // np.autoplay_on_launch: continue the restored session without waiting
    // for the first play press. Read from the preferences store (not the
    // reactive AppStorage mirror) — the settings merge may still be in
    // flight while restore runs.
    const autoplay = await AppPreferences.getBoolean(
      SettingsRepository.KEY_AUTOPLAY_ON_LAUNCH, false);
    if (autoplay && !PlayerManager.isCasting() && session === PlayerManager.sessionGeneration &&
      PlayerManager.trackSelectionToken === initialSelection + 1) {
      Logger.info('PlayerManager autoplay-on-launch armed, resuming restored session');
      PlayerManager.play().catch((error: Error) => {
        Logger.warn(`autoplay on launch failed: ${error.message}`);
      });
    }
  }

  static applyRestoredState(state: PersistedPlaybackState): void {
    if (state.songs.length === 0) {
      return;
    }
    PlayerManager.queue = state.songs;
    PlayerManager.speed = state.speed;
    PlayerManager.positionMs = state.positionMs;
    PlayerManager.restoredPositionMs = state.positionMs;
    const startQueueIndex = Math.min(state.queueIndex, state.songs.length - 1);
    // keep_playback_mode_state (backlog §2.2, Android default on): when off,
    // loop/shuffle reset to list-loop defaults instead of being restored.
    const keepModeState = SettingsRepository.getBoolean(
      SettingsRepository.KEY_KEEP_PLAYBACK_MODE_STATE, true);
    // v2 persists the remaining planned bag order so cold start continues the
    // same cycle instead of reshuffling; history/future are still not persisted.
    PlayerManager.engine.setQueueSize(state.songs.length);
    PlayerManager.engine.start(startQueueIndex,
      keepModeState ? state.shuffle : false,
      keepModeState ? state.repeatMode : RepeatMode.ALL);
    PlayerManager.trackSelectionToken += 1;
    PlayerManager.progressTrackToken = PlayerManager.trackSelectionToken;
    PlayerManager.shuffleSmartOrigin = false;
    if (keepModeState && state.shuffle && PlayerManager.isSmartShuffleActive()) {
      if (state.shufflePlanned &&
        validateShufflePlan(state.shufflePlan, state.songs.length, startQueueIndex) &&
        validateShuffleFuture(state.shuffleFuture, state.shufflePlan, state.songs.length, startQueueIndex)) {
        PlayerManager.engine.restoreShufflePlan(state.shufflePlan, state.shuffleFuture);
      } else {
        PlayerManager.refreshSmartShufflePlan();
      }
    }
    PlayerManager.publishQueue();
    PlayerManager.publishPosition();
    AppStorage.setOrCreate(PlaybackConstants.KEY_SPEED, PlayerManager.speed);
    PlayerManager.publishStatus(PlaybackStatus.PAUSED);
    const song = PlayerManager.getCurrentSong();
    if (song !== null) {
      // Seed the catalog-declared length before the first play(): without it
      // durationMs stayed 0 until loadSong, and sliders rendered a full bar
      // against the restored position (0:N / 0:00).
      PlayerManager.statsKey = stableKeyOf(song);
      PlayerManager.updateCastEligibility();
      if (song.durationMs > 0) {
        PlayerManager.durationMs = song.durationMs;
        PlayerManager.publishDuration();
      }
      PlayerManager.publishCurrentSong(song);
    }
    Logger.info(`PlayerManager restored queue: ${state.songs.length} songs at index ${state.queueIndex}`);
  }

  private static async loadSong(startPositionMs: number = 0, isRetry: boolean = false,
    automaticReturn: boolean = false): Promise<void> {
    AnnualSoundtrackCore.interrupt();
    PlayerManager.annualEnginePause = null;
    const generation = ++PlayerManager.loadGeneration;
    // Only the automatic attempt must fail silent. A manual retry of the
    // same selection retains its position but may repair a corrupt download.
    PlayerManager.automaticReturnLoad = automaticReturn ? generation : -1;
    // Any explicit load invalidates a primed native-playlist entry: the
    // bridge's source was predicted for the previous queue position.
    AvPlaylistBridge.abandon();
    // Any failure self-heal from here on belongs to this load only; the
    // resolved provenance is committed below after the generation check, so a
    // superseded chain can never leave a stale key behind.
    PlayerManager.catalogSourceKey = '';
    PlayerManager.catalogSourceUrl = '';
    const song = PlayerManager.getCurrentSong();
    if (song === null) {
      return;
    }
    // A retry must not reset the attempt budget: with the reset here the
    // counter never passed 1 and handleLoadFailure retried without a cap,
    // flooding the stream API fast enough to trip platform risk control.
    if (PlayerManager.isCasting()) {
      if (PlayerManager.cast?.canSelect() && !PlayerManager.isListenTogetherActive()) {
        PlayerManager.beginTrackTransition(song, startPositionMs);
        await PlayerManager.castSong(song, startPositionMs);
      }
      return;
    }
    if (!isRetry) {
      PlayerManager.errorAttempts = 0;
    }
    // Manual/natural switch while audible: fade the current track out before
    // the load chain's reset() cuts it. A superseding play()/load bumps the
    // generations, which both aborts this fade and discards this chain.
    const switchFadeOutMs = PlayerManager.getFadeOutMs();
    if (switchFadeOutMs > 0 && PlayerManager.isAudiblyPlaying()) {
      PlayerManager.pauseGeneration++;
      await new Promise<void>((resolve) => {
        PlayerManager.volumeFader.fadeTo(0, switchFadeOutMs, () => resolve());
      });
      if (generation !== PlayerManager.loadGeneration) {
        return;
      }
    }
    if (PlayerManager.castReturnToken === PlayerManager.trackSelectionToken) {
      PlayerManager.lastTimeMs = startPositionMs;
      PlayerManager.publishStatus(PlaybackStatus.LOADING);
    } else {
      PlayerManager.beginTrackTransition(song, startPositionMs);
    }

    try {
      const player = await PlayerManager.ensurePlayer(generation);
      if (generation !== PlayerManager.loadGeneration) {
        return;
      }
      // Opt-in playback cache (np.playback_cache): a completed offline copy
      // replays from disk without touching the platform APIs. Skipped while
      // a listen-together session is active (the room's link is authoritative).
      let cachedSource: media.MediaSource | null = null;
      if (song.platform !== MusicPlatform.LOCAL) {
        const listenTogetherActive =
          PlayerManager.listenTogetherDelegate?.isListenTogetherActive() ?? false;
        cachedSource = await PlaybackCacheManager.takeSourceFor(song, listenTogetherActive);
        if (generation !== PlayerManager.loadGeneration) {
          return;
        }
      }
      let source: media.MediaSource | null = null;
      let playedUrl: string = '';
      let playedHeaders: Record<string, string> = {};
      if (cachedSource !== null) {
        await player.reset();
        source = cachedSource;
      } else {
        const resolved = await PlayerManager.resolveStreamUrl(song);
        if (generation !== PlayerManager.loadGeneration) {
          // Superseded mid-resolution: the fd/pending descriptor opened for
          // this chain stays until the next local load recycles it, but no
          // catalog provenance is committed (the failure self-heal of the
          // *current* chain must not see this chain's key).
          return;
        }
        if (resolved.waitingForAuthoritativeStream === true) {
          // Upstream 89a8694c: the load stays pending (LOADING) — the room
          // link or authoritative state will trigger the reload that lands it.
          Logger.debug(`PlayerManager: awaiting authoritative stream for ${song.displayName}`);
          return;
        }
        if (resolved.url.length === 0) {
          throw new Error(`No playable stream for ${song.displayName}`);
        }
        PlayerManager.catalogSourceKey = resolved.catalogKey;
        // Pair the key with the exact fd:// URL it came from: the self-heal
        // only acts when the player's current media still is this source.
        PlayerManager.catalogSourceUrl = resolved.catalogKey.length > 0 ? resolved.url : '';
        PlayerManager.setCurrentMediaUrl(resolved.url);
        playedUrl = resolved.url;
        await player.reset();
        if (generation !== PlayerManager.loadGeneration) {
          return;
        }
        if (resolved.url.startsWith('fd://') && PlayerManager.pendingLocalDescriptor !== null) {
          // Local sources bypass MediaSource entirely: the descriptor goes
          // through the player's fdSrc property (see resolveLocalStreamUrl).
          player.fdSrc = PlayerManager.pendingLocalDescriptor;
          PlayerManager.pendingLocalDescriptor = null;
        } else {
          // Bilibili CDN hosts require a web Referer + desktop UA (plus the login
          // cookie when present) or the player's own fetch is rejected with 403.
          const headers = playbackHeaders(resolved.url);
          playedHeaders = headers;
          source = Object.keys(headers).length > 0
            ? media.createMediaSourceWithUrl(resolved.url, headers)
            : media.createMediaSourceWithUrl(resolved.url);
        }
      }
      if (generation !== PlayerManager.loadGeneration) {
        return;
      }
      if (source !== null) {
        await player.setMediaSource(source);
      }
      if (generation !== PlayerManager.loadGeneration) {
        return;
      }
      await PlayerManager.waitForState(['initialized']);
      if (generation !== PlayerManager.loadGeneration) {
        return;
      }
      // Pin the stream to the music usage. This is the only window the SDK
      // accepts it in: the initialized state, before the first prepare().
      //
      // It is not a bug fix — AVPlayer already defaults to
      // STREAM_USAGE_MUSIC for a source with no video track, which is every
      // source we feed it today (Bilibili resolves to the DASH audio-only
      // baseUrl, the rest are plain audio URLs). It flips to
      // STREAM_USAGE_MOVIE only when the container carries video, which
      // prepare() decides by probing and we cannot see beforehand. Declaring
      // it keeps the system's audio policy — volume curve, focus arbitration,
      // low-power offload — on the music path no matter what a future source
      // resolves to, and satisfies the usage precondition of setLoudnessGain().
      try {
        const rendererInfo: audio.AudioRendererInfo = {
          usage: audio.StreamUsage.STREAM_USAGE_MUSIC,
          // Reserved by the SDK; 0 is the documented default.
          rendererFlags: 0,
        };
        player.audioRendererInfo = rendererInfo;
      } catch (error) {
        const e = error as BusinessError;
        Logger.warn(`setAudioRendererInfo failed: ${e.code} ${e.message}`);
      }
      await player.prepare();
      if (generation !== PlayerManager.loadGeneration) {
        return;
      }
      await PlayerManager.waitForState(['prepared']);
      if (generation !== PlayerManager.loadGeneration) {
        return;
      }
      // Focus mode follows np.mix_audio ("允许与其他应用同时播放"): SHARE keeps
      // a single focus owner inside this app and lets cooperative pause hints
      // from other apps be ignored (AudioInterruptPolicy); INDEPENDENT makes
      // each stream request focus on its own. Must be set between prepare and
      // the first play of each source.
      player.audioInterruptMode = SettingsRepository.getBoolean(SettingsRepository.KEY_MIX_AUDIO, true)
        ? audio.InterruptMode.SHARE_MODE
        : audio.InterruptMode.INDEPENDENT_MODE;
      // Re-apply the app-level soft volume to every freshly prepared source:
      // an auto-played start begins silent and fades in; anything else (e.g.
      // a pause that landed mid-switch) restores the set volume directly.
      const fadeInMs = PlayerManager.getFadeInMs();
      PlayerManager.volumeFader.snapTo(PlayerManager.playWhenReady && fadeInMs > 0
        ? 0
        : PlayerManager.getTargetVolume());
      // First correction point for the catalog-declared duration; playing and
      // timeUpdate reconcile later if the demuxer only reports the length then.
      PlayerManager.reconcileStreamDuration();
      try {
        player.setSpeed(
          PlayerManager.toPlaybackSpeed(PlayerManager.speed * PlayerManager.listenTogetherSyncPlaybackRate)
        );
      } catch (error) {
        const e = error as Error;
        Logger.debug(`setPlaybackSpeed failed: ${e.message}`);
      }
      if (startPositionMs > 0) {
        try {
          // AVPlayer.seek has no promise overload on API 24; AVPlayer applies
          // the pending seek before playback starts. The clamp matters for
          // restored positions: a stale persisted value past the real stream
          // end would complete the track the moment playback starts.
          player.seek(PlayerManager.clampSeekTarget(startPositionMs), media.SeekMode.SEEK_PREV_SYNC);
        } catch (error) {
          const e = error as Error;
          Logger.warn(`seek to restored position failed: ${e.message}`);
        }
      }
      if (!PlayerManager.playWhenReady) {
        // A pause that landed mid-switch armed this load before dying; leave
        // the new track prepared and paused instead of playing over the pause.
        PlayerManager.publishStatus(PlaybackStatus.PAUSED);
        return;
      }
      await player.play();
      if (generation !== PlayerManager.loadGeneration) {
        return;
      }
      PlayerManager.startedTrackToken = PlayerManager.trackSelectionToken;
      if (fadeInMs > 0) {
        PlayerManager.volumeFader.fadeTo(PlayerManager.getTargetVolume(), fadeInMs);
      }
      Logger.info(`PlayerManager playback started: ${song.displayName}`);
      if (generation === PlayerManager.loadGeneration) {
        // Both accelerators are strictly fire-and-forget: playback already
        // succeeded, so neither may delay or fail this chain.
        if (playedUrl.length > 0) {
          PlaybackCacheManager.scheduleCache(song, playedUrl, playedHeaders);
        }
        PlayerManager.primeNativeNextAsync(generation);
      }
    } catch (error) {
      const e = error as Error;
      if (generation !== PlayerManager.loadGeneration) {
        // A newer load superseded this chain; its own outcome wins.
        Logger.debug(`loadSong superseded for ${song.displayName}: ${e.message}`);
        return;
      }
      if (PlayerManager.automaticReturnLoad === generation) {
        PlayerManager.playWhenReady = false;
        PlayerManager.publishStatus(PlaybackStatus.ERROR);
        PlayerManager.stopContinuousTask();
        PlayerManager.castProblem('source');
        return;
      }
      Logger.error(`PlayerManager.loadSong failed for ${song.displayName}: ${e.message}`);
      await PlayerManager.handleLoadFailure(PlayerManager.castReturnToken === PlayerManager.trackSelectionToken ?
        startPositionMs : 0);
    }
  }

  /**
   * Track-change side effects shared by loadSong and the native-playlist
   * advance (tryNativeAdvance): stats flush, position/duration reset and the
   * AVSession/UI/history/auto-match publishes. loadSong continues from here
   * into stream resolution; the native advance continues into the kernel
   * handover that already swapped the media.
   */
  private static beginTrackTransition(song: SongItem, startPositionMs: number): void {
    PlayerManager.flushPlaybackStatsAsync();
    PlayerManager.statsKey = stableKeyOf(song);
    PlayerManager.updateCastEligibility();
    PlayerManager.positionMs = startPositionMs;
    PlayerManager.restoredPositionMs = 0;
    PlayerManager.durationMs = song.durationMs;
    PlayerManager.lastTimeMs = startPositionMs;
    PlayerManager.progressTrackToken = PlayerManager.trackSelectionToken;
    PlayerManager.setCurrentMediaUrl(null);
    // Before any publish* call: it resets the session's lyric caches and its
    // duration, so a publishDuration triggered by the new length cannot push
    // the previous song's lyrics alongside the new title.
    AVSessionManager.updateMetadata(song, PlayerManager.durationMs);
    PlayerManager.publishCurrentSong(song);
    PlayerManager.publishPosition();
    PlayerManager.publishDuration();
    PlayerManager.publishQueue();
    PlayerManager.publishStatus(PlaybackStatus.LOADING);
    HistoryRepository.addSong(song);
    // Fire-and-forget metadata auto-match (lyrics/artist/cover) for songs
    // missing it. Must never delay or break playback, so it is not awaited;
    // stale results are rejected inside via the current-song check.
    AutoSongMatcher.maybeAutoMatch(song, new PlayerManagerAutoMatchEnv());
  }

  private static async resolveStreamUrl(song: SongItem): Promise<ResolvedStream> {
    // Upstream 89a8694c `resolveSongUrlOrWaitForAuthoritativeStream`: a
    // listener waiting for the room's link must not resolve on its own — the
    // waiting sentinel keeps the load pending (no error churn) until
    // LINK_READY or the room state triggers the reload that lands the link.
    const delegate = PlayerManager.listenTogetherDelegate;
    const waiting = delegate !== null && delegate.shouldWaitForAuthoritativeStream(song);
    return resolveSongUrlOrWaitForAuthoritativeStream<ResolvedStream>(
      waiting,
      (): ResolvedStream => ({ url: '', catalogKey: '', waitingForAuthoritativeStream: true }),
      async (): Promise<ResolvedStream> => PlayerManager.resolveLocalStreamUrl(song)
    );
  }

  private static async resolveLocalStreamUrl(song: SongItem): Promise<ResolvedStream> {
    const generation = PlayerManager.loadGeneration;
    const local = await openLocalAudioSource(song, false);
    if (generation !== PlayerManager.loadGeneration || PlayerManager.isCasting()) {
      if (local !== null) {
        closeAudioFile(local.file);
      }
      return { url: '', catalogKey: '' };
    }
    if (local !== null) {
      PlayerManager.closeLocalFile();
      PlayerManager.localFile = local.file;
      PlayerManager.pendingLocalDescriptor = { fd: local.file.fd, offset: 0, length: local.length };
      return { url: `fd://${local.file.fd}?offset=0&size=${local.length}`, catalogKey: local.catalogKey };
    }
    if (song.platform === MusicPlatform.LOCAL) {
      return { url: '', catalogKey: '' };
    }
    const roomUrls = PlayerManager.listenTogetherDelegate?.resolveAuthoritativeStreamUrls(song) ?? [];
    const url = roomUrls.length > 0 ? roomUrls[0] : await retrySongUrlResolution<string>(
      (): Promise<string> => StreamResolver.resolveWithNeteaseAutoFallback(song),
      (result: string): boolean => result.length === 0
    );
    return { url: url, catalogKey: '' };
  }

  private static closeLocalFile(): void {
    if (PlayerManager.localFile !== null) {
      try {
        fileIo.closeSync(PlayerManager.localFile);
      } catch (error) {
        const e = error as Error;
        Logger.debug(`close local file failed: ${e.message}`);
      }
      PlayerManager.localFile = null;
    }
  }

  private static async handleLoadFailure(resumeMs: number = 0,
    dropCorruptDownload: boolean = true): Promise<void> {
    const failedLoad = PlayerManager.loadGeneration;
    if (PlayerManager.failureGeneration === PlayerManager.loadGeneration) {
      return;
    }
    PlayerManager.failureGeneration = PlayerManager.loadGeneration;
    // A source opened from the download catalog but rejected by the player
    // means the local copy is broken (e.g. zero-holed staging writes). Drop
    // the stale catalog row, the file and the finished task record: the
    // library count stays truthful and the engine's completed-task
    // short-circuit no longer pins the bad file against a re-download.
    // The AVPlayer error event carries no source identity, so act only when
    // the current media still is the exact fd:// URL the key was committed
    // with — a late error from a superseded load must not delete the newer
    // song's catalog row.
    //
    // A silent stall is NOT evidence of corruption: the transport froze, the
    // file was never read to an error. Deleting a good offline copy because
    // of one transient stall is strictly worse than retrying, so the stall
    // recovery path passes dropCorruptDownload=false.
    if (dropCorruptDownload
      && PlayerManager.catalogSourceKey.length > 0
      && PlayerManager.catalogSourceUrl.length > 0
      && PlayerManager.catalogSourceUrl === PlayerManager.currentMediaUrl) {
      const staleKey = PlayerManager.catalogSourceKey;
      PlayerManager.catalogSourceKey = '';
      PlayerManager.catalogSourceUrl = '';
      try {
        await DownloadEngine.deleteDownload(staleKey);
        Logger.warn('PlayerManager: dropped corrupt download from catalog');
      } catch (error) {
        const e = error as Error;
        Logger.warn(`catalog self-heal failed: ${e.message}`);
      }
    }
    if (failedLoad !== PlayerManager.loadGeneration || PlayerManager.isCasting()) {
      return;
    }
    PlayerManager.errorAttempts += 1;
    const song = PlayerManager.getCurrentSong();
    if (song === null) {
      return;
    }
    const action = decideLoadFailureAction({
      errorAttempts: PlayerManager.errorAttempts,
      autoSkipFailures: PlayerManager.autoSkipFailures,
      queueLength: PlayerManager.queue.length,
      nextTarget: peekNextIndex(PlayerManager.engine, PlayerManager.engine.repeatMode === RepeatMode.ALL),
      currentIndex: PlayerManager.engine.getCurrentQueueIndex()
    });
    if (action === LoadFailureAction.RETRY_SAME) {
      // URL re-sign first (backlog §2.1): direct links carry TTLs, and both
      // the per-song cache and the YTM resolver cache would happily serve
      // the same expired URL to the retry.
      StreamResolver.invalidateResolvedUrl(song);
      Logger.warn(`Retrying playback with a fresh stream for ${song.displayName} `
        + `(attempt ${PlayerManager.errorAttempts})`);
      await PlayerManager.loadSong(resumeMs, true);
      return;
    }
    if (action === LoadFailureAction.SKIP_NEXT) {
      PlayerManager.autoSkipFailures += 1;
      Logger.warn(`Giving up on ${song.displayName}, skipping to next`);
      await PlayerManager.next(true);
      return;
    }
    Logger.warn(`Giving up on ${song.displayName}; playback stopped`);
    PlayerManager.playWhenReady = false;
    PlayerManager.stopContinuousTask();
    PlayerManager.publishStatus(PlaybackStatus.ERROR);
  }

  private static async ensurePlayer(generation: number): Promise<media.AVPlayer> {
    try {
      if (PlayerManager.player !== null) {
        return PlayerManager.player;
      }
      const player = await media.createAVPlayer();
      if (generation !== PlayerManager.loadGeneration || PlayerManager.isCasting()) {
        await player.release();
        throw new Error('Superseded player');
      }
      PlayerManager.player = player;
      const live = (): boolean => PlayerManager.player === player && !PlayerManager.isCasting();
      player.on('stateChange', (state: string) => {
        if (live()) {
          PlayerManager.onPlayerStateChange(state);
        }
      });
      player.on('durationUpdate', (durationMs: number) => {
        if (live() && durationMs > 0) {
          PlayerManager.durationMs = durationMs;
          PlayerManager.publishDuration();
        }
      });
      player.on('timeUpdate', (timeMs: number) => {
        if (live()) {
          PlayerManager.onTimeUpdate(timeMs);
        }
      });
      player.on('error', (error: BusinessError) => {
        if (live()) {
          PlayerManager.onPlayerError(error);
        }
      });
      player.on('audioInterrupt', (event: audio.InterruptEvent) => {
        if (live()) {
          PlayerManager.onAudioInterrupt(event);
        }
      });
      player.on('audioOutputDeviceChangeWithInfo', (info: audio.AudioStreamDeviceChangeInfo) => {
        if (live()) {
          PlayerManager.onOutputDeviceChange(info);
        }
      });
      AvPlaylistBridge.attach(player);
      return player;
    } catch (error) {
      const e = error as Error;
      Logger.warn(`PlayerManager.ensurePlayer failed: ${e.message}`);
      throw e;
    }
  }

  /**
   * Maps a numeric playback speed to the media.PlaybackSpeed enum (API 24).
   * The quantization itself lives in PlaybackSpeedMap so it can be unit-tested
   * together with its inverse; this only re-types the step.
   */
  private static toPlaybackSpeed(speed: number): media.PlaybackSpeed {
    return toPlaybackSpeedStep(speed) as media.PlaybackSpeed;
  }

  private static onPlayerStateChange(state: string): void {
    Logger.debug(`AVPlayer state: ${state}`);
    PlayerManager.notifyStateWaiters(state);
    switch (state) {
      case 'playing':
        PlayerManager.automaticReturnLoad = -1;
        PlayerManager.castReturnToken = -1;
        PlayerManager.publishStatus(PlaybackStatus.PLAYING);
        PlayerManager.autoSkipFailures = 0;
        PlayerManager.reconcileStreamDuration();
        if (PlayerManager.context !== null) {
          BackgroundTaskRunner.start(PlayerManager.context);
        }
        break;
      case 'paused': {
        const pending = PlayerManager.annualEnginePause;
        PlayerManager.annualEnginePause = null;
        PlayerManager.publishStatus(PlaybackStatus.PAUSED);
        // Checkpoint, not a play: resuming the same track continues the
        // session and must not count twice.
        PlayerManager.flushPlaybackStatsAsync(false);
        PlayerManager.schedulePersist(0);
        PlayerManager.stopContinuousTask();
        PlayerManager.annualPauseResult?.(true);
        if (pending !== null && pending.current() && PlayerManager.playWhenReady &&
          PlayerManager.player?.state === 'paused') {
          const resume = pending.playRequested ? PlayerManager.canResumeLocalAfterAnnual() :
            pending.restoreRevision === AnnualSoundtrackCore.controlRevision() && PlayerManager.canReplayAnnual();
          if (!resume) {
            // A revoked timeout must not leave a paused player looking busy to the next preview.
            PlayerManager.playWhenReady = false;
            break;
          }
          // Do not emit a second PLAY to room listeners.
          PlayerManager.volumeFader.snapTo(PlayerManager.getTargetVolume());
          PlayerManager.resumeIfPrepared(PlayerManager.trackSelectionToken, false);
        }
        break;
      }
      case 'completed':
        PlayerManager.annualEnginePause = null;
        // The outgoing source may finish during a manual switch. It must not
        // credit or auto-advance the already selected replacement.
        if (PlayerManager.progressTrackToken !== PlayerManager.trackSelectionToken ||
          PlayerManager.status === PlaybackStatus.LOADING) {
          return;
        }
        PlayerManager.flushPlaybackStatsAsync();
        PlayerManager.handleCompletion();
        break;
      case 'error':
        // The 'error' event carries the detail; state change to 'error' is a fallback.
        break;
      default:
        break;
    }
  }

  private static async finishPlayback(): Promise<void> {
    const selection = PlayerManager.trackSelectionToken;
    const generation = PlayerManager.loadGeneration;
    PlayerManager.playWhenReady = false;
    await PlayerManager.cancelCast();
    if (selection !== PlayerManager.trackSelectionToken || generation !== PlayerManager.loadGeneration) {
      return;
    }
    PlayerManager.stopContinuousTask();
    PlayerManager.publishStatus(PlaybackStatus.COMPLETED);
    PlayerManager.persistNow();
  }

  private static async handleCompletion(): Promise<void> {
    AnnualSoundtrackCore.interrupt();
    if (PlayerManager.isSmartShuffleActive() &&
      PlayerManager.startedTrackToken === PlayerManager.trackSelectionToken) {
      // Natural completion counts as a play regardless of subsequent
      // replay/advance/stop (or sleep-timer stop on track end).
      const finished = PlayerManager.getCurrentSong();
      if (finished !== null) {
        ShuffleTasteRepository.notePlayed(stableKeyOf(finished), Date.now());
      }
    }
    // Sleep timer arbitration runs before repeat/advance decisions so that
    // repeat-one/all can never prevent a scheduled stop (Android parity).
    if (PlayerManager.sleepTimer.shouldStopOnTrackEnd(PlayerManager.engine.isLastInPlaylist())) {
      AvPlaylistBridge.abandon();
      PlayerManager.sleepTimer.cancel();
      PlayerManager.publishSleepState();
      await PlayerManager.finishPlayback();
      return;
    }
    // Natural track end is a local playback fact the session must forward
    // (upstream emits TRACK_FINISHED from handleTrackEnded). Emitted for every
    // non-sleep-stopped completion, including repeat-one replays: the room
    // decides what "next" means, the local repeat decision stays independent.
    const finishedCommand = PlayerManager.localCommand('TRACK_FINISHED');
    finishedCommand.queue = PlayerManager.queue.slice();
    finishedCommand.currentIndex = PlayerManager.engine.getCurrentQueueIndex();
    finishedCommand.positionMs = Math.max(0, PlayerManager.durationMs);
    PlayerManager.emitPlaybackCommand(finishedCommand);
    const action = PlayerManager.engine.onTrackEnded();
    if (action === TrackEndAction.REPLAY) {
      AvPlaylistBridge.abandon();
      if (PlayerManager.isCasting()) {
        const current = PlayerManager.getCurrentSong();
        if (current !== null) {
          PlayerManager.positionMs = 0;
          PlayerManager.playWhenReady = true;
          await PlayerManager.castSong(current, 0);
        }
        return;
      }
      const player = PlayerManager.player;
      if (player !== null) {
        try {
          // seek() returns void on this API level; the pending seek applies
          // before the play() below starts (same contract as in loadSong).
          player.seek(0, media.SeekMode.SEEK_PREV_SYNC);
          await player.play();
          if (player !== PlayerManager.player) {
            return;
          }
          PlayerManager.publishStatus(PlaybackStatus.PLAYING);
          return;
        } catch (error) {
          const e = error as Error;
          if (player !== PlayerManager.player) {
            return;
          }
          Logger.warn(`repeat-one restart failed: ${e.message}`);
        }
      }
      await PlayerManager.next(true);
      return;
    }
    if (action === TrackEndAction.ADVANCE) {
      // API 26 native-playlist handover first (gapless); every arbitration
      // above has already agreed to advance, so the kernel swap only decides
      // the *how*. Any mismatch or failure falls back to the loadSong path.
      const generation = PlayerManager.loadGeneration;
      if (!PlayerManager.isCasting() && await PlayerManager.tryNativeAdvance()) {
        return;
      }
      if (generation === PlayerManager.loadGeneration) {
        await PlayerManager.next(true);
      }
      return;
    }
    AvPlaylistBridge.abandon();
    await PlayerManager.finishPlayback();
  }

  /**
   * Gapless advance over the API 26 native playlist (AvPlaylistBridge). The
   * bridge holds the next (offline) source pre-added to the player's list;
   * advancing swaps media inside the kernel without the reset/prepare cycle
   * of loadSong. The native list never decides *whether* to advance — only
   * the *how* is delegated — so the sleep timer, the listen-together room
   * and repeat-one semantics all keep running in handleCompletion above.
   * Returns false (engine untouched) whenever the safe path must be taken.
   */
  private static async tryNativeAdvance(): Promise<boolean> {
    if (PlayerManager.isSmartShuffleActive()) {
      // Weighted plans cannot be predicted by a taste-less clone; use loadSong.
      AvPlaylistBridge.abandon();
      return false;
    }
    if (!AvPlaylistBridge.isPrimed()) {
      return false;
    }
    const delegate = PlayerManager.listenTogetherDelegate;
    if (delegate !== null && delegate.isListenTogetherActive()) {
      // The room arbitrates "next"; a locally primed handover would race it.
      AvPlaylistBridge.abandon();
      return false;
    }
    const primedIndex = AvPlaylistBridge.peekPrimedIndex();
    const force = advanceForceFor(PlayerManager.engine.repeatMode);
    if (peekNextIndex(PlayerManager.engine, force) !== primedIndex) {
      // The queue moved under us (mode toggle, mutation): the primed source
      // no longer matches the engine's decision.
      AvPlaylistBridge.abandon();
      return false;
    }
    const generation = PlayerManager.loadGeneration;
    const mediaUrl = AvPlaylistBridge.primedMediaUrl();
    if (!(await AvPlaylistBridge.advance())) {
      // Bridge latched itself off; the engine has not moved.
      return false;
    }
    if (generation !== PlayerManager.loadGeneration) {
      return true;
    }
    const target = PlayerManager.engine.next(force);
    PlayerManager.trackSelectionToken += 1;
    if (target !== primedIndex) {
      // Cannot happen (predicted above on a full clone); if it ever does,
      // engine and playback would diverge — recover through a full reload.
      Logger.warn(`PlayerManager native advance landed on ${target}, expected ${primedIndex}`);
      await PlayerManager.loadSong();
      return true;
    }
    const song = PlayerManager.getCurrentSong();
    if (song !== null) {
      PlayerManager.beginTrackTransition(song, 0);
      PlayerManager.setCurrentMediaUrl(mediaUrl);
    }
    // The kernel swapped to the primed offline source; the failure self-heal
    // must now point at THIS song's catalog row, not the previous track's
    // (a loadSong would have reset the key, but the native advance skips it).
    PlayerManager.catalogSourceKey = song !== null && song.platform !== MusicPlatform.LOCAL
      ? stableKeyOf(song)
      : '';
    PlayerManager.catalogSourceUrl = PlayerManager.catalogSourceKey.length > 0 ? mediaUrl : '';
    // The kernel already swapped the media; nudge the transport in case it
    // parked, and re-apply the speed the new source did not inherit.
    const player = PlayerManager.player;
    if (player !== null) {
      try {
        player.setSpeed(
          PlayerManager.toPlaybackSpeed(PlayerManager.speed * PlayerManager.listenTogetherSyncPlaybackRate)
        );
      } catch (error) {
        const e = error as Error;
        Logger.debug(`native advance setSpeed failed: ${e.message}`);
      }
      try {
        const selection = PlayerManager.trackSelectionToken;
        await player.play();
        if (player !== PlayerManager.player || selection !== PlayerManager.trackSelectionToken) {
          return true;
        }
        PlayerManager.startedTrackToken = selection;
        PlayerManager.publishStatus(PlaybackStatus.PLAYING);
      } catch (error) {
        const e = error as Error;
        Logger.warn(`native advance play failed: ${e.message}`);
      }
    }
    PlayerManager.persistNow();
    Logger.info(`PlayerManager native playlist advance to queue index ${primedIndex}`);
    return true;
  }

  private static primeNativeNextAsync(generation: number): void {
    void PlayerManager.primeNativeNext(generation).catch((error: Object) => {
      Logger.debug(`primeNativeNext failed: ${(error as Error).message}`);
    });
  }

  /**
   * Primes the native playlist with the next queue entry (AvPlaylistPolicy
   * gates: no session, no repeat-one, offline-resolvable next). Network
   * streams are never primed — see AvPlaylistPolicy.shouldPrimeNext.
   */
  private static async primeNativeNext(generation: number): Promise<void> {
    const song = PlayerManager.getCurrentSong();
    if (song === null) {
      return;
    }
    const delegate = PlayerManager.listenTogetherDelegate;
    const listenTogetherActive = delegate !== null && delegate.isListenTogetherActive();
    const force = advanceForceFor(PlayerManager.engine.repeatMode);
    const nextIndex = peekNextIndex(PlayerManager.engine, force);
    if (nextIndex < 0 || nextIndex >= PlayerManager.queue.length) {
      return;
    }
    const nextSong = PlayerManager.queue[nextIndex];
    const localPath = await PlayerManager.offlinePathFor(nextSong);
    if (generation !== PlayerManager.loadGeneration) {
      return;
    }
    if (!shouldPrimeNext({
      queueLength: PlayerManager.queue.length,
      repeatMode: PlayerManager.engine.repeatMode,
      nextIndex: nextIndex,
      listenTogetherActive: listenTogetherActive,
      nextOfflineAvailable: localPath.length > 0,
      enhancedShuffleActive: PlayerManager.isSmartShuffleActive()
    })) {
      return;
    }
    await AvPlaylistBridge.prime(nextIndex, localPath);
  }

  /** Sandbox/download path for an offline-playable song, '' when online-only. */
  private static async offlinePathFor(song: SongItem): Promise<string> {
    if (song.platform === MusicPlatform.LOCAL) {
      return song.localFilePath.length > 0 ? song.localFilePath : song.mediaUri;
    }
    const downloaded = await DownloadStorage.findCatalogEntry(song);
    return downloaded !== null ? downloaded.audioPath : '';
  }

  private static onTimeUpdate(timeMs: number): void {
    if (PlayerManager.status === PlaybackStatus.LOADING) {
      return;
    }
    if (PlayerManager.status === PlaybackStatus.PLAYING) {
      const delta = Math.max(0, timeMs - PlayerManager.lastTimeMs);
      PlayerManager.listenedMs += delta;
    }
    PlayerManager.lastTimeMs = timeMs;
    PlayerManager.positionMs = timeMs;
    const now = Date.now();
    PlayerManager.stallDetector.observe(now, timeMs);
    if (now - PlayerManager.lastPublishMs > 500) {
      PlayerManager.lastPublishMs = now;
      PlayerManager.publishPosition();
      // PLAYING-only: a stale timeUpdate from the previous track can still
      // arrive during a load transition, and its duration must not re-seed
      // the incoming song's bar scale.
      if (PlayerManager.status === PlaybackStatus.PLAYING) {
        PlayerManager.reconcileStreamDuration();
      }
    }
    if (now - PlayerManager.lastProgressPersistMs > 15000) {
      PlayerManager.lastProgressPersistMs = now;
      PlayerManager.schedulePersist(250);
    }
  }

  private static onPlayerError(error: BusinessError): void {
    PlayerManager.annualEnginePause = null;
    AnnualSoundtrackCore.interrupt();
    Logger.error(`AVPlayer error: code=${error.code} message=${error.message}`);
    PlayerManager.publishStatus(PlaybackStatus.ERROR);
    PlayerManager.stopContinuousTask();
    PlayerManager.rejectStateWaiters(error.message);
    if (PlayerManager.automaticReturnLoad === PlayerManager.loadGeneration) {
      PlayerManager.playWhenReady = false;
      return;
    }
    void PlayerManager.handleLoadFailure(PlayerManager.castReturnToken === PlayerManager.trackSelectionToken ?
      PlayerManager.restoredPositionMs : 0);
  }

  /**
   * Releases the AUDIO_PLAYBACK continuous task. Terminal paths (queue end,
   * sleep-timer stop, player error) funnel through here so the app never
   * holds a task without audible playback — the background guide suspends
   * apps that keep a task while the business has ended.
   */
  private static stopContinuousTask(): void {
    if (PlayerManager.context !== null) {
      BackgroundTaskRunner.stop(PlayerManager.context);
    }
  }

  /**
   * Audio focus arbitration: transient loss pauses with a resume intent,
   * permanent loss or device unplug pauses without one, and a resume hint
   * continues playback only when that intent exists. Ducking is handled by
   * the system itself.
   */
  private static onAudioInterrupt(event: audio.InterruptEvent): void {
    if (event.hintType === InterruptValues.HINT_PAUSE || event.hintType === InterruptValues.HINT_STOP ||
      event.hintType === InterruptValues.HINT_DUCK) {
      AnnualSoundtrackCore.interrupt();
    }
    const wasPlaying = PlayerManager.status === PlaybackStatus.PLAYING;
    const action = AudioInterruptPolicy.decide(
      event.hintType,
      event.forceType,
      wasPlaying,
      PlayerManager.resumeOnFocusRegain,
      SettingsRepository.getBoolean(SettingsRepository.KEY_MIX_AUDIO, true)
    );
    PlayerManager.applyInterruptAction(action);
  }

  private static onOutputDeviceChange(info: audio.AudioStreamDeviceChangeInfo): void {
    const action = AudioInterruptPolicy.decideForDeviceChange(info.changeReason);
    if (action === InterruptAction.PAUSE_PERMANENT) {
      AnnualSoundtrackCore.interrupt();
    }
    // Upstream #318/#359: a listener losing its output device keeps playing
    // muted instead of pausing — a local pause would desync the room, and the
    // safety resume can only catch up whole segments. #359 extends this to
    // every listener and makes the mute explicit-restore: the captured volume
    // only comes back when the user asks for it (play button / notification),
    // not merely because a new device appeared.
    const delegate = PlayerManager.listenTogetherDelegate;
    const listenerRouteLossMute = delegate !== null &&
      shouldMuteListenTogetherListenerForAudioRouteLoss(
        delegate.isListenTogetherActive(),
        delegate.isCurrentUserController()
      );
    const wasPlaying = PlayerManager.status === PlaybackStatus.PLAYING;
    if (action === InterruptAction.PAUSE_PERMANENT && listenerRouteLossMute) {
      PlayerManager.suppressPlaybackForListenTogetherRouteLoss('output_disconnect');
      return;
    }
    if (info.changeReason === InterruptValues.REASON_NEW_DEVICE_AVAILABLE
      && PlayerManager.audioRouteMuteRestoreVolume >= 0) {
      if (PlayerManager.audioRouteMuteRequiresExplicitRestore) {
        Logger.debug('listen-together route-loss mute kept until explicit restore (new device)');
        return;
      }
      PlayerManager.restorePlaybackAfterListenTogetherRouteMute(
        shouldRestoreListenTogetherRouteMuteVolume(true, wasPlaying), 'device_connected');
      return;
    }
    // Upstream `pauseForAudioRouteLoss`: a pinned listener losing its output
    // device arms the safety pause instead of the ordinary auto-resume intent,
    // because resuming locally would desync the room.
    if (action === InterruptAction.PAUSE_PERMANENT &&
      PlayerManager.listenTogetherDelegate !== null &&
      PlayerManager.listenTogetherDelegate.shouldUseListenerSafetyPause()) {
      PlayerManager.markListenTogetherSafetyPausePendingResume();
    }
    PlayerManager.applyInterruptAction(action);
  }

  // ---- 一起听听友路由丢失静音（上游 #318 suppress/clear/restore，#359 显式恢复） ----

  /** -1 = 未抑制；其余为待恢复音量（0..1）。 */
  private static audioRouteMuteRestoreVolume: number = -1;
  /** 上游 #359 `audioRouteMuteRequiresExplicitRestore`：静音只等用户显式恢复。 */
  private static audioRouteMuteRequiresExplicitRestore: boolean = false;

  /** 静音抑制是否生效（UI 播放按钮据此显示「恢复音量」）。 */
  static isListenTogetherAudioRouteMuteSuppressed(): boolean {
    return PlayerManager.audioRouteMuteRestoreVolume >= 0;
  }

  /** 抑制状态变化时发布给 UI（播放按钮图标随 suppress/restore 切换）。 */
  private static publishListenTogetherMuteSuppressed(): void {
    AppStorage.setOrCreate(
      PlaybackConstants.KEY_LT_MUTE_SUPPRESSED,
      PlayerManager.audioRouteMuteRestoreVolume >= 0
    );
  }

  /** 捕获当前音量并静音继续播（不暂停、不写设置，捕获值只记一次）。 */
  private static suppressPlaybackForListenTogetherRouteLoss(reason: string): void {
    if (PlayerManager.player === null) {
      return;
    }
    PlayerManager.volumeFader.cancel();
    if (PlayerManager.audioRouteMuteRestoreVolume < 0) {
      PlayerManager.audioRouteMuteRestoreVolume =
        SettingsRepository.getNumber(SettingsRepository.KEY_PLAYBACK_VOLUME, 1.0);
    }
    PlayerManager.audioRouteMuteRequiresExplicitRestore = true;
    PlayerManager.applyPlayerVolume(0);
    PlayerManager.publishListenTogetherMuteSuppressed();
    Logger.info(`listen-together listener muted for audio route loss (${reason})`);
  }

  /**
   * 显式恢复（上游 #359 `restoreAudioRouteMuteImpl`）：播放按钮/通知栏在静音态
   * 点击时恢复被捕获的音量而不是切换播放。
   */
  static restoreListenTogetherAudioRouteMute(): void {
    const captured = PlayerManager.audioRouteMuteRestoreVolume;
    if (captured < 0) {
      PlayerManager.audioRouteMuteRequiresExplicitRestore = false;
      return;
    }
    PlayerManager.audioRouteMuteRestoreVolume = -1;
    PlayerManager.audioRouteMuteRequiresExplicitRestore = false;
    PlayerManager.publishListenTogetherMuteSuppressed();
    Logger.info(`listen-together route-loss mute explicitly restored (captured=${captured})`);
    PlayerManager.volumeFader.snapTo(captured);
  }

  /** 解除静音抑制：仍在播放则恢复捕获音量，否则只解除（音量交给后续播放）。 */
  private static restorePlaybackAfterListenTogetherRouteMute(restoreVolume: boolean,
    reason: string): void {
    const captured = PlayerManager.audioRouteMuteRestoreVolume;
    if (captured < 0) {
      return;
    }
    // #359：听友的显式静音不随自动路径（如既有会话结束清理）静默恢复。
    if (PlayerManager.audioRouteMuteRequiresExplicitRestore && restoreVolume) {
      Logger.debug(`listen-together mute kept for explicit restore (${reason})`);
      return;
    }
    PlayerManager.audioRouteMuteRestoreVolume = -1;
    PlayerManager.audioRouteMuteRequiresExplicitRestore = false;
    PlayerManager.publishListenTogetherMuteSuppressed();
    Logger.info(`listen-together route-loss mute ${restoreVolume ? 'restored' : 'cleared'} `
      + `(${reason}, captured=${captured})`);
    if (restoreVolume) {
      PlayerManager.volumeFader.snapTo(captured);
    }
  }

  /** 会话结束/解除抑制的强制清理（不保留显式恢复意图）。 */
  static clearListenTogetherAudioRouteMute(reason: string): void {
    const captured = PlayerManager.audioRouteMuteRestoreVolume;
    PlayerManager.audioRouteMuteRestoreVolume = -1;
    PlayerManager.audioRouteMuteRequiresExplicitRestore = false;
    PlayerManager.publishListenTogetherMuteSuppressed();
    if (captured >= 0) {
      Logger.info(`listen-together route-loss mute cleared (${reason}, captured=${captured})`);
      PlayerManager.volumeFader.snapTo(captured);
    }
  }

  private static applyInterruptAction(action: InterruptAction): void {
    const player = PlayerManager.player;
    switch (action) {
      case InterruptAction.PAUSE_TRANSIENT:
        PlayerManager.annualEnginePause = null;
        PlayerManager.resumeOnFocusRegain = true;
        PlayerManager.playWhenReady = false;
        // The system owns this pause (and any ducking ramp); stop our fade
        // ticks instead of racing its volume handling.
        PlayerManager.volumeFader.cancel();
        PlayerManager.publishStatus(PlaybackStatus.PAUSED);
        // System-owned transient pause; focus regain resumes the same session.
        PlayerManager.flushPlaybackStatsAsync(false);
        break;
      case InterruptAction.PAUSE_PERMANENT:
        PlayerManager.annualEnginePause = null;
        PlayerManager.resumeOnFocusRegain = false;
        PlayerManager.playWhenReady = false;
        PlayerManager.volumeFader.cancel();
        // Unlike a forced focus loss, output-device loss (REASON_OLD_DEVICE_
        // UNAVAILABLE: BT/wired headset gone) does not stop the stream — the
        // system reroutes it to the next device (the speaker) still sounding.
        // The pause must be issued here (audio-output-device-change guide):
        // a hard pause, no fade, mirroring the upstream pauseForAudioRouteLoss.
        // A focus-loss STOP already had the stream acted on; this pause() is a
        // harmless no-op there.
        if (player !== null && PlayerManager.status === PlaybackStatus.PLAYING) {
          player.pause().catch((error: Object) => {
            const e = error as Error;
            Logger.warn(`hard pause on device loss failed: ${e.message}`);
          });
        }
        PlayerManager.publishStatus(PlaybackStatus.PAUSED);
        // Device-loss pause is still the same listening session if the user
        // presses play again: persist the time without counting a play.
        PlayerManager.flushPlaybackStatsAsync(false);
        PlayerManager.persistNow();
        break;
      case InterruptAction.RESUME:
        PlayerManager.resumeOnFocusRegain = false;
        PlayerManager.playWhenReady = true;
        PlayerManager.volumeFader.cancel();
        // A fade cut short by the interrupt must not resume into a muted or
        // half-faded player. Direct restore, no fade: the system may be
        // un-ducking at the same time and owns its own ramp.
        PlayerManager.volumeFader.snapTo(PlayerManager.getTargetVolume());
        if (player !== null && PlayerManager.status === PlaybackStatus.PAUSED) {
          // Focus recovery still lets stateChange publish the transport state.
          PlayerManager.resumeIfPrepared(PlayerManager.trackSelectionToken, false);
        }
        break;
      default:
        break;
    }
  }

  private static waitingStates: string[] = [];
  private static waitingResolve: (() => void) | null = null;
  private static waitingReject: ((reason: Error) => void) | null = null;
  private static waitingTimer: number = -1;
  // Silent-stall watchdog (audit A-3): detects PLAYING with a frozen
  // timeUpdate and routes it through the bounded load-failure recovery.
  private static readonly stallDetector: PlaybackStallDetector = new PlaybackStallDetector();
  private static stallCheckTimer: number = -1;

  private static waitForState(targets: string[], timeoutMs: number = 20000): Promise<void> {
    const player = PlayerManager.player;
    if (player !== null) {
      try {
        const current = player.state;
        if (current !== undefined && targets.indexOf(current) >= 0) {
          return Promise.resolve();
        }
      } catch (error) {
        const e = error as Error;
        Logger.debug(`read current AVPlayer state failed: ${e.message}`);
      }
    }
    return new Promise<void>((resolve, reject) => {
      PlayerManager.waitingStates = targets;
      PlayerManager.waitingResolve = resolve;
      PlayerManager.waitingReject = reject;
      PlayerManager.waitingTimer = setTimeout(() => {
        PlayerManager.waitingStates = [];
        PlayerManager.waitingResolve = null;
        PlayerManager.waitingReject = null;
        reject(new Error(`state wait timeout (${targets.join(',')})`));
      }, timeoutMs);
    });
  }

  private static notifyStateWaiters(state: string): void {
    if (PlayerManager.waitingResolve === null) {
      return;
    }
    if (PlayerManager.waitingStates.indexOf(state) >= 0) {
      const resolve = PlayerManager.waitingResolve;
      PlayerManager.clearStateWait();
      resolve();
    }
  }

  private static rejectStateWaiters(message: string): void {
    if (PlayerManager.waitingReject === null) {
      return;
    }
    const reject = PlayerManager.waitingReject;
    PlayerManager.clearStateWait();
    reject(new Error(message));
  }

  private static clearStateWait(): void {
    if (PlayerManager.waitingTimer >= 0) {
      clearTimeout(PlayerManager.waitingTimer);
      PlayerManager.waitingTimer = -1;
    }
    PlayerManager.waitingStates = [];
    PlayerManager.waitingResolve = null;
    PlayerManager.waitingReject = null;
  }

  private static async resumeIfPrepared(selection: number, publishImmediately: boolean = true): Promise<void> {
    const player = PlayerManager.player;
    if (player === null || selection !== PlayerManager.trackSelectionToken ||
      selection !== PlayerManager.progressTrackToken || !PlayerManager.playWhenReady) {
      return;
    }
    try {
      await player.play();
      if (player !== PlayerManager.player || selection !== PlayerManager.trackSelectionToken) {
        return;
      }
      PlayerManager.startedTrackToken = selection;
      if (!publishImmediately || !PlayerManager.playWhenReady) {
        return;
      }
      // Publish immediately: the async stateChange event can lag behind the
      // resolved play() and the UI would keep showing the old status
      // (audit A-20, completed->playing silent transition).
      PlayerManager.publishStatus(PlaybackStatus.PLAYING);
    } catch (error) {
      const e = error as Error;
      Logger.warn(`resumeIfPrepared failed: ${e.message}`);
    }
  }

  private static publishCurrentSong(song: SongItem): void {
    AppStorage.setOrCreate(PlaybackConstants.KEY_CURRENT_SONG, song.toJson());
    AppStorage.setOrCreate(PlaybackConstants.KEY_QUEUE_INDEX, PlayerManager.engine.getCurrentQueueIndex());
    CoverArtColorCache.onSongChanged(song.effectiveCoverUrl);
    PlayerManager.publishFavorite(song);
    PlayerManager.notify();
  }

  private static updateStallWatchdog(status: PlaybackStatus): void {
    if (!PlayerManager.isCasting() && status === PlaybackStatus.PLAYING) {
      PlayerManager.stallDetector.reset();
      if (PlayerManager.stallCheckTimer < 0) {
        // Seed a baseline from the moment the watchdog starts: without it
        // isStalled() stays false until the first timeUpdate arrives, so a
        // transport that never emits one would never be recovered.
        PlayerManager.stallDetector.observe(Date.now(), PlayerManager.positionMs);
        PlayerManager.stallCheckTimer = setInterval((): void => {
          PlayerManager.checkPlaybackStall();
        }, 5000);
      }
      return;
    }
    if (PlayerManager.stallCheckTimer >= 0) {
      clearInterval(PlayerManager.stallCheckTimer);
      PlayerManager.stallCheckTimer = -1;
    }
  }

  private static checkPlaybackStall(): void {
    if (PlayerManager.status !== PlaybackStatus.PLAYING || PlayerManager.player === null) {
      return;
    }
    if (!PlayerManager.stallDetector.isStalled(Date.now())) {
      return;
    }
    const stallAtMs = Math.max(0, PlayerManager.positionMs);
    Logger.warn(`PlayerManager: playback stalled (position frozen), recovering from ${stallAtMs}ms`);
    PlayerManager.stallDetector.reset();
    void PlayerManager.handleLoadFailure(stallAtMs, false);
  }

  private static publishStatus(status: PlaybackStatus): void {
    PlayerManager.status = status;
    PlayerManager.updateStallWatchdog(status);
    AppStorage.setOrCreate(PlaybackConstants.KEY_STATUS, status);
    PlayerManager.publishSessionPlaybackState();
    if (status !== PlaybackStatus.PLAYING && status !== PlaybackStatus.LOADING) {
      PlayerManager.restoreLyricMetadata();
    }
    PlayerManager.notify();
  }

  /**
   * Re-sends AVPlaybackState without touching the in-app feed.
   *
   * The system does not poll us: it extrapolates the control center's (and the
   * desktop lyric window's) progress from `position.elapsedTime` +
   * `updateTime` + `speed`. So a fresh datum is needed exactly when that
   * baseline moves, and never on a timer — which is why the 500ms
   * `publishPosition` throttle deliberately stays out of the session and only
   * feeds AppStorage.
   *
   * Seeking and changing the speed both move the baseline while `status` stays
   * the same, so neither is covered by publishStatus() alone.
   */
  private static publishSessionPlaybackState(): void {
    AVSessionManager.updatePlaybackState(
      PlayerManager.status,
      PlayerManager.positionMs,
      PlayerManager.effectivePlaybackSpeed(),
      PlayerManager.durationMs,
      PlayerManager.engine.repeatMode
    );
  }

  /**
   * The rate the player actually runs at, i.e. what the system must use to
   * extrapolate. Reporting the requested `speed` instead would drift whenever
   * the quantization in toPlaybackSpeed() rounds it to a different step.
   */
  private static effectivePlaybackSpeed(): number {
    return PlayerManager.isCasting() ? PlayerManager.castRate :
      effectivePlaybackRate(PlayerManager.speed * PlayerManager.listenTogetherSyncPlaybackRate);
  }

  private static publishPosition(): void {
    AppStorage.setOrCreate(PlaybackConstants.KEY_POSITION_MS, PlayerManager.positionMs);
    PlayerManager.publishLyricLine();
  }

  /**
   * Bridges lyric line changes into the AppStorage feed (floating bar) and,
   * when np.bt_lyric is on, into AVMetadata.singleLyricText (notification /
   * AVRCP lyric line, Android metadata-slot semantics).
   */
  private static publishLyricLine(): void {
    const line = LyricLineTracker.getInstance().onPosition(
      PlayerManager.positionMs,
      SettingsRepository.getNumber(SettingsRepository.KEY_LYRIC_OFFSET_MS, 0)
    );
    if (line === null) {
      return;
    }
    AppStorage.setOrCreate('player.currentLyricLine', line);
    if (!SettingsRepository.getBoolean(SettingsRepository.KEY_BT_LYRIC, false)) {
      return;
    }
    const index = PlayerManager.engine.getCurrentQueueIndex();
    if (index < 0 || index >= PlayerManager.queue.length) {
      return;
    }
    AVSessionManager.updateLyricLine(line, PlayerManager.queue[index]);
  }

  /** Clears the single-line lyric slot after a bt-lyric takeover on pause/stop. */
  private static restoreLyricMetadata(): void {
    if (!SettingsRepository.getBoolean(SettingsRepository.KEY_BT_LYRIC, false)) {
      return;
    }
    const index = PlayerManager.engine.getCurrentQueueIndex();
    if (index < 0 || index >= PlayerManager.queue.length) {
      return;
    }
    AVSessionManager.updateLyricLine(null, PlayerManager.queue[index]);
  }

  /**
   * Pushes the whole-song LRC to AVMetadata.lyric (the control center's
   * scrolling-lyrics source). Unlike the single-line slot this is not gated
   * on np.bt_lyric: it is the officially documented metadata field, not a
   * takeover of another field, so there is nothing to opt out of.
   */
  private static publishLyrics(lines: LyricLine[]): void {
    const index = PlayerManager.engine.getCurrentQueueIndex();
    if (index < 0 || index >= PlayerManager.queue.length) {
      return;
    }
    AVSessionManager.updateLyrics(lines, PlayerManager.queue[index]);
  }

  /**
   * Handles the control center's favorite button. `assetId` is matched
   * against the current song rather than searched across the queue: the
   * control center only ever shows the currently playing asset, and a stale
   * id (arriving after a track change) must not toggle the wrong song.
   */
  static async toggleFavoriteByAssetId(assetId: string): Promise<void> {
    const song = PlayerManager.currentSong();
    if (song === null) {
      return;
    }
    if (AVSessionManager.assetIdOf(song) !== assetId && !PlayerManager.cast?.matches(assetId)) {
      Logger.warn('AVSession toggleFavorite for a stale assetId, ignored');
      return;
    }
    await PlayerManager.toggleFavoriteForCurrentSong();
  }

  /**
   * Single entry point for flipping the current song's favorite state, shared
   * by the in-app button and the media control center so both observe the
   * same published flag.
   */
  static async toggleFavoriteForCurrentSong(): Promise<void> {
    const song = PlayerManager.currentSong();
    if (song === null) {
      return;
    }
    try {
      const favorite = await LocalPlaylistRepository.isFavorite(song);
      if (favorite) {
        await LocalPlaylistRepository.removeFavorite(song);
      } else {
        await LocalPlaylistRepository.addFavorite(song);
      }
      await PlayerManager.publishFavorite(song);
    } catch (error) {
      const e = error as Error;
      Logger.warn(`toggleFavorite failed: ${e.message}`);
    }
  }

  /**
   * Re-reads the favorite flag, publishes it to the UI feed and re-sends the
   * playback state so the control center's favorite icon matches.
   */
  private static async publishFavorite(song: SongItem): Promise<void> {
    const favorite = await LocalPlaylistRepository.isFavorite(song);
    AppStorage.setOrCreate(PlaybackConstants.KEY_FAVORITE, favorite);
    AVSessionManager.setFavorite(favorite);
    PlayerManager.publishStatus(PlayerManager.status);
  }

  private static currentSong(): SongItem | null {
    const index = PlayerManager.engine.getCurrentQueueIndex();
    if (index < 0 || index >= PlayerManager.queue.length) {
      return null;
    }
    return PlayerManager.queue[index];
  }

  private static publishDuration(): void {
    AppStorage.setOrCreate(PlaybackConstants.KEY_DURATION_MS, PlayerManager.durationMs);
    // The control center's progress bar reads AVMetadata.duration, so the real
    // length resolved by the player has to reach the session too, not just the
    // in-app feed (previously it only ever saw the catalog's declared length).
    const index = PlayerManager.engine.getCurrentQueueIndex();
    if (index < 0 || index >= PlayerManager.queue.length) {
      return;
    }
    AVSessionManager.updateDuration(PlayerManager.queue[index], PlayerManager.durationMs);
  }

  private static publishQueue(): void {
    AnnualSoundtrackCore.interrupt();
    PlayerManager.publishQueueSnapshot();
  }

  private static publishQueueSnapshot(): void {
    const queueIndex = PlayerManager.engine.getCurrentQueueIndex();
    const state = new QueueState(
      PlayerManager.queue,
      queueIndex,
      PlayerManager.engine.repeatMode === RepeatMode.ONE,
      PlayerManager.engine.shuffle
    );
    AppStorage.setOrCreate(PlaybackConstants.KEY_QUEUE_JSON, state.toJson());
    AppStorage.setOrCreate(PlaybackConstants.KEY_SHUFFLE, PlayerManager.engine.shuffle);
    AppStorage.setOrCreate(PlaybackConstants.KEY_REPEAT_MODE, PlayerManager.engine.repeatMode);
    PlayerManager.schedulePersist(250);
    PlayerManager.notify();
  }

  /**
   * Schedules a persisted-state write. Debounce mirrors the Android
   * STATE_PERSIST_DEBOUNCE_MS (250ms); pass 0 to flush immediately.
   */
  private static schedulePersist(debounceMs: number): void {
    if (PlayerManager.persistTimer >= 0) {
      clearTimeout(PlayerManager.persistTimer);
    }
    PlayerManager.persistTimer = setTimeout(() => {
      PlayerManager.persistTimer = -1;
      PlayerManager.persistNow();
    }, debounceMs);
  }

  /**
   * Writes the current session snapshot to preferences. Called by the
   * debounced timer, on pause, and from ability lifecycle callbacks where the
   * process may end soon.
   */
  static persistNow(): void {
    if (PlayerManager.persistTimer >= 0) {
      clearTimeout(PlayerManager.persistTimer);
      PlayerManager.persistTimer = -1;
    }
    const shufflePlanned = PlayerManager.engine.shuffle && PlayerManager.engine.isPlannedShuffle();
    const currentIndex = PlayerManager.engine.getCurrentQueueIndex();
    const plannedBag = shufflePlanned
      ? filterPersistedShufflePlan(PlayerManager.engine.getBag(), currentIndex)
      : [];
    const state = new PersistedPlaybackState(
      PlayerManager.queue,
      currentIndex,
      PlayerManager.progressTrackToken === PlayerManager.trackSelectionToken ?
        (PlayerManager.isCasting() ? PlayerManager.castConfirmedMs : PlayerManager.positionMs) : 0,
      PlayerManager.engine.repeatMode,
      PlayerManager.engine.shuffle,
      PlayerManager.speed,
      plannedBag,
      shufflePlanned,
      shufflePlanned ? PlayerManager.engine.getFuture() : []
    );
    PlaybackStateRepository.save(state);
    ShuffleTasteRepository.flush();
  }

  private static notify(): void {
    for (const listener of PlayerManager.listeners) {
      listener.onSnapshotChanged();
    }
  }
}
