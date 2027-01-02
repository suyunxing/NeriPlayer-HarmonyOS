// SPDX-License-Identifier: GPL-3.0

import { Logger } from '../../app/Logger';
import { SystemTickScheduler, TickScheduler } from '../SleepTimer';
import { CastEvents, CastItem, CastPort, CastState } from './CastTypes';

export interface CastLease {
  uri: string;
  fd: number;
  length: number;
  close(): void;
}

export interface CastTrack {
  selection: number;
  title: string;
  artist: string;
  album: string;
  duration: number;
  position: number;
  lyric: string;
  open: (progress: (percent: number) => void, protocols: number) => Promise<CastLease>;
}

export interface CastHost {
  valid: (selection: number) => boolean;
  cancelSource: () => void;
  stopRoute: () => Promise<void>;
  phase: (name: string, device: string, progress: number) => void;
  capabilities: (seek: boolean, speed: boolean) => void;
  playback: (playing: boolean) => void;
  progress: (ms: number, duration: number, speed: number, listened: number, confirmed: boolean) => void;
  skip: (delta: number) => void;
  end: () => void;
  local: (position: number, resume: boolean, unexpected: boolean) => void;
  problem: (kind: string) => void;
}

// A detached controller owns its descriptor until release, even if a new
// connection is already preparing another file.
class Connection {
  port: CastPort;
  tail: Promise<void> = Promise.resolve();
  lease: CastLease | null = null;
  item: CastItem | null = null;
  prepared: boolean = false;
  started: boolean = false;
  confirmed: boolean = false;
  seek: boolean = false;
  speed: boolean = false;
  playingSeq: number = 0;
  positionSeq: number = 0;
  durationSeq: number = 0;
  speedSeq: number = 0;

  constructor(port: CastPort) {
    this.port = port;
  }

  closeItem(): void {
    this.lease?.close();
    this.lease = null;
    this.item = null;
  }

  async release(): Promise<void> {
    try {
      await this.port.release();
    } catch (_) {
      // A disconnect can invalidate the system handle before release.
    } finally {
      this.closeItem();
    }
  }
}

export class CastPlaybackCoordinator {
  private host: CastHost;
  private link: Connection | null = null;
  private device: string = '';
  private generation: number = 0;
  private selection: number = -1;
  private wanted: boolean = false;
  private playing: boolean = false;
  private pending: string = '';
  private closing: boolean = false;
  private awaitingOutput: boolean = false;
  private broken: boolean = false;
  private disposed: boolean = false;
  private returnWaiters: Array<(ok: boolean) => void> = [];
  private position: number = 0;
  private duration: number = 0;
  private rate: number = 1;
  private anchor: number = 0;
  private projectedBase: number = 0;
  private lastSample: number = 0;
  private readonly nowMs: () => number;
  private readonly scheduler: TickScheduler;
  private accounted: number = 0;
  private tick: number = -1;
  private watchdog: number = -1;
  private seekVersion: number = 0;
  private stopRequested: boolean = false;
  private seekTarget: number = -1;
  private seekTimer: number = -1;
  private reports: number = 0;
  private silence: Promise<void> = Promise.resolve();
  private releasing: Promise<void> = Promise.resolve();
  private stopTimer: number = -1;

  constructor(host: CastHost, nowMs: () => number = () => Date.now(),
    scheduler: TickScheduler = new SystemTickScheduler()) {
    this.host = host;
    this.nowMs = nowMs;
    this.scheduler = scheduler;
  }

  active(): boolean {
    return this.link !== null || this.awaitingOutput || this.closing || this.broken;
  }

  matches(id: string): boolean {
    return !this.closing && !this.broken && this.link?.prepared === true && this.link?.item?.id === id && this.host.valid(this.selection);
  }

  canSelect(): boolean {
    return this.link !== null && !this.closing && !this.broken && !this.disposed;
  }

  private live(c: Connection, generation: number): boolean {
    return c === this.link && generation === this.generation && this.canSelect() && this.host.valid(this.selection);
  }

  attach(device: string, port: CastPort, silence: Promise<void>): boolean {
    if (this.disposed || this.closing) {
      void port.release().catch(() => {});
      return false;
    }
    this.invalidate();
    const old = this.link;
    if (old !== null) {
      void old.release();
    }
    this.device = device;
    this.awaitingOutput = false;
    this.broken = false;
    this.silence = silence;
    const c = new Connection(port);
    this.link = c;
    this.host.capabilities(false, false);
    const events: CastEvents = {
      state: (value: CastState): void => { void this.report(c, value); },
      item: (id: string): void => {
        if (this.live(c, this.generation) && c.prepared && id === c.item?.id) {
          void this.query(c, this.generation);
        }
      },
      commands: (seek: boolean, speed: boolean): void => {
        if (this.link !== c || this.disposed) {
          return;
        }
        c.seek = seek;
        c.speed = speed;
        this.host.capabilities(seek, speed);
      },
      seekDone: (ms: number): void => {
        if (this.seekTarget >= 0 && Math.abs(ms - this.seekTarget) <= 1500) {
          void this.report(c, { position: ms });
        }
      },
      next: (delta: number): void => {
        if (this.live(c, this.generation) && c.prepared) {
          this.host.skip(delta);
        }
      },
      ended: (): void => { void this.finish(c); },
      error: (): void => {
        if (this.link === c && !this.closing && !this.broken) {
          this.fail();
        }
      }
    };
    try {
      port.listen(events);
    } catch (_) {
      this.fail();
      return false;
    }
    return true;
  }

  private invalidate(): void {
    this.generation++;
    this.host.cancelSource();
    this.playing = false;
    this.pending = '';
    this.clearSeek();
    this.scheduler.cancel(this.tick);
    clearTimeout(this.stopTimer);
    clearTimeout(this.watchdog);
    this.tick = -1;
    this.watchdog = -1;
  }

  private enqueue(c: Connection, gen: number, run: () => Promise<void>): Promise<void> {
    c.tail = c.tail.then(async (): Promise<void> => {
      if (this.live(c, gen)) {
        await run();
      }
    }).catch(() => {
      if (this.live(c, gen)) {
        this.fail();
      }
    });
    return c.tail;
  }

  async select(track: CastTrack, wanted: boolean): Promise<void> {
    const c = this.link;
    if (c === null || !this.canSelect()) {
      return;
    }
    this.invalidate();
    const gen = this.generation;
    this.selection = track.selection;
    this.duration = track.duration;
    this.position = track.position;
    this.projectedBase = this.position;
    this.rate = 1;
    this.wanted = wanted;
    c.prepared = false;
    c.started = false;
    c.confirmed = false;
    this.host.phase('preparing', this.device, -1);
    this.arm(c, gen, 150000);
    await this.enqueue(c, gen, async (): Promise<void> => {
      await this.silence;
      if (this.live(c, gen) && c.item !== null) {
        await c.port.command('stop');
        if (this.link === c) {
          c.closeItem();
        }
      }
    });
    if (!this.live(c, gen)) {
      return;
    }
    let lease: CastLease;
    try {
      lease = await track.open((percent: number): void => {
        if (this.live(c, gen)) {
          this.host.phase('preparing', this.device, percent);
        }
      }, c.port.supportedProtocols ?? 0);
    } catch (_) {
      if (this.live(c, gen)) {
        this.fail('source');
      }
      return;
    }
    if (!this.live(c, gen)) {
      lease.close();
      return;
    }
    const item: CastItem = {
      id: `np-cast-${gen}`, title: track.title, artist: track.artist, album: track.album,
      duration: track.duration, position: track.position, lyric: track.lyric,
      uri: lease.uri, fd: lease.fd, length: lease.length
    };
    c.item = item;
    c.lease = lease;
    this.arm(c, gen, 20000);
    await this.enqueue(c, gen, async (): Promise<void> => {
      await c.port.prepare(item);
      if (!this.live(c, gen)) {
        return;
      }
      c.prepared = true;
      if (this.wanted) {
        await this.drive(c, gen);
      } else {
        clearTimeout(this.watchdog);
        this.host.phase('remote', this.device, -1);
        this.host.playback(false);
      }
    });
  }

  private async drive(c: Connection, gen: number): Promise<void> {
    const item = c.item;
    if (!c.prepared || item === null) {
      return;
    }
    const intent = this.wanted ? 'play' : 'pause';
    if (this.pending === intent || (this.pending === '' && this.wanted === this.playing)) {
      return;
    }
    this.pending = intent;
    this.arm(c, gen, 10000);
    if (!c.started && this.wanted) {
      c.started = true;
      await c.port.start(item);
    } else {
      await c.port.command(intent);
    }
    if (this.live(c, gen) && this.pending === intent) {
      void this.query(c, gen);
    }
  }

  setPlaying(wanted: boolean): Promise<void> {
    this.wanted = wanted && !this.broken;
    const c = this.link;
    const gen = this.generation;
    if (!c || !c.prepared || !this.live(c, gen)) {
      return Promise.resolve();
    }
    return this.enqueue(c, gen, (): Promise<void> => this.drive(c, gen));
  }

  private arm(c: Connection, gen: number, delay: number): void {
    clearTimeout(this.watchdog);
    this.watchdog = setTimeout((): void => {
      if (!this.live(c, gen)) {
        return;
      }
      this.watchdog = setTimeout((): void => {
        if (this.live(c, gen)) {
          Logger.warn(`Cast timeout prepared=${c.prepared} started=${c.started} pending=${this.pending}`);
          this.fail();
        }
      }, 2500);
      void this.query(c, gen);
    }, delay);
  }

  private async query(c: Connection, gen: number): Promise<void> {
    const seq = ++this.reports;
    try {
      const state = await c.port.state();
      if (this.live(c, gen)) {
        await this.report(c, state, seq);
      }
    } catch (_) {
      // An event may still arrive before the command's deadline.
    }
  }

  private async report(c: Connection, value: CastState, seq: number = ++this.reports): Promise<void> {
    const gen = this.generation;
    if (!this.live(c, gen) || !c.prepared || !c.started) {
      return;
    }
    // Some controllers return an empty state before their first actual report.
    // A missing position must not roll the UI back to the prepared offset.
    if (value.playing === undefined && value.position === undefined &&
      value.duration === undefined && value.speed === undefined) {
      return;
    }
    try {
      const id = await c.port.currentId();
      if (!this.live(c, gen) || id !== c.item?.id) {
        return;
      }
    } catch (_) {
      return;
    }
    // ID lookups can finish out of order. A position-only report cannot supersede
    // the only PLAY acknowledgement, but a newer PAUSE must still win.
    const playing = seq > c.playingSeq ? value.playing : undefined;
    const ms = seq > c.positionSeq ? value.position : undefined;
    const speed = seq > c.speedSeq ? value.speed : undefined;
    const duration = seq > c.durationSeq ? value.duration : undefined;
    if (playing === undefined && ms === undefined && speed === undefined && duration === undefined) {
      return;
    }
    const now = this.nowMs();
    const credit = this.credit(now);
    if (duration !== undefined && duration > 0 && Number.isFinite(duration)) {
      c.durationSeq = seq;
      this.duration = duration;
    }
    const accepted = ms !== undefined && ms >= 0 && Number.isFinite(ms) &&
      (this.seekTarget < 0 || Math.abs(ms - this.seekTarget) <= 1500);
    if (accepted && ms !== undefined) {
      c.positionSeq = seq;
      this.position = this.clamp(ms);
      this.rebase(now);
      if (this.seekTarget >= 0) {
        this.clearSeek();
      }
    }
    // Only a position sample can update the resume point. Integrate the old
    // slope before changing it, without extending the five-second horizon.
    if (!accepted && this.playing && this.seekTarget < 0 && (speed !== undefined || playing === false)) {
      this.projectedBase = this.projected(now);
      this.anchor = now;
    }
    if (speed !== undefined && speed > 0 && Number.isFinite(speed)) {
      c.speedSeq = seq;
      this.rate = speed;
    }
    if (playing !== undefined && (this.pending === '' ||
      (playing === this.wanted && playing === (this.pending === 'play')))) {
      c.playingSeq = seq;
      const change = playing !== this.playing || this.pending !== '';
      this.pending = '';
      clearTimeout(this.watchdog);
      this.playing = playing;
      this.wanted = playing;
      if (playing) {
        c.confirmed = true;
      }
      if (change) {
        this.anchor = now;
        this.scheduler.cancel(this.tick);
        if (playing) {
          this.lastSample = now;
          this.tick = this.scheduler.schedule((): void => this.interpolate(c, gen), 500);
        }
        this.host.phase('remote', this.device, -1);
        this.host.playback(playing);
      }
    }
    if (accepted || speed !== undefined || duration !== undefined || credit > 0) {
      this.host.progress(accepted ? this.position : this.projected(now), this.duration, this.rate, credit, accepted);
    }
  }

  private credit(now: number): number {
    const elapsed = this.playing && this.seekTarget < 0 ? Math.max(0, Math.min(now - this.accounted, 1500)) : 0;
    this.accounted = now;
    return elapsed;
  }

  private clamp(ms: number): number {
    return Math.round(this.duration > 0 ? Math.min(ms, this.duration) : ms);
  }

  private rebase(now: number): void {
    this.projectedBase = this.position;
    this.anchor = now;
    this.lastSample = now;
  }

  private projected(now: number): number {
    const elapsed = this.playing ? Math.max(0, Math.min(now, this.lastSample + 5000) - this.anchor) : 0;
    return this.clamp(this.projectedBase + elapsed * this.rate);
  }

  private interpolate(c: Connection, gen: number): void {
    if (!this.live(c, gen) || !this.playing || this.seekTarget >= 0) {
      return;
    }
    const now = this.nowMs();
    const elapsed = Math.max(0, now - this.lastSample);
    if (elapsed > 5000) {
      if (elapsed % 5000 < 500) {
        void this.query(c, gen);
      }
      return;
    }
    this.host.progress(this.projected(now), this.duration, this.rate, this.credit(now), false);
  }

  private clearSeek(): void {
    clearTimeout(this.seekTimer);
    this.seekTarget = -1;
    this.seekVersion++;
  }

  seek(ms: number): Promise<void> {
    const c = this.link;
    const gen = this.generation;
    if (!c || !c.seek || !c.prepared || !this.live(c, gen) || !Number.isFinite(ms)) {
      this.host.problem('seek');
      return Promise.resolve();
    }
    this.clearSeek();
    const version = this.seekVersion;
    const target = this.clamp(Math.max(0, ms));
    if (!c.started && c.item !== null) {
      c.item.position = target;
      this.position = target;
      this.rebase(this.nowMs());
      this.host.progress(target, this.duration, this.rate, 0, true);
      return Promise.resolve();
    }
    this.seekTarget = target;
    this.seekTimer = setTimeout((): void => {
      if (this.live(c, gen) && this.seekVersion === version) {
        this.clearSeek();
        this.rebase(this.nowMs());
        this.host.progress(this.position, this.duration, this.rate, 0, true);
        void this.query(c, gen);
      }
    }, 3000);
    return this.enqueue(c, gen, async (): Promise<void> => {
      if (this.seekVersion !== version) {
        return;
      }
      try {
        await c.port.command('seek', target);
        if (this.live(c, gen) && version === this.seekVersion) {
          void this.query(c, gen);
        }
      } catch (_) {
        if (this.live(c, gen) && version === this.seekVersion) {
          this.clearSeek();
          this.host.problem('seek');
          void this.query(c, gen);
        }
      }
    });
  }

  speed(rate: number): void {
    const c = this.link;
    const gen = this.generation;
    if (!c || !c.speed || !c.prepared || !this.live(c, gen)) {
      this.host.problem('speed');
      return;
    }
    void this.enqueue(c, gen, async (): Promise<void> => {
      try {
        await c.port.command('setSpeed', rate);
        if (this.live(c, gen)) {
          void this.query(c, gen);
        }
      } catch (_) {
        if (this.live(c, gen)) {
          this.host.problem('speed');
        }
      }
    });
  }

  private async finish(c: Connection): Promise<void> {
    const gen = this.generation;
    const seek = this.seekVersion;
    if (!this.live(c, gen) || !c.confirmed || this.seekTarget >= 0) {
      return;
    }
    try {
      const id = await c.port.currentId();
      if (!this.live(c, gen) || seek !== this.seekVersion || !c.confirmed || id !== c.item?.id) {
        return;
      }
      // Reject a late, untagged EOS if the new item is still playing far from its end.
      if (this.duration > 0 && this.position + 3000 < this.duration) {
        const state = await c.port.state();
        if (!this.live(c, gen) || seek !== this.seekVersion || !c.confirmed || (state.playing === true &&
          (state.position ?? this.position) + 3000 < this.duration)) {
          return;
        }
      }
    } catch (_) {
      return;
    }
    c.confirmed = false;
    c.prepared = false;
    this.invalidate();
    this.host.end();
  }

  fail(kind: string = 'device'): void {
    if (this.disposed || this.closing) {
      return;
    }
    this.broken = true;
    this.host.problem(kind);
    void this.leave(false);
  }

  leave(resume: boolean): Promise<boolean> {
    if (!this.active()) {
      return Promise.resolve(true);
    }
    if (!resume) {
      this.wanted = false;
    }
    const result = new Promise<boolean>((resolve) => { this.returnWaiters.push(resolve); });
    if (this.closing) {
      return result;
    }
    this.closing = true;
    this.stopRequested = false;
    this.invalidate();
    const gen = this.generation;
    const c = this.link;
    if (!this.disposed) {
      this.host.phase('returning', this.device, -1);
    }
    this.watchdog = setTimeout((): void => this.stopFailed(gen), 10000);
    const request = (): void => {
      if (this.generation === gen && this.closing && !this.stopRequested) {
        this.stopRequested = true;
        this.host.stopRoute().catch(() => this.stopFailed(gen));
      }
    };
    // A hung start must not block a session-level disconnect indefinitely.
    this.stopTimer = setTimeout(request, 2000);
    const drain = async (): Promise<void> => {
      if (c !== null) {
        await c.tail;
        if (this.generation === gen && c === this.link && c.item !== null) {
          await c.port.command('stop').catch(() => {});
        }
      }
      if (gen === this.generation) {
        clearTimeout(this.stopTimer);
        request();
      }
    };
    void drain();
    return result;
  }

  private stopFailed(gen: number): void {
    if (gen !== this.generation || !this.closing) {
      return;
    }
    clearTimeout(this.watchdog);
    this.closing = false;
    this.wanted = false;
    this.broken = true;
    if (!this.disposed) {
      this.host.phase('failed', this.device, -1);
      this.host.playback(false);
      this.host.problem('device');
    }
    this.settle(false);
  }

  private settle(ok: boolean): void {
    const pending = this.returnWaiters.splice(0);
    pending.forEach((resolve: (ok: boolean) => void) => resolve(ok));
  }

  // The system has already selected another remote output. Releasing the
  // obsolete port is not confirmation that audio is back on this phone.
  retire(): void {
    const c = this.link;
    if (c === null) {
      return;
    }
    this.link = null;
    this.awaitingOutput = true;
    if (!this.closing) {
      this.invalidate();
    }
    this.releasing = c.release();
  }

  disconnected(): void {
    if (!this.active()) {
      return;
    }
    const c = this.link;
    const unexpected = !this.closing && !this.broken;
    const resume = this.closing && this.stopRequested && this.wanted && !this.broken && this.host.valid(this.selection);
    this.invalidate();
    this.link = null;
    this.awaitingOutput = false;
    this.closing = false;
    this.broken = false;
    if (c !== null) {
      this.releasing = c.release();
    }
    if (!this.disposed) {
      this.host.capabilities(false, false);
      this.host.phase('local', '', -1);
      this.host.local(this.position, resume, unexpected);
    }
    this.settle(true);
  }

  async dispose(): Promise<void> {
    if (this.disposed) {
      return;
    }
    this.disposed = true;
    await this.leave(false);
    await this.releasing;
    this.awaitingOutput = false;
    const c = this.link;
    this.link = null;
    this.invalidate();
    if (c !== null) {
      await c.release();
    }
  }
}
