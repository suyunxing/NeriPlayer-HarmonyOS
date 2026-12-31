// SPDX-License-Identifier: GPL-3.0

import { media } from '@kit.MediaKit';
import { audio } from '@kit.AudioKit';
import { fileIo } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Logger } from '../../app/Logger';
import { SettingsRepository } from '../../data/SettingsRepository';
import { DownloadStorage } from '../../download/DownloadStorage';
import { MusicPlatform } from '../../model/MusicPlatform';
import { SongItem } from '../../model/SongItem';
import { StreamResolver } from '../../network/StreamResolver';
import { openLocalSong, playbackHeaders } from './PlaybackSource';
import { InterruptValues } from '../AudioInterruptPolicy';
import { VolumeFader } from '../VolumeFader';
import { AnnualClip, annualSeekMs } from './AnnualSoundtrackCore';

/** A disposable source. Never borrow the queue player's FD, cache or AVSession. */
export class AnnualAvClip implements AnnualClip {
  private player: media.AVPlayer | null = null;
  private file: fileIo.File | null = null;
  private disposed: boolean = false;
  private seekTimer: number = -1;
  private finishFade: (() => void) | null = null;
  private releasing: Promise<void> | null = null;
  private fader: VolumeFader = new VolumeFader((gain: number) => {
    try {
      this.player?.setVolume(gain);
    } catch (_) {
      Logger.debug('Annual clip: renderer unavailable during fade');
    }
  }, () => Date.now());

  async prepare(song: SongItem, ready: () => void, failed: () => void, ended: () => void,
    interrupted: () => void): Promise<void> {
    const player = await media.createAVPlayer();
    if (this.disposed) {
      await player.release();
      return;
    }
    this.player = player;
    player.on('error', (error: BusinessError) => {
      Logger.debug(`Annual clip: media error ${error.code}`);
      failed();
    });
    player.on('audioInterrupt', (event: audio.InterruptEvent) => {
      if (event.hintType === InterruptValues.HINT_PAUSE || event.hintType === InterruptValues.HINT_STOP ||
        event.hintType === InterruptValues.HINT_DUCK) {
        interrupted();
      }
    });
    player.on('audioOutputDeviceChangeWithInfo', (info: audio.AudioStreamDeviceChangeInfo) => {
      if (info.changeReason === InterruptValues.REASON_OLD_DEVICE_UNAVAILABLE) {
        interrupted();
      }
    });
    player.on('seekDone', () => this.finishSeek(ready));
    player.on('stateChange', (state: string) => {
      if (this.disposed) {
        return;
      }
      try {
        if (state === 'initialized') {
          player.audioRendererInfo = { usage: audio.StreamUsage.STREAM_USAGE_MUSIC, rendererFlags: 0 };
          player.prepare().catch(() => failed());
        } else if (state === 'prepared') {
          player.setVolume(0);
          this.fader.snapTo(0);
          this.seekOrStart(player, ready);
        } else if (state === 'completed') {
          ended();
        } else if (state === 'paused' || state === 'stopped') {
          interrupted();
        } else if (state === 'error') {
          failed();
        }
      } catch (_) {
        failed();
      }
    });
    await this.assignSource(player, song);
  }

  private async assignSource(player: media.AVPlayer, song: SongItem): Promise<void> {
    if (song.platform === MusicPlatform.LOCAL) {
      if (await openLocalSong(song, (uri: string): boolean => !this.disposed && this.openFile(player, uri))) {
        return;
      }
      throw new Error('Annual clip: local file unavailable');
    }
    const copy = await DownloadStorage.findCatalogEntry(song);
    if (this.disposed || (copy !== null && this.openFile(player, copy.audioPath))) {
      return;
    }
    // NetEase auto-fallback can cache a URL on its input. Keep that cache
    // private to this attempt, including when resolution outlives the page.
    const url = (await StreamResolver.resolveWithNeteaseAutoFallback(SongItem.fromJson(song.toJson()))).trim();
    if (this.disposed) {
      return;
    }
    if (!url.startsWith('https://') && !url.startsWith('http://')) {
      throw new Error('Annual clip: no network source');
    }
    const headers = playbackHeaders(url);
    const source = Object.keys(headers).length > 0 ? media.createMediaSourceWithUrl(url, headers)
      : media.createMediaSourceWithUrl(url);
    await player.setMediaSource(source);
  }

  private async seekOrStart(player: media.AVPlayer, ready: () => void): Promise<void> {
    const offset = annualSeekMs(player.duration);
    if (offset <= 0) {
      ready();
      return;
    }
    // Range-less chunked streams and unsupported seeks are still playable.
    // Neither a late range query nor a late seekDone may start a second play.
    this.seekTimer = setTimeout(() => this.finishSeek(ready), 900);
    try {
      const ranges = await player.getSeekableTimeRanges();
      if (this.seekTimer < 0 || this.disposed) {
        return;
      }
      if (ranges.some((range: media.Range) => range.min <= offset && offset < range.max)) {
        player.seek(offset);
        return;
      }
    } catch (_) {
      Logger.debug('Annual clip: seek unavailable, starting at head');
    }
    this.finishSeek(ready);
  }

  private finishSeek(ready: () => void): void {
    if (this.seekTimer >= 0 && !this.disposed) {
      clearTimeout(this.seekTimer);
      this.seekTimer = -1;
      ready();
    }
  }

  private openFile(player: media.AVPlayer, uri: string): boolean {
    const path = DownloadStorage.resolveFilePath(uri);
    if (path.length === 0) {
      return false;
    }
    let size: number = 0;
    try {
      this.file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      size = fileIo.statSync(this.file.fd).size;
    } catch (_) {
      this.closeFile();
      return false;
    }
    if (size <= 0) {
      this.closeFile();
      return false;
    }
    player.fdSrc = { fd: this.file.fd, offset: 0, length: size };
    return true;
  }

  async play(): Promise<void> {
    const player = this.player;
    if (this.disposed || player === null || player.state !== 'prepared') {
      throw new Error('Annual clip: not prepared');
    }
    await player.play();
    if (!this.disposed) {
      this.fader.fadeTo(SettingsRepository.getNumber(SettingsRepository.KEY_PLAYBACK_VOLUME, 1), 450);
    }
  }

  silence(): void {
    this.fader.snapTo(0);
    this.finishFade?.();
  }

  release(fade: boolean): Promise<void> {
    if (this.releasing === null) {
      this.releasing = this.dispose(fade);
    } else if (!fade) {
      this.silence();
    }
    return this.releasing;
  }

  private async dispose(fade: boolean): Promise<void> {
    this.disposed = true;
    if (this.seekTimer >= 0) {
      clearTimeout(this.seekTimer);
      this.seekTimer = -1;
    }
    const player = this.player;
    if (player === null) {
      return;
    }
    if (fade) {
      await new Promise<void>((resolve) => {
        const finish = (): void => {
          this.finishFade = null;
          resolve();
        };
        this.finishFade = finish;
        this.fader.fadeTo(0, 200, finish);
      });
    }
    this.silence();
    this.player = null;
    try {
      player.off('stateChange');
      player.off('seekDone');
      player.off('audioInterrupt');
      player.off('audioOutputDeviceChangeWithInfo');
      player.off('error');
    } catch (_) {
      Logger.debug('Annual clip: listener cleanup failed');
    }
    try {
      await player.release();
    } catch (_) {
      Logger.warn('Annual clip: player release failed');
    } finally {
      this.closeFile();
    }
  }

  private closeFile(): void {
    const file = this.file;
    this.file = null;
    if (file !== null) {
      try {
        fileIo.closeSync(file);
      } catch (_) {
        Logger.warn('Annual clip: file close failed');
      }
    }
  }
}
