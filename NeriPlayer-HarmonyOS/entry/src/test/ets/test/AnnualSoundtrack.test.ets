// SPDX-License-Identifier: GPL-3.0

import { PlayerManager } from '../../../main/ets/player/PlayerManager';
import { AnnualSoundtrackSession } from '../../../main/ets/player/annual/AnnualSoundtrackSession';
import { PlaybackStatus } from '../../../main/ets/player/PlaybackConstants';
import { describe, it, expect, MockKit } from '@ohos/hypium';
import { SongItem } from '../../../main/ets/model/SongItem';
import {
  AnnualClip, AnnualSoundtrackCore, AnnualTimer, AnnualTransport, annualSeekMs
} from '../../../main/ets/player/annual/AnnualSoundtrackCore';

// Let queued release, pause and play confirmations run, without wall-clock sleeps.
async function settle(): Promise<void> {
  for (let count = 0; count < 8; count++) {
    await Promise.resolve();
  }
}

class FakeClip implements AnnualClip {
  songId: number = -1;
  plays: number = 0;
  releases: number = 0;
  fading: boolean = false;
  failPlay: boolean = false;
  delayRelease: boolean = false;
  ready: () => void = () => {};
  fail: () => void = () => {};
  interrupt: () => void = () => {};
  finishRelease: () => void = () => {};

  prepare(song: SongItem, ready: () => void, failed: () => void, ended: () => void,
    interrupted: () => void): Promise<void> {
    this.songId = song.id;
    this.ready = ready;
    this.fail = failed;
    this.interrupt = interrupted;
    return Promise.resolve();
  }

  play(): Promise<void> {
    this.plays++;
    return this.failPlay ? Promise.reject(new Error('play failed')) : Promise.resolve();
  }

  silence(): void {
    // Silence can cut a fade short, but not the engine's asynchronous release.
    if (this.fading) {
      this.fading = false;
      this.finishRelease();
    }
  }

  release(fade: boolean): Promise<void> {
    this.fading = fade;
    this.releases++;
    return this.delayRelease ? new Promise<void>((resolve) => {
      this.finishRelease = resolve;
    }) : Promise.resolve();
  }
}

class Rig implements AnnualTransport, AnnualTimer {
  permitted: boolean = true;
  active: boolean = true;
  track: string = 'selection:1';
  pauses: number = 0;
  resumes: number = 0;
  confirm: (paused: boolean) => void = () => {};
  clips: FakeClip[] = [];
  status: string = '';
  session: AnnualSoundtrackCore = new AnnualSoundtrackCore((status: string) => {
    this.status = status;
  }, this, this);
  alarm: () => void = () => {};
  delay: number = -1;
  private serial: number = 0;

  after(ms: number, callback: () => void): number {
    this.delay = ms;
    this.alarm = callback;
    return ++this.serial;
  }

  cancel(id: number): void {
    if (id === this.serial) {
      this.delay = -1;
      this.alarm = () => {};
    }
  }

  allowed(): boolean { return this.permitted; }
  selection(): string { return this.track; }
  quiet(): boolean { return !this.active; }
  playing(): boolean { return this.active; }

  pause(): Promise<boolean> {
    this.pauses++;
    return new Promise<boolean>((resolve) => {
      this.confirm = (paused: boolean) => {
        this.active = !paused;
        resolve(paused);
      };
    });
  }

  resume(): Promise<void> {
    this.resumes++;
    this.active = true;
    return Promise.resolve();
  }

  createClip(): AnnualClip {
    const clip = new FakeClip();
    this.clips.push(clip);
    return clip;
  }

  async prepare(): Promise<FakeClip> {
    this.session.show([new SongItem(1), new SongItem(2), new SongItem(3)]);
    this.alarm();
    await settle();
    return this.clips[0];
  }

  async start(): Promise<FakeClip> {
    const clip = await this.prepare();
    clip.ready();
    this.confirm(true);
    await settle();
    return clip;
  }
}

// Keep the real PlayerManager command and state-change paths; only the engine is delayed.
class DelayedPlayer {
  state: string = 'playing';
  plays: number = 0;

  pause(): Promise<void> {
    return Promise.resolve();
  }

  setVolume(_gain: number): void {}

  play(): Promise<void> {
    this.plays++;
    this.state = 'playing';
    return Promise.resolve();
  }
}

interface HandoffScenario {
  thenPause?: boolean;
  switchTrack?: boolean;
  late?: boolean;
  playAfterTimeout?: boolean;
  noPlay?: boolean;
  interrupt?: boolean;
  stateFirst?: boolean;
}

async function playDuringHandoff(scenario: HandoffScenario): Promise<number> {
  const mocks = new MockKit();
  const engine = new DelayedPlayer();
  try {
    mocks.mockProperty(PlayerManager, 'player', engine);
    mocks.mockProperty(PlayerManager, 'annualEnginePause', null);
    mocks.mockProperty(PlayerManager, 'status', PlaybackStatus.PLAYING);
    mocks.mockProperty(PlayerManager, 'playWhenReady', true);
    mocks.mockProperty(PlayerManager, 'pauseGeneration', 0);
    mocks.mockProperty(PlayerManager, 'trackSelectionToken', 1);
    mocks.mockProperty(PlayerManager, 'progressTrackToken', 1);
    mocks.mockProperty(PlayerManager, 'startedTrackToken', 1);
    mocks.mockProperty(PlayerManager, 'resumeOnFocusRegain', false);
    mocks.mockProperty(PlayerManager, 'getCurrentSong', (): SongItem => new SongItem(1));
    mocks.mockProperty(PlayerManager, 'getFadeOutMs', (): number => 0);
    mocks.mockProperty(PlayerManager, 'getTargetVolume', (): number => 1);
    mocks.mockProperty(PlayerManager, 'publishStatus', (status: PlaybackStatus): void => {
      mocks.mockProperty(PlayerManager, 'status', status);
    });
    mocks.mockProperty(PlayerManager, 'schedulePersist', (): void => {});
    mocks.mockProperty(PlayerManager, 'stopContinuousTask', (): void => {});
    mocks.mockProperty(PlayerManager, 'flushPlaybackStatsAsync', (): void => {});
    const signal = mocks.mockPrivateFunc(PlayerManager, 'onPlayerStateChange') as (state: string) => void;
    const transport = PlayerManager.annualTransport(() => new FakeClip());
    const pending = transport.pause();
    if (scenario.playAfterTimeout) {
      expect(await pending).assertFalse();
    }
    if (!scenario.noPlay) {
      await PlayerManager.play();
    }
    if (scenario.stateFirst) {
      engine.state = 'paused';
    }
    expect(engine.plays).assertEqual(0);
    if (scenario.late) {
      expect(await pending).assertFalse();
    }
    if (scenario.interrupt) {
      AnnualSoundtrackCore.interrupt();
    }
    if (scenario.thenPause) {
      await PlayerManager.pause();
    }
    if (scenario.switchTrack) {
      mocks.mockProperty(PlayerManager, 'trackSelectionToken', 2);
    }
    engine.state = 'paused';
    signal('paused');
    await pending;
    await settle();
    if (scenario.interrupt) {
      expect(PlayerManager.getStatus()).assertEqual(PlaybackStatus.PAUSED);
      expect(transport.quiet()).assertTrue();
    }
    return engine.plays;
  } finally {
    mocks.clear(PlayerManager);
  }
}

async function replayDuringClose(pause: boolean): Promise<void> {
  const rig = new Rig();
  const mocks = new MockKit();
  const engine = new DelayedPlayer();
  engine.state = 'paused';
  let queue = [new SongItem(1)];
  let starts = 0;
  try {
    mocks.mockProperty(PlayerManager, 'player', null);
    mocks.mockProperty(PlayerManager, 'playWhenReady', false);
    mocks.mockProperty(PlayerManager, 'resumeOnFocusRegain', false);
    mocks.mockProperty(PlayerManager, 'playPlaylist', (songs: SongItem[], index: number): Promise<void> => {
      queue = songs.slice(index);
      starts++;
      return engine.play();
    });
    const clip = await rig.start();
    clip.delayRelease = true;
    const replay = AnnualSoundtrackSession.replayAfterRelease([new SongItem(2)], () => rig.session.close(false),
      (): boolean => true, () => { throw new Error('Unexpected replay failure'); });
    await settle();
    expect(clip.releases).assertEqual(1);
    expect(starts).assertEqual(0);
    if (pause) {
      await PlayerManager.pause();
    }
    clip.finishRelease();
    const started = await replay;
    expect(queue[0].id).assertEqual(pause ? 1 : 2);
    expect(engine.plays).assertEqual(pause ? 0 : 1);
    expect(starts).assertEqual(pause ? 0 : 1);
    expect(started).assertEqual(!pause);
    expect(rig.resumes).assertEqual(0);
  } finally {
    rig.clips[0]?.finishRelease();
    await rig.session.close(false);
    mocks.clear(PlayerManager);
  }
}

export default function annualSoundtrackTest(): void {
  describe('AnnualSoundtrack', () => {
    it('timeoutRestoresOriginalIntentWhenPausedArrivesWithoutAnotherPlay', 0, async () => {
      expect(await playDuringHandoff({ late: true, noPlay: true })).assertEqual(1);
    });

    it('timeoutAlsoRestoresWhenEngineStateChangesBeforeTheNotification', 0, async () => {
      expect(await playDuringHandoff({ late: true, noPlay: true, stateFirst: true })).assertEqual(1);
    });

    it('timeoutCannotRestoreAfterExternalInterruption', 0, async () => {
      expect(await playDuringHandoff({ late: true, noPlay: true, interrupt: true })).assertEqual(0);
    });

    it('latePauseAfterBackgroundLeavesThePlayerReadyForAnotherPreview', 0, async () => {
      expect(await playDuringHandoff({ late: true, noPlay: true, stateFirst: true, interrupt: true })).assertEqual(0);
    });

    it('timeoutCannotRestoreAfterUserPauseOrTrackReplacement', 0, async () => {
      expect(await playDuringHandoff({ late: true, noPlay: true, thenPause: true })).assertEqual(0);
      expect(await playDuringHandoff({ late: true, noPlay: true, switchTrack: true })).assertEqual(0);
    });

    it('systemPauseDuringAnnualReleaseCancelsQueueReplacementAndPlayback', 0, async () => {
      await replayDuringClose(true);
    });

    it('annualReleaseAloneCommitsReplayExactlyOnce', 0, async () => {
      await replayDuringClose(false);
    });

    it('castConnectionRevokesAudiblePreviewEvenIfTheRouteReturnsToLocal', 0, async () => {
      const mocks = new MockKit();
      const rig = new Rig();
      try {
        mocks.mockProperty(AppStorage, 'setOrCreate', (): void => {});
        const phase = mocks.mockPrivateFunc(PlayerManager, 'castPhase') as
          (name: string, device: string, progress: number) => void;
        const clip = await rig.start();
        phase('local', '', -1);
        expect(clip.releases).assertEqual(0);
        phase('connecting', '', -1);
        phase('local', '', -1);
        await rig.session.close(true);
        expect(rig.status).assertEqual('interrupted');
        expect(clip.releases).assertEqual(1);
        expect(clip.fading).assertFalse();
        expect(rig.resumes).assertEqual(0);
      } finally {
        await rig.session.close(false);
        mocks.clear(PlayerManager);
        mocks.clear(AppStorage);
      }
    });

    it('castBlocksAnnualPlaybackWhileConnectingRemoteOrReturning', 0, () => {
      const mocks = new MockKit();
      let phase = 'local';
      let active = false;
      try {
        mocks.mockProperty(AppStorage, 'get', (): string => phase);
        mocks.mockProperty(PlayerManager, 'isCasting', (): boolean => active);
        expect(PlayerManager.canReplayAnnual()).assertTrue();
        phase = 'connecting';
        expect(PlayerManager.canReplayAnnual()).assertFalse();
        active = true;
        for (const value of ['preparing', 'remote', 'returning', 'failed', 'local']) {
          phase = value;
          expect(PlayerManager.canReplayAnnual()).assertFalse();
        }
        active = false;
        expect(PlayerManager.canReplayAnnual()).assertTrue();
      } finally {
        mocks.clear(PlayerManager);
        mocks.clear(AppStorage);
      }
    });

    it('pendingCastConnectionDoesNotSwallowExplicitMainPlayerPlay', 0, async () => {
      const mocks = new MockKit();
      try {
        mocks.mockProperty(AppStorage, 'get', (): string => 'connecting');
        expect(PlayerManager.canReplayAnnual()).assertFalse();
        expect(await playDuringHandoff({})).assertEqual(1);
      } finally {
        mocks.clear(AppStorage);
      }
    });

    it('explicitPlaySurvivesAnnualPauseConfirmationOnlyForTheCurrentTrack', 0, async () => {
      expect(await playDuringHandoff({})).assertEqual(1);
      expect(await playDuringHandoff({ thenPause: true })).assertEqual(0);
      expect(await playDuringHandoff({ switchTrack: true })).assertEqual(0);
    });

    it('explicitPlayStillWinsWhenTheEnginePausesAfterThePreviewDeadline', 0, async () => {
      expect(await playDuringHandoff({ late: true })).assertEqual(1);
      expect(await playDuringHandoff({ late: true, thenPause: true })).assertEqual(0);
    });

    it('firstPlayBetweenTimeoutAndPauseConfirmationIsStillHonoured', 0, async () => {
      expect(await playDuringHandoff({ playAfterTimeout: true })).assertEqual(1);
    });

    it('metadataPublishKeepsPreviewAndRestoresButQueueEditsRevokeIt', 0, async () => {
      const mocks = new MockKit();
      const rig = new Rig();
      const edited = new Rig();
      try {
        const songs = [new SongItem(1), new SongItem(2)];
        mocks.mockProperty(PlayerManager, 'queue', songs);
        mocks.mockProperty(PlayerManager, 'schedulePersist', (): void => {});
        mocks.mockProperty(PlayerManager, 'notify', (): void => {});
        mocks.mockProperty(AppStorage, 'setOrCreate', (): void => {});
        const clip = await rig.start();
        const update = new SongItem(1);
        update.customName = 'matched';
        PlayerManager.applySongMetadataUpdate(update);
        expect(PlayerManager.getQueue()[0].displayName).assertEqual('matched');
        expect(clip.releases).assertEqual(0);
        await rig.session.close(true);
        expect(rig.resumes).assertEqual(1);
        await edited.start();
        PlayerManager.reverseQueue();
        expect(edited.status).assertEqual('interrupted');
        await edited.session.close(true);
        expect(edited.resumes).assertEqual(0);
      } finally {
        await rig.session.close(false);
        await edited.session.close(false);
        mocks.clear(AppStorage);
        mocks.clear(PlayerManager);
      }
    });

    it('clampsOneThirdSeekToThePlayableWindow', 0, () => {
      expect(annualSeekMs(180000)).assertEqual(60000);
      expect(annualSeekMs(18000)).assertEqual(3000);
      expect(annualSeekMs(10000)).assertEqual(0);
      expect(annualSeekMs(-1)).assertEqual(0);
      expect(annualSeekMs(Number.NaN)).assertEqual(0);
    });

    it('debouncesAndIgnoresSupersededPrepareAndErrors', 0, async () => {
      const rig = new Rig();
      rig.session.show([new SongItem(9)]);
      const late = rig.alarm;
      expect(rig.delay).assertEqual(250);
      const old = await rig.prepare();
      late();
      rig.session.show([new SongItem(4)]);
      old.ready();
      old.fail();
      rig.alarm();
      await settle();
      expect(old.releases).assertEqual(1);
      expect(rig.clips.length).assertEqual(2);
      expect(rig.clips[1].songId).assertEqual(4);
      expect(rig.pauses).assertEqual(0);
      await rig.session.close(true);
    });

    it('waitsForRealPauseAndReusesAdjacentClipThenEnds', 0, async () => {
      const rig = new Rig();
      const clip = await rig.prepare();
      expect(rig.pauses).assertEqual(0);
      clip.ready();
      await settle();
      expect(clip.plays).assertEqual(0);
      rig.confirm(true);
      await settle();
      rig.session.show([new SongItem(1)]);
      expect(rig.delay).assertEqual(15000);
      expect(rig.status).assertEqual('playing');
      expect(clip.plays).assertEqual(1);
      rig.alarm();
      expect(rig.status).assertEqual('ended');
      expect(clip.fading).assertTrue();
      expect(rig.resumes).assertEqual(0);
      await rig.session.close(true);
      await rig.session.close(true);
      expect(rig.resumes).assertEqual(1);
    });

    it('muteHoldsPauseUntilExit', 0, async () => {
      const rig = new Rig();
      const clip = await rig.start();
      rig.session.mute();
      clip.fail();
      await settle();
      expect(rig.status).assertEqual('muted');
      expect(clip.releases).assertEqual(1);
      expect(rig.resumes).assertEqual(0);
      await rig.session.close(true);
      expect(rig.resumes).assertEqual(1);
    });

    it('failedPlayThenTimeoutGivesBackOnlyOnce', 0, async () => {
      const rig = new Rig();
      const clip = await rig.prepare();
      clip.failPlay = true;
      clip.ready();
      rig.confirm(true);
      await settle();
      clip.fail();
      expect(rig.clips[1].songId).assertEqual(2);
      expect(rig.delay).assertEqual(8000);
      rig.alarm();
      rig.clips[1].ready();
      await settle();
      expect(rig.clips.length).assertEqual(2);
      expect(rig.clips[1].releases).assertEqual(1);
      expect(rig.status).assertEqual('silent');
      await rig.session.close(true);
      expect(rig.resumes).assertEqual(1);
    });

    it('freshPauseAfterFailedChapterReturnedOwnership', 0, async () => {
      const rig = new Rig();
      const first = await rig.start();
      first.fail();
      await settle();
      rig.clips[1].fail();
      await settle();
      expect(rig.status).assertEqual('silent');
      expect(rig.resumes).assertEqual(1);
      rig.session.show([new SongItem(4)]);
      rig.alarm();
      await settle();
      const next = rig.clips[2];
      next.ready();
      await settle();
      expect(rig.pauses).assertEqual(2);
      expect(next.plays).assertEqual(0);
      rig.confirm(true);
      await settle();
      expect(next.plays).assertEqual(1);
      await rig.session.close(true);
      expect(rig.resumes).assertEqual(2);
    });

    it('unconfirmedPauseNeverStartsOrRestores', 0, async () => {
      const rig = new Rig();
      const clip = await rig.prepare();
      clip.ready();
      rig.confirm(false);
      await settle();
      expect(rig.status).assertEqual('silent');
      expect(clip.plays).assertEqual(0);
      await rig.session.close(true);
      expect(rig.resumes).assertEqual(0);
    });

    it('newChapterDuringPauseSharesConfirmationButNotPlayer', 0, async () => {
      const rig = new Rig();
      const old = await rig.prepare();
      old.ready();
      rig.session.show([new SongItem(8)]);
      rig.alarm();
      await settle();
      const next = rig.clips[1];
      next.ready();
      rig.confirm(true);
      await settle();
      expect(rig.pauses).assertEqual(1);
      expect(old.plays).assertEqual(0);
      expect(next.plays).assertEqual(1);
      await rig.session.close(true);
      expect(rig.resumes).assertEqual(1);
    });

    it('neverResumesOriginallyPausedMusic', 0, async () => {
      const rig = new Rig();
      rig.active = false;
      const clip = await rig.start();
      expect(clip.plays).assertEqual(1);
      await rig.session.close(true);
      expect(rig.pauses).assertEqual(0);
      expect(rig.resumes).assertEqual(0);
    });

    it('rejectsLoadingSafetyMuteOrRoomBeforeAndAfterPrepare', 0, async () => {
      const rig = new Rig();
      rig.permitted = false;
      rig.session.show([new SongItem(1)]);
      expect(rig.status).assertEqual('interrupted');
      expect(rig.clips.length).assertEqual(0);
      const next = new Rig();
      const clip = await next.prepare();
      next.permitted = false;
      clip.ready();
      expect(next.pauses).assertEqual(0);
      expect(clip.plays).assertEqual(0);
      await next.session.close(false);
    });

    it('externalControlRevokesPendingPauseAndBlocksFutureChapters', 0, async () => {
      const rig = new Rig();
      const clip = await rig.prepare();
      clip.ready();
      AnnualSoundtrackCore.interrupt();
      rig.confirm(true);
      rig.session.show([new SongItem(8)]);
      await rig.session.close(true);
      expect(rig.status).assertEqual('interrupted');
      expect(clip.plays).assertEqual(0);
      expect(rig.resumes).assertEqual(0);
    });

    it('unplugDuringClosingFadeOverridesOrdinaryResume', 0, async () => {
      const rig = new Rig();
      const clip = await rig.start();
      clip.delayRelease = true;
      const closed = rig.session.close(true);
      clip.interrupt();
      await closed;
      expect(clip.fading).assertFalse();
      expect(rig.resumes).assertEqual(0);
    });

    it('selectionOrQueueChangePreventsResume', 0, async () => {
      const rig = new Rig();
      await rig.start();
      rig.track = 'selection:2';
      await rig.session.close(true);
      expect(rig.resumes).assertEqual(0);
    });

    it('closeDuringPauseRecoversMainButNeverStartsClip', 0, async () => {
      const rig = new Rig();
      const clip = await rig.prepare();
      clip.ready();
      const closing = rig.session.close(true);
      rig.confirm(true);
      await closing;
      expect(clip.plays).assertEqual(0);
      expect(rig.resumes).assertEqual(1);
    });
  });
}
