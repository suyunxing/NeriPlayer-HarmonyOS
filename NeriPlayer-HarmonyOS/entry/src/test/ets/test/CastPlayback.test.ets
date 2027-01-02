// SPDX-License-Identifier: GPL-3.0

import { describe, it, expect } from '@ohos/hypium';
import { CastHost, CastLease, CastPlaybackCoordinator, CastTrack } from '../../../main/ets/player/cast/CastPlaybackCoordinator';
import { CastEvents, CastItem, CastPort, CastState } from '../../../main/ets/player/cast/CastTypes';
import { QueueEngine } from '../../../main/ets/player/queue/QueueEngine';
import { RepeatMode } from '../../../main/ets/player/PlaybackConstants';
import { SleepTimer, TickScheduler } from '../../../main/ets/player/SleepTimer';

class ManualClock implements TickScheduler {
  now: number = 0;
  tick: () => void = (): void => {};

  schedule(callback: () => void, intervalMs: number): number {
    this.tick = callback;
    return 1;
  }

  cancel(id: number): void {
    this.tick = (): void => {};
  }
}

class Gate {
  open: () => void = (): void => {};
  wait: Promise<void> = new Promise<void>((done) => { this.open = done; });
}

class Lease implements CastLease {
  uri: string = '';
  fd: number = 5;
  length: number = 100;
  closes: number = 0;
  close(): void { this.closes++; }
}

class Port implements CastPort {
  supportedProtocols: number = 0;
  snapshot: CastState = {};
  events: CastEvents | null = null;
  item: CastItem | null = null;
  ready: Gate | null = null;
  starting: Gate | null = null;
  calls: string[] = [];
  starts: number = 0;
  releases: number = 0;
  stale: boolean = false;
  idGate: Gate | null = null;
  stateGate: Gate | null = null;
  listen(events: CastEvents): void { this.events = events; }
  async prepare(item: CastItem): Promise<void> {
    this.item = item;
    this.calls.push('prepare');
    if (this.ready !== null) {
      await this.ready.wait;
    }
  }
  async start(item: CastItem): Promise<void> {
    this.starts++;
    this.calls.push('start');
    if (this.starting !== null) {
      await this.starting.wait;
    }
  }
  async state(): Promise<CastState> {
    const gate = this.stateGate;
    if (gate !== null) {
      this.stateGate = null;
      await gate.wait;
    }
    return this.snapshot;
  }
  async currentId(): Promise<string> {
    const gate = this.idGate;
    if (gate !== null) {
      this.idGate = null;
      await gate.wait;
    }
    return this.stale ? 'old' : (this.item?.id ?? '');
  }
  async command(name: string, value?: number): Promise<void> {
    this.calls.push(value === undefined ? name : `${name}:${value}`);
  }
  async release(): Promise<void> { this.releases++; }
}

async function drain(): Promise<void> {
  for (let i = 0; i < 16; i++) {
    await Promise.resolve();
  }
}

class Rig {
  port: Port = new Port();
  lease: Lease = new Lease();
  cast: CastPlaybackCoordinator;
  playing: boolean = false;
  phase: string = '';
  progress: number = -1;
  confirmed: number = -1;
  rejectStop: boolean = false;
  listened: number = 0;
  localStarts: number = 0;
  drops: number = 0;
  stops: number = 0;
  ends: number = 0;
  blocked: boolean = false;
  error: string = '';
  queue: QueueEngine = new QueueEngine(41);
  sleep: SleepTimer = new SleepTimer(() => 0, undefined, () => {});

  constructor(silence: Promise<void> = Promise.resolve(), clock?: ManualClock) {
    this.queue.setQueueSize(4);
    this.queue.start(0, true, RepeatMode.ALL);
    const host: CastHost = {
      valid: (selection: number): boolean => !this.blocked,
      cancelSource: (): void => {},
      stopRoute: async (): Promise<void> => {
        this.stops++;
        if (this.rejectStop) {
          throw new Error('stop failed');
        }
      },
      phase: (name: string): void => { this.phase = name; },
      capabilities: (): void => {},
      playback: (value: boolean): void => { this.playing = value; },
      progress: (ms: number, duration: number, rate: number, credit: number, confirmed: boolean): void => {
        this.progress = ms;
        if (confirmed) {
          this.confirmed = ms;
        }
        this.listened += credit;
      },
      skip: (delta: number): void => { this.queue.next(false); },
      end: (): void => {
        this.ends++;
        if (!this.sleep.shouldStopOnTrackEnd(false)) {
          this.queue.next(true);
        }
      },
      local: (ms: number, resume: boolean, unexpected: boolean): void => {
        this.progress = ms;
        this.localStarts += resume ? 1 : 0;
        this.drops += unexpected ? 1 : 0;
      },
      problem: (kind: string): void => { this.error = kind; }
    };
    this.cast = clock === undefined ? new CastPlaybackCoordinator(host) :
      new CastPlaybackCoordinator(host, (): number => clock.now, clock);
    this.cast.attach('test', this.port, silence);
  }

  track(index: number = 1, gate: Gate | null = null): CastTrack {
    const lease = this.lease;
    return {
      selection: index, title: `track${index}`, artist: '', album: '', lyric: '', position: 8300, duration: 90000,
      open: async (): Promise<CastLease> => {
        if (gate !== null) {
          await gate.wait;
        }
        return lease;
      }
    };
  }

  async start(): Promise<void> {
    await this.cast.select(this.track(), true);
    this.port.events?.state({ playing: true, position: 8800 });
    await drain();
  }
}

export default function castPlaybackTest(): void {
  describe('CastPlayback', () => {
    it('delayedStartQueryKeepsOnlyFieldsNotSupersededByEvents', 0, async () => {
      const r = new Rig();
      const gate = new Gate();
      r.port.stateGate = gate;
      r.port.snapshot = { playing: true, position: 8300 };
      await r.cast.select(r.track(), true);
      r.port.events?.state({ position: 9900 });
      await drain();
      gate.open();
      await drain();
      expect(r.confirmed).assertEqual(9900);
      expect(r.playing).assertTrue();
      r.cast.disconnected();
    });
    it('sourceReceivesOnlyTheActivePortProtocols', 0, async () => {
      const r = new Rig();
      const seen: number[] = [];
      const track = r.track();
      track.open = async (_progress: (percent: number) => void, protocols: number): Promise<CastLease> => {
        seen.push(protocols);
        return new Lease();
      };
      r.port.supportedProtocols = 4;
      await r.cast.select(track, false);
      const replacement = new Port();
      replacement.supportedProtocols = 2;
      r.cast.attach('second', replacement, Promise.resolve());
      await r.cast.select(track, false);
      expect(seen.join(',')).assertEqual('4,2');
      r.cast.disconnected();
    });
    it('positionBurstDoesNotLoseRemoteStartConfirmation', 0, async () => {
      const r = new Rig();
      await r.cast.select(r.track(), true);
      const gate = new Gate();
      r.port.idGate = gate;
      r.port.events?.state({ playing: true, position: 8300 });
      r.port.events?.state({ position: 9100 });
      await drain();
      gate.open();
      await drain();
      expect(r.confirmed).assertEqual(9100);
      expect(r.playing).assertTrue();
      expect(r.phase).assertEqual('remote');
      r.cast.disconnected();
    });
    it('lateStartCannotOverrideNewerPauseOrProgress', 0, async () => {
      const r = new Rig();
      await r.start();
      const gate = new Gate();
      r.port.idGate = gate;
      r.port.events?.state({ playing: true, position: 9200 });
      r.port.events?.state({ playing: false, position: 9600 });
      await drain();
      gate.open();
      await drain();
      expect(r.playing).assertFalse();
      expect(r.confirmed).assertEqual(9600);
      r.cast.disconnected();
    });
    it('speedOnlyReportRebasesWithoutChangingConfirmedPosition', 0, async () => {
      const clock = new ManualClock();
      const r = new Rig(Promise.resolve(), clock);
      await r.cast.select(r.track(), true);
      r.port.events?.state({ playing: true, position: 0 });
      await drain();
      clock.now = 1000;
      r.port.events?.state({ speed: 2 });
      await drain();
      expect(r.progress).assertEqual(1000);
      clock.now = 1500;
      clock.tick();
      expect(r.progress).assertEqual(2000);
      expect(r.confirmed).assertEqual(0);
      r.cast.disconnected();
      expect(r.progress).assertEqual(0);
    });
    it('speedChangesStayBoundedAndNewPositionWins', 0, async () => {
      const clock = new ManualClock();
      const r = new Rig(Promise.resolve(), clock);
      await r.start();
      clock.now = 4000;
      r.port.events?.state({ speed: 2 });
      await drain();
      clock.now = 5500;
      r.port.events?.state({ speed: 0.5 });
      await drain();
      expect(r.progress).assertEqual(14800);
      expect(r.confirmed).assertEqual(8800);
      clock.now = 6000;
      r.port.events?.state({ speed: 1.5, position: 30000 });
      await drain();
      clock.now = 6500;
      clock.tick();
      expect(r.progress).assertEqual(30750);
      expect(r.confirmed).assertEqual(30000);
      r.cast.disconnected();
    });
    it('retiredControllerStopFailureDoesNotPublishToReplacement', 0, async () => {
      const r = new Rig();
      await r.start();
      r.rejectStop = true;
      const closing = r.cast.dispose();
      r.phase = 'replacement';
      r.playing = true;
      await closing;
      expect(r.stops).assertEqual(1);
      expect(r.port.releases).assertEqual(1);
      expect(r.lease.closes).assertEqual(1);
      expect(r.phase).assertEqual('replacement');
      expect(r.playing).assertTrue();
      expect(r.error).assertEqual('');
    });
    it('liveControllerStillReportsUnconfirmedStopOnce', 0, async () => {
      const r = new Rig();
      await r.start();
      r.rejectStop = true;
      expect(await r.cast.leave(true)).assertFalse();
      expect(r.phase).assertEqual('failed');
      expect(r.error).assertEqual('device');
      expect(r.localStarts).assertEqual(0);
      r.cast.disconnected();
    });
    it('waitsForLocalSilenceAndActualRemotePlay', 0, async () => {
      const gate = new Gate();
      const r = new Rig(gate.wait);
      const job = r.cast.select(r.track(), true);
      await drain();
      expect(r.port.calls.length).assertEqual(0);
      gate.open();
      await job;
      expect(r.port.calls.join(',')).assertEqual('prepare,start');
      expect(r.port.item?.position).assertEqual(8300);
      expect(r.playing).assertFalse();
      r.port.events?.state({ playing: true, position: 0 });
      await drain();
      expect(r.playing).assertTrue();
      expect(r.progress).assertEqual(0);
      r.cast.disconnected();
      expect(r.localStarts).assertEqual(0);
    });
    it('pausedHandoverAndSeekDoNotStartUntilPlay', 0, async () => {
      const r = new Rig();
      await r.cast.select(r.track(), false);
      r.port.events?.commands(true, false);
      await r.cast.seek(28000);
      expect(r.port.starts).assertEqual(0);
      await r.cast.setPlaying(true);
      expect(r.port.item?.position).assertEqual(28000);
      expect(r.port.starts).assertEqual(1);
      r.cast.disconnected();
    });
    it('pauseDuringPrepareSuppressesStart', 0, async () => {
      const r = new Rig();
      const gate = new Gate();
      r.port.ready = gate;
      const job = r.cast.select(r.track(), true);
      await drain();
      expect(r.port.calls.join(',')).assertEqual('prepare');
      await r.cast.setPlaying(false);
      gate.open();
      await job;
      expect(r.port.starts).assertEqual(0);
      r.cast.disconnected();
    });
    it('lateResourceOnlyClosesItsOwnLease', 0, async () => {
      const r = new Rig();
      const old = r.lease;
      const gate = new Gate();
      const job = r.cast.select(r.track(1, gate), true);
      await drain();
      r.lease = new Lease();
      await r.cast.select(r.track(2), true);
      gate.open();
      await job;
      expect(old.closes).assertEqual(1);
      expect(r.lease.closes).assertEqual(0);
      expect(r.port.item?.title).assertEqual('track2');
      expect(r.port.starts).assertEqual(1);
      r.cast.disconnected();
    });
    it('serializesStartStopAndLastSelection', 0, async () => {
      const r = new Rig();
      const gate = new Gate();
      r.port.starting = gate;
      const first = r.cast.select(r.track(), true);
      await drain();
      const old = r.lease;
      r.lease = new Lease();
      const second = r.cast.select(r.track(2), true);
      const third = r.cast.select(r.track(3), true);
      expect(old.closes).assertEqual(0);
      gate.open();
      await Promise.all([first, second, third]);
      expect(r.port.calls.join(',')).assertEqual('prepare,start,stop,prepare,start');
      expect(r.port.item?.title).assertEqual('track3');
      expect(old.closes).assertEqual(1);
      r.cast.disconnected();
    });
    it('ignoresStaleDeviceAndItemAndMapsOnlyCurrentFavorite', 0, async () => {
      const r = new Rig();
      await r.start();
      const first = r.port;
      const id = first.item?.id ?? '';
      expect(r.cast.matches(id)).assertTrue();
      r.port = new Port();
      r.lease = new Lease();
      r.cast.attach('second', r.port, Promise.resolve());
      await r.cast.select(r.track(2), true);
      first.events?.error();
      first.events?.ended();
      r.port.stale = true;
      r.port.events?.state({ position: 66000, playing: true });
      await drain();
      expect(r.cast.matches(id)).assertFalse();
      expect(r.progress).assertEqual(8800);
      expect(r.ends).assertEqual(0);
      expect(r.error).assertEqual('');
      r.cast.disconnected();
    });
    it('coalescesSeeksWithoutBookingSkippedAudio', 0, async () => {
      const r = new Rig();
      await r.start();
      r.port.events?.commands(true, false);
      await Promise.all([r.cast.seek(10000), r.cast.seek(20000), r.cast.seek(75000)]);
      expect(r.port.calls.join(',')).assertEqual('prepare,start,seek:75000');
      r.port.events?.seekDone(10000);
      await drain();
      expect(r.progress).assertEqual(8800);
      r.port.events?.seekDone(75000);
      await drain();
      expect(r.progress).assertEqual(75000);
      expect(r.listened < 1500).assertTrue();
      r.cast.disconnected();
    });
    it('unsupportedControlsNeverRouteToLocalPlayer', 0, async () => {
      const r = new Rig();
      await r.start();
      await r.cast.seek(1);
      expect(r.error).assertEqual('seek');
      r.cast.speed(2);
      expect(r.error).assertEqual('speed');
      expect(r.port.calls.length).assertEqual(2);
      expect(r.localStarts).assertEqual(0);
      r.cast.disconnected();
    });
    it('seekWhileCheckingEndIdPreservesNewSeek', 0, async () => {
      const r = new Rig();
      await r.start();
      r.port.events?.commands(true, false);
      r.port.events?.state({ position: 89000 });
      await drain();
      const gate = new Gate();
      r.port.idGate = gate;
      r.port.events?.ended();
      await drain();
      expect(r.port.idGate === null).assertTrue();
      await r.cast.seek(1000);
      gate.open();
      await drain();
      expect(r.ends).assertEqual(0);
      r.port.events?.seekDone(1000);
      await drain();
      expect(r.confirmed).assertEqual(1000);
      r.cast.disconnected();
    });
    it('acknowledgedSeekInvalidatesOldEndStateQuery', 0, async () => {
      const r = new Rig();
      await r.start();
      r.port.events?.commands(true, false);
      const gate = new Gate();
      r.port.stateGate = gate;
      r.port.events?.ended();
      await drain();
      expect(r.port.stateGate === null).assertTrue();
      await r.cast.seek(1500);
      r.port.events?.seekDone(1500);
      await drain();
      expect(r.confirmed).assertEqual(1500);
      gate.open();
      await drain();
      expect(r.ends).assertEqual(0);
      r.cast.disconnected();
    });
    it('ordinaryPositionReportDoesNotCancelRealEnd', 0, async () => {
      const r = new Rig();
      await r.start();
      const gate = new Gate();
      r.port.idGate = gate;
      r.port.events?.ended();
      r.port.events?.state({ position: 90000 });
      await drain();
      gate.open();
      await drain();
      expect(r.ends).assertEqual(1);
      r.cast.disconnected();
    });
    it('oldPortRetirementIsNotConfirmationOfReturn', 0, async () => {
      const r = new Rig();
      await r.start();
      let settled = false;
      const done = r.cast.leave(true).then((ok: boolean): boolean => {
        settled = true;
        return ok;
      });
      await drain();
      r.cast.retire();
      r.cast.retire();
      await drain();
      expect(r.port.releases).assertEqual(1);
      expect(r.lease.closes).assertEqual(1);
      expect(r.cast.active()).assertTrue();
      expect(r.localStarts).assertEqual(0);
      expect(settled).assertFalse();
      r.cast.disconnected();
      expect(await done).assertTrue();
      expect(r.localStarts).assertEqual(1);
      expect(r.progress).assertEqual(8800);
    });
    it('endRequiresConfirmedPlayAndAdvancesShuffleOnce', 0, async () => {
      const r = new Rig();
      await r.cast.select(r.track(), true);
      r.port.events?.ended();
      expect(r.ends).assertEqual(0);
      r.port.events?.state({ playing: true, position: 90000 });
      await drain();
      r.port.events?.ended();
      r.port.events?.ended();
      await drain();
      expect(r.ends).assertEqual(1);
      expect(r.queue.getCurrentQueueIndex() !== 0).assertTrue();
      r.cast.disconnected();
    });
    it('sleepAtTrackEndDoesNotAdvanceOrOpenLocal', 0, async () => {
      const r = new Rig();
      await r.start();
      r.sleep.startFinishCurrent();
      r.port.events?.ended();
      await drain();
      expect(r.ends).assertEqual(1);
      expect(r.queue.getCurrentQueueIndex()).assertEqual(0);
      r.cast.disconnected();
      expect(r.localStarts).assertEqual(0);
    });
    it('replayGetsNewInstanceAndZeroPosition', 0, async () => {
      const r = new Rig();
      await r.start();
      const old = r.port.item?.id;
      r.port.events?.ended();
      await drain();
      const replay = r.track();
      replay.position = 0;
      await r.cast.select(replay, true);
      expect(r.port.item?.position).assertEqual(0);
      expect(r.port.item?.id !== old).assertTrue();
      expect(r.port.starts).assertEqual(2);
      r.cast.disconnected();
    });
    it('manualReturnWaitsForDisconnectAndResumesOnce', 0, async () => {
      const r = new Rig();
      await r.start();
      const done = r.cast.leave(true);
      await drain();
      expect(r.stops).assertEqual(1);
      expect(r.localStarts).assertEqual(0);
      r.cast.disconnected();
      r.cast.disconnected();
      expect(await done).assertTrue();
      expect(r.localStarts).assertEqual(1);
      expect(r.progress).assertEqual(8800);
      expect(r.lease.closes).assertEqual(1);
    });
    it('pauseDuringReturnAndUnexpectedDisconnectStaySilent', 0, async () => {
      const r = new Rig();
      await r.start();
      const done = r.cast.leave(true);
      await r.cast.setPlaying(false);
      r.cast.disconnected();
      await done;
      expect(r.localStarts).assertEqual(0);
      const other = new Rig();
      await other.start();
      other.cast.disconnected();
      expect(other.drops).assertEqual(1);
      expect(other.localStarts).assertEqual(0);
    });
    it('roomOrSelectionInvalidationCannotStartRemote', 0, async () => {
      const r = new Rig();
      const gate = new Gate();
      const job = r.cast.select(r.track(1, gate), true);
      await drain();
      r.blocked = true;
      gate.open();
      await job;
      expect(r.port.calls.length).assertEqual(0);
      expect(r.lease.closes).assertEqual(1);
      r.cast.disconnected();
    });
    it('deviceErrorCannotAutoPlayAndDisposalIsIdempotent', 0, async () => {
      const r = new Rig();
      await r.start();
      r.port.events?.error();
      await drain();
      expect(r.stops).assertEqual(1);
      r.cast.disconnected();
      await r.cast.dispose();
      await r.cast.dispose();
      expect(r.port.releases).assertEqual(1);
      expect(r.lease.closes).assertEqual(1);
      expect(r.localStarts).assertEqual(0);
    });
  });
}
