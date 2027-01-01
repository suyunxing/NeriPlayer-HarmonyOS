// SPDX-License-Identifier: GPL-3.0

import { SongItem } from '../../model/SongItem';
import { stableKeyOf } from '../../model/SongIdentity';

export interface AnnualClip {
  prepare(song: SongItem, ready: () => void, failed: () => void, ended: () => void,
    interrupted: () => void): Promise<void>;
  play(): Promise<void>;
  silence(): void;
  release(fade: boolean): Promise<void>;
}

export interface AnnualTransport {
  allowed: () => boolean;
  selection: () => string;
  playing: () => boolean;
  quiet: () => boolean;
  pause: () => Promise<boolean>;
  resume: () => Promise<void>;
  createClip: () => AnnualClip;
}

export interface AnnualTimer {
  after(ms: number, callback: () => void): number;
  cancel(id: number): void;
}

class SystemTimer implements AnnualTimer {
  after(ms: number, callback: () => void): number {
    return setTimeout(callback, ms);
  }

  cancel(id: number): void {
    clearTimeout(id);
  }
}

export const ANNUAL_CLIP_MS: number = 15000;

/** Use the actual demuxed duration, not a possibly longer catalog duration. */
export function annualSeekMs(duration: number): number {
  if (!Number.isFinite(duration) || duration <= ANNUAL_CLIP_MS) {
    return 0;
  }
  return Math.floor(Math.min(duration / 3, duration - ANNUAL_CLIP_MS));
}

/** One live report, including its debounce, pending handoff and closing fade. */
export class AnnualSoundtrackCore {
  private static active: AnnualSoundtrackCore | null = null;
  private static revision: number = 0;
  private readonly transport: AnnualTransport;
  private readonly timer: AnnualTimer;
  private readonly changed: (status: string) => void;
  private generation: number = 0;
  private alarm: number = -1;
  private clip: AnnualClip | null = null;
  private retiring: AnnualClip | null = null;
  private drained: Promise<void> = Promise.resolve();
  private key: string = '';
  private audible: boolean = false;
  private fallback: SongItem | null = null;
  private pendingPause: Promise<boolean> = Promise.resolve(true);
  private borrowed: string | null = null;
  private revoked: boolean = false;
  private closing: Promise<void> | null = null;

  constructor(changed: (status: string) => void, transport: AnnualTransport, timer: AnnualTimer = new SystemTimer()) {
    this.changed = changed;
    this.transport = transport;
    this.timer = timer;
  }

  static controlRevision(): number {
    return AnnualSoundtrackCore.revision;
  }

  static interrupt(): void {
    // The session may already be detached while replay awaits its release.
    // Borrowing, returning and closing a preview do not count as commands.
    AnnualSoundtrackCore.revision++;
    const active = AnnualSoundtrackCore.active;
    if (active !== null) {
      active.revoke();
    }
  }

  show(songs: SongItem[]): void {
    if (this.closing !== null || this.revoked) {
      return;
    }
    if (AnnualSoundtrackCore.active !== this) {
      AnnualSoundtrackCore.interrupt();
      AnnualSoundtrackCore.active = this;
    }
    if (!this.transport.allowed()) {
      this.revoke();
      return;
    }
    const first = songs.length > 0 ? stableKeyOf(songs[0]) : '';
    if (this.clip !== null && first === this.key) {
      this.fallback = this.alternative(songs, first);
      return;
    }
    const id = this.cancel(true);
    if (songs.length === 0) {
      this.failedAll(id);
      return;
    }
    this.fallback = this.alternative(songs, first);
    const song = songs[0];
    this.alarm = this.timer.after(250, () => this.start(id, song));
    this.changed('preparing');
  }

  private alternative(songs: SongItem[], first: string): SongItem | null {
    return songs.length > 1 && stableKeyOf(songs[1]) !== first ? songs[1] : null;
  }

  mute(): void {
    if (!this.revoked && this.closing === null) {
      this.cancel(false);
      // Deliberately keep a borrowed pause until ordinary exit or explicit unmute.
      this.changed('muted');
    }
  }

  close(resume: boolean): Promise<void> {
    if (!resume) {
      this.revoke();
    }
    if (this.closing === null) {
      const id = this.cancel(resume && !this.revoked);
      this.closing = this.finish(id);
    }
    return this.closing;
  }

  private async finish(id: number): Promise<void> {
    await this.giveBack(id);
    if (AnnualSoundtrackCore.active === this) {
      AnnualSoundtrackCore.active = null;
    }
  }

  private revoke(): void {
    if (this.revoked) {
      return;
    }
    this.revoked = true;
    this.borrowed = null;
    this.cancel(false);
    if (AnnualSoundtrackCore.active === this) {
      AnnualSoundtrackCore.active = null;
    }
    if (this.closing === null) {
      this.changed('interrupted');
    }
  }

  private clearAlarm(): void {
    if (this.alarm >= 0) {
      this.timer.cancel(this.alarm);
      this.alarm = -1;
    }
  }

  private cancel(fade: boolean): number {
    this.generation++;
    this.clearAlarm();
    this.fallback = null;
    if (!fade) {
      this.retiring?.silence();
    }
    const old = this.clip;
    this.clip = null;
    if (old !== null) {
      this.retiring = old;
      this.drained = old.release(fade && this.audible).then(() => {
        this.retiring = null;
      });
    }
    this.audible = false;
    return this.generation;
  }

  private async start(id: number, song: SongItem): Promise<void> {
    await this.drained;
    if (id !== this.generation) {
      return;
    }
    if (!this.transport.allowed()) {
      this.revoke();
      return;
    }
    const clip = this.transport.createClip();
    this.clip = clip;
    this.key = stableKeyOf(song);
    this.alarm = this.timer.after(8000, () => this.fail(id));
    try {
      await clip.prepare(song, () => this.play(id, clip), () => this.fail(id), () => this.end(id), () => {
        if (AnnualSoundtrackCore.active === this && (this.clip === clip || this.retiring === clip)) {
          AnnualSoundtrackCore.interrupt();
        }
      });
    } catch (_) {
      this.fail(id);
    }
  }

  private async play(id: number, clip: AnnualClip): Promise<void> {
    if (id !== this.generation) {
      return;
    }
    if (!this.transport.allowed()) {
      this.revoke();
      return;
    }
    // Only a prepared, seeked, silent clip may request a pause. Switching
    // chapters during that pause shares its confirmation, never issues two.
    if (this.borrowed === null && this.transport.playing()) {
      this.borrowed = this.transport.selection();
      this.pendingPause = this.transport.pause().catch(() => false);
    }
    const paused = await this.pendingPause;
    if (id !== this.generation) {
      return;
    }
    if (!paused || !this.safeToPlay()) {
      this.failedAll(this.cancel(false));
      return;
    }
    try {
      await clip.play();
      if (id !== this.generation) {
        return;
      }
      this.audible = true;
      this.clearAlarm();
      this.alarm = this.timer.after(ANNUAL_CLIP_MS, () => this.end(id));
      this.changed('playing');
    } catch (_) {
      this.fail(id);
    }
  }

  private safeToPlay(): boolean {
    return this.transport.allowed() && this.transport.quiet() &&
      (this.borrowed === null || this.borrowed === this.transport.selection());
  }

  private async giveBack(id: number): Promise<void> {
    await this.drained;
    const paused = await this.pendingPause;
    if (id !== this.generation || this.revoked) {
      return;
    }
    const resume = paused && this.borrowed !== null && this.safeToPlay();
    this.borrowed = null;
    this.pendingPause = Promise.resolve(true);
    if (resume) {
      await this.transport.resume();
    }
  }

  private fail(id: number): void {
    if (id !== this.generation) {
      return;
    }
    const next = this.fallback;
    const retry = this.cancel(false);
    if (next !== null) {
      this.start(retry, next);
    } else {
      this.failedAll(retry);
    }
  }

  private async failedAll(id: number): Promise<void> {
    await this.giveBack(id);
    if (id === this.generation) {
      this.changed('silent');
    }
  }

  private end(id: number): void {
    if (id === this.generation) {
      this.cancel(true);
      this.changed('ended');
    }
  }
}
