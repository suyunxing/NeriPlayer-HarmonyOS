// SPDX-License-Identifier: GPL-3.0

import { avSession } from '@kit.AVSessionKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Logger } from '../../app/Logger';
import { toPlaybackSpeedStep } from '../PlaybackSpeedMap';
import { CastEvents, CastItem, CastPort, CastState } from './CastTypes';
import { SystemCastPolicy } from './SystemCastPolicy';

export class SystemCastPort implements CastPort {
  private controller: avSession.AVCastController;
  private events: CastEvents | null = null;
  private released: boolean = false;
  private commandsChanged: boolean = false;
  private itemChanged: boolean = false;
  private stateChanged: boolean = false;

  readonly supportedProtocols: number;

  constructor(controller: avSession.AVCastController, supportedProtocols: number = 0) {
    this.controller = controller;
    this.supportedProtocols = supportedProtocols;
  }

  private diagnostic(stage: string, code: number = 0): void {
    const safeCode = Number.isSafeInteger(code) && code > 0 && code <= 2147483647 ? code : 0;
    Logger.warn(`Cast controller stage=${stage} protocols=${this.supportedProtocols} code=${safeCode}`);
  }

  static queueItem(item: CastItem): avSession.AVQueueItem {
    const id = SystemCastPolicy.id(item.id);
    if (!id) {
      throw new Error('Invalid cast item id');
    }
    const description: avSession.AVMediaDescription = {
      assetId: id,
      mediaType: 'AUDIO',
      title: SystemCastPolicy.text(item.title),
      artist: SystemCastPolicy.text(item.artist),
      albumTitle: SystemCastPolicy.text(item.album),
      duration: Math.max(0, Math.floor(item.duration)),
      startPosition: Math.max(0, Math.floor(item.position)),
    };
    if (Number.isInteger(item.fd) && item.fd >= 0 && Number.isSafeInteger(item.length) && item.length > 0) {
      description.fdSrc = { fd: item.fd, offset: 0, length: item.length };
      description.mediaSize = item.length;
    } else if (item.fd === -1 && SystemCastPolicy.publicUri(item.uri)) {
      description.mediaUri = item.uri;
    } else {
      throw new Error('Invalid cast source');
    }
    const lyric = SystemCastPolicy.lyric(item.lyric);
    if (lyric) {
      description.lyricContent = lyric;
    }
    return { itemId: 0, description: description };
  }

  static playbackState(value: avSession.AVPlaybackState): CastState {
    const result: CastState = {};
    if (value.state === avSession.PlaybackState.PLAYBACK_STATE_PLAY ||
      value.state === avSession.PlaybackState.PLAYBACK_STATE_PAUSE) {
      result.playing = value.state === avSession.PlaybackState.PLAYBACK_STATE_PLAY;
    }
    if (value.position && value.position.elapsedTime >= 0) {
      result.position = value.position.elapsedTime;
    }
    const duration = value.duration ?? value.extras?.['duration'];
    if (typeof duration === 'number' && duration > 0) {
      result.duration = duration;
    }
    if (value.speed !== undefined && value.speed > 0) {
      result.speed = value.speed;
    }
    return result;
  }

  listen(events: CastEvents): void {
    if (this.released || this.events !== null) {
      return;
    }
    this.events = events;
    try {
      this.controller.on('playbackStateChange', 'all', (value: avSession.AVPlaybackState) => {
        this.stateChanged = true;
        if (value.state === avSession.PlaybackState.PLAYBACK_STATE_ERROR) {
          this.diagnostic('playback');
          this.events?.error();
        } else {
          this.events?.state(SystemCastPort.playbackState(value));
        }
      });
      this.controller.on('mediaItemChange', (item: avSession.AVQueueItem) => {
        this.itemChanged = true;
        this.events?.item(SystemCastPolicy.id(item.description?.assetId ?? ''));
      });
      this.controller.on('seekDone', (ms: number) => this.events?.seekDone(ms));
      this.controller.on('playPrevious', () => this.events?.next(-1));
      this.controller.on('playNext', () => this.events?.next(1));
      this.controller.on('endOfStream', () => this.events?.ended());
      this.controller.on('error', (error: BusinessError) => {
        this.diagnostic('error', error?.code);
        this.events?.error();
      });
      this.controller.on('validCommandChange', (names: avSession.AVCastControlCommandType[]) => {
        this.commandsChanged = true;
        this.publishCommands(names);
      });
    } catch {
      throw new Error('Cast event subscription failed');
    }
    // Initial values are advisory: a live event or a new prepare always wins the race.
    this.initialCommands();
    this.currentId().then((id: string) => {
      if (id && !this.itemChanged) {
        this.events?.item(id);
      }
    }).catch(() => {});
    this.state().then((value: CastState) => {
      if (!this.stateChanged) {
        this.events?.state(value);
      }
    }).catch(() => {});
  }

  private async initialCommands(): Promise<void> {
    try {
      const names = await this.controller.getValidCommands();
      if (!this.commandsChanged) {
        this.publishCommands(names);
      }
    } catch {
      if (!this.commandsChanged) {
        this.events?.commands(false, false);
      }
    }
  }

  private publishCommands(names: avSession.AVCastControlCommandType[]): void {
    this.events?.commands(names.includes('seek'), names.includes('setSpeed'));
  }

  private active(): avSession.AVCastController {
    if (this.released) {
      throw new Error('Cast controller released');
    }
    return this.controller;
  }

  async prepare(item: CastItem): Promise<void> {
    this.itemChanged = true;
    this.stateChanged = true;
    try {
      await this.active().prepare(SystemCastPort.queueItem(item));
    } catch (error) {
      this.diagnostic('prepare', (error as BusinessError)?.code);
      throw new Error('Cast prepare failed');
    }
  }

  async start(item: CastItem): Promise<void> {
    try {
      await this.active().start(SystemCastPort.queueItem(item));
    } catch (error) {
      this.diagnostic('start', (error as BusinessError)?.code);
      throw new Error('Cast start failed');
    }
  }

  async command(name: string, value?: number): Promise<void> {
    let command: avSession.AVCastControlCommand;
    if (name === 'play' || name === 'pause' || name === 'stop') {
      command = { command: name };
    } else if (name === 'seek' && value !== undefined && Number.isFinite(value) && value >= 0) {
      command = { command: 'seek', parameter: Math.floor(value) };
    } else if (name === 'setSpeed' && value !== undefined && Number.isFinite(value) && value > 0) {
      command = { command: 'setSpeed', parameter: toPlaybackSpeedStep(value) };
    } else {
      throw new Error('Invalid cast command');
    }
    try {
      await this.active().sendControlCommand(command);
    } catch {
      throw new Error('Cast command failed');
    }
  }

  async currentId(): Promise<string> {
    try {
      const item = await this.active().getCurrentItem();
      return SystemCastPolicy.id(item.description?.assetId ?? '');
    } catch {
      throw new Error('Cast item unavailable');
    }
  }

  async state(): Promise<CastState> {
    try {
      return SystemCastPort.playbackState(await this.active().getAVPlaybackState());
    } catch {
      throw new Error('Cast state unavailable');
    }
  }

  async release(): Promise<void> {
    if (this.released) {
      return;
    }
    this.released = true;
    if (this.events !== null) {
      this.events = null;
      // A disconnected controller can already reject individual off() calls.
      try { this.controller.off('playbackStateChange'); } catch (_) { /* already detached */ }
      try { this.controller.off('mediaItemChange'); } catch (_) { /* already detached */ }
      try { this.controller.off('seekDone'); } catch (_) { /* already detached */ }
      try { this.controller.off('playPrevious'); } catch (_) { /* already detached */ }
      try { this.controller.off('playNext'); } catch (_) { /* already detached */ }
      try { this.controller.off('endOfStream'); } catch (_) { /* already detached */ }
      try { this.controller.off('error'); } catch (_) { /* already detached */ }
      try { this.controller.off('validCommandChange'); } catch (_) { /* already detached */ }
    }
    try {
      await this.controller.release();
    } catch {
      // The system invalidates the controller on disconnect, before app cleanup.
    }
  }
}
