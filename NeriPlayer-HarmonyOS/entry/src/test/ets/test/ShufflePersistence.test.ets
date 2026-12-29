import { describe, it, expect, MockKit } from '@ohos/hypium';
import { AppPreferences } from '../../../main/ets/data/AppPreferences';
import { ShuffleTasteRepository } from '../../../main/ets/data/ShuffleTasteRepository';
import {
  PersistedPlaybackState,
  filterPersistedShufflePlan,
  validateShuffleFuture,
  validateShufflePlan
} from '../../../main/ets/model/PersistedPlaybackState';
import { SongItem } from '../../../main/ets/model/SongItem';
import { RepeatMode } from '../../../main/ets/player/PlaybackConstants';
import { QueueEngine } from '../../../main/ets/player/queue/QueueEngine';

function sampleSongs(): SongItem[] {
  return [
    new SongItem(1, 'A', 'ar1', 'al1', 1, 100000),
    new SongItem(2, 'B', 'ar2', 'al2', 2, 100000),
    new SongItem(3, 'C', 'ar3', 'al3', 3, 100000)
  ];
}

export default function shufflePersistenceTest(): void {
  describe('ShufflePersistence', () => {
    it('schemaVersionIsTwoAndRoundTripsPlannedBag', 0, () => {
      expect(PersistedPlaybackState.CURRENT_VERSION).assertEqual(2);
      const state = new PersistedPlaybackState(
        sampleSongs(), 0, 1200, RepeatMode.ALL, true, 1.0, [2, 1], true);
      const restored = PersistedPlaybackState.fromJson(state.toJson());
      expect(restored !== null).assertTrue();
      expect(restored!.version).assertEqual(2);
      expect(restored!.shufflePlanned).assertTrue();
      expect(restored!.shufflePlan.length).assertEqual(2);
      expect(restored!.shufflePlan[0]).assertEqual(2);
      expect(restored!.shufflePlan[1]).assertEqual(1);
      expect(restored!.songs.length).assertEqual(3);
    });

    it('legacyV1PayloadDefaultsToNoPlan', 0, () => {
      const firstJson = sampleSongs()[0].toJson();
      const legacy = '{"version":1,"songs":[' + firstJson + '],' +
        '"queueIndex":0,"positionMs":0,"repeatMode":1,"shuffle":true,"speed":1.0}';
      const restored = PersistedPlaybackState.fromJson(legacy);
      expect(restored !== null).assertTrue();
      expect(restored!.shuffle).assertTrue();
      expect(restored!.shufflePlanned).assertFalse();
      expect(restored!.shufflePlan.length).assertEqual(0);
      expect(restored!.shuffleFuture.length).assertEqual(0);
      expect(restored!.songs.length).assertEqual(1);
    });

    it('corruptedShufflePlanOnlyDropsPlanNotQueue', 0, () => {
      const notArray = '{"songs":[],"shuffle":true,"shufflePlanned":true,"shufflePlan":"bad"}';
      const r1 = PersistedPlaybackState.fromJson(notArray);
      expect(r1 !== null).assertTrue();
      expect(r1!.shufflePlanned).assertFalse();
      expect(r1!.shufflePlan.length).assertEqual(0);

      const badEntry = '{"songs":[],"shuffle":true,"shufflePlanned":true,"shufflePlan":[1,"oops",2]}';
      const r2 = PersistedPlaybackState.fromJson(badEntry);
      expect(r2 !== null).assertTrue();
      expect(r2!.shufflePlanned).assertFalse();
      expect(r2!.shufflePlan.length).assertEqual(0);

      const shuffleOff = '{"songs":[],"shuffle":false,"shufflePlanned":true,"shufflePlan":[1,2]}';
      const r3 = PersistedPlaybackState.fromJson(shuffleOff);
      expect(r3 !== null).assertTrue();
      expect(r3!.shufflePlanned).assertFalse();
      expect(r3!.shufflePlan.length).assertEqual(0);
    });

    it('validateShufflePlanAcceptsAndRejectsExpectedShapes', 0, () => {
      expect(validateShufflePlan([2, 0], 3, 1)).assertTrue();
      expect(validateShufflePlan([0], 3, 1)).assertTrue(); // shorter than n-1 allowed
      expect(validateShufflePlan([], 1, 0)).assertTrue();

      expect(validateShufflePlan([3], 3, 1)).assertFalse(); // out of range
      expect(validateShufflePlan([-1], 3, 1)).assertFalse(); // negative
      expect(validateShufflePlan([1.5], 4, 1)).assertFalse(); // non-integer
      expect(validateShufflePlan([0, 0], 3, 1)).assertFalse(); // duplicate
      expect(validateShufflePlan([1], 3, 1)).assertFalse(); // contains current
      expect(validateShufflePlan([0, 2, 3], 3, 1)).assertFalse(); // longer than n-1
      expect(validateShufflePlan([], 0, -1)).assertFalse(); // empty queue
      expect(validateShufflePlan([], 3, 5)).assertFalse(); // bad current index
    });

    it('persistAndRestoreBagContinuesExactRemainingOrder', 0, () => {
      const original = new QueueEngine(11);
      original.setQueueSize(4);
      original.start(3, true, RepeatMode.ALL);
      original.setShuffleOrder([0, 2, 1]); // internal bag [1, 2, 0]
      expect(original.next(true)).assertEqual(0); // plays first of plan (0), bag now [1, 2]

      const state = new PersistedPlaybackState(
        sampleSongs(), original.getCurrentQueueIndex(), 0, RepeatMode.ALL, true, 1.0,
        original.getBag(), true);
      const restoredState = PersistedPlaybackState.fromJson(state.toJson());
      expect(restoredState !== null).assertTrue();
      expect(validateShufflePlan(
        restoredState!.shufflePlan, restoredState!.songs.length, restoredState!.queueIndex)).assertTrue();

      const restoredEngine = new QueueEngine(99);
      restoredEngine.setQueueSize(restoredState!.songs.length);
      restoredEngine.start(restoredState!.queueIndex, true, RepeatMode.ALL);
      restoredEngine.restoreShufflePlan(restoredState!.shufflePlan);

      // Next sequence after cold-start restore matches original bag tail order.
      expect(restoredEngine.next(true)).assertEqual(original.next(true));
      expect(restoredEngine.next(true)).assertEqual(original.next(true));
    });

    it('roundTripsShuffleFutureAlongsidePlan', 0, () => {
      const state = new PersistedPlaybackState(
        sampleSongs(), 0, 0, RepeatMode.ALL, true, 1.0, [2], true, [1]);
      const restored = PersistedPlaybackState.fromJson(state.toJson());
      expect(restored !== null).assertTrue();
      expect(restored!.shuffleFuture.length).assertEqual(1);
      expect(restored!.shuffleFuture[0]).assertEqual(1);
    });

    it('corruptedShuffleFutureOnlyDropsPlan', 0, () => {
      const notArray = '{"songs":[],"shuffle":true,"shufflePlanned":true,"shufflePlan":[1],"shuffleFuture":"bad"}';
      const r1 = PersistedPlaybackState.fromJson(notArray);
      expect(r1 !== null).assertTrue();
      expect(r1!.shufflePlanned).assertFalse();
      expect(r1!.shufflePlan.length).assertEqual(0);
      expect(r1!.shuffleFuture.length).assertEqual(0);

      const badEntry = '{"songs":[],"shuffle":true,"shufflePlanned":true,"shufflePlan":[1],"shuffleFuture":[2,"x"]}';
      const r2 = PersistedPlaybackState.fromJson(badEntry);
      expect(r2 !== null).assertTrue();
      expect(r2!.shufflePlanned).assertFalse();
      expect(r2!.shuffleFuture.length).assertEqual(0);
    });

    it('validateShuffleFutureAcceptsAndRejectsExpectedShapes', 0, () => {
      expect(validateShuffleFuture([1], [2], 3, 0)).assertTrue();
      expect(validateShuffleFuture([], [], 3, 0)).assertTrue();
      expect(validateShuffleFuture([2], [], 3, 0)).assertTrue();
      expect(validateShuffleFuture([0], [], 3, 0)).assertTrue(); // contains current (play next current)
      expect(validateShuffleFuture([1, 1], [], 3, 0)).assertTrue(); // duplicates allowed
      expect(validateShuffleFuture([1, 2, 1], [], 3, 0)).assertTrue(); // longer than n-1 allowed
      expect(validateShuffleFuture([3], [], 3, 0)).assertFalse(); // out of range
      expect(validateShuffleFuture([-1], [], 3, 0)).assertFalse(); // negative
      expect(validateShuffleFuture([1.5], [], 4, 0)).assertFalse(); // non-integer
      expect(validateShuffleFuture([1], [1], 3, 0)).assertFalse(); // overlaps bag
      expect(validateShuffleFuture([], [], 0, -1)).assertFalse(); // empty queue
      expect(validateShuffleFuture([], [], 3, 5)).assertFalse(); // bad current index
    });

    it('roundTripsRollbackTrajectoryWithCurrentAndRepeatedFuture', 0, () => {
      const engine = new QueueEngine(5);
      engine.setQueueSize(3);
      engine.start(0, true, RepeatMode.ALL);
      engine.setShuffleOrder([1, 2]); // internal bag [2, 1]
      expect(engine.next(false)).assertEqual(1);
      engine.playAt(0);
      expect(engine.previous()).assertEqual(1);
      expect(engine.previous()).assertEqual(0);
      const bag = engine.getBag();
      const future = engine.getFuture();
      expect(bag.length).assertEqual(1);
      expect(bag[0]).assertEqual(2);
      expect(future.length).assertEqual(2);
      expect(future[0]).assertEqual(0);
      expect(future[1]).assertEqual(1);

      const state = new PersistedPlaybackState(
        sampleSongs(), engine.getCurrentQueueIndex(), 0, RepeatMode.ALL, true, 1.0, bag, true, future);
      const restoredState = PersistedPlaybackState.fromJson(state.toJson());
      expect(restoredState !== null).assertTrue();
      expect(restoredState!.shuffleFuture.length).assertEqual(2);
      expect(validateShufflePlan(restoredState!.shufflePlan, 3, 0)).assertTrue();
      expect(validateShuffleFuture(
        restoredState!.shuffleFuture, restoredState!.shufflePlan, 3, 0)).assertTrue();

      const restored = new QueueEngine(99);
      restored.setQueueSize(3);
      restored.start(0, true, RepeatMode.ALL);
      restored.restoreShufflePlan(restoredState!.shufflePlan, restoredState!.shuffleFuture);
      expect(restored.getFuture().length).assertEqual(2);
      expect(restored.getFuture()[0]).assertEqual(0);
      expect(restored.getFuture()[1]).assertEqual(1);
      expect(restored.next(false)).assertEqual(engine.next(false));
      expect(restored.next(false)).assertEqual(engine.next(false));
      expect(restored.next(false)).assertEqual(engine.next(false));
    });

    it('restoreKeepsDuplicateAndCurrentFutureEntries', 0, () => {
      const state = new PersistedPlaybackState(
        sampleSongs(), 0, 0, RepeatMode.ALL, true, 1.0, [2], true, [1, 1, 0]);
      const restoredState = PersistedPlaybackState.fromJson(state.toJson());
      expect(restoredState!.shuffleFuture.length).assertEqual(3);
      expect(validateShuffleFuture(
        restoredState!.shuffleFuture, restoredState!.shufflePlan, 3, 0)).assertTrue();
      const engine = new QueueEngine(99);
      engine.setQueueSize(3);
      engine.start(0, true, RepeatMode.ALL);
      engine.restoreShufflePlan(restoredState!.shufflePlan, restoredState!.shuffleFuture);
      expect(engine.getFuture().length).assertEqual(3);
      expect(engine.getFuture()[0]).assertEqual(1);
      expect(engine.getFuture()[1]).assertEqual(1);
      expect(engine.getFuture()[2]).assertEqual(0);
      expect(engine.next(false)).assertEqual(0);
      expect(engine.next(false)).assertEqual(1);
      expect(engine.next(false)).assertEqual(1);
      expect(engine.next(false)).assertEqual(2);
    });

    it('roundTripsPlayNextOnCurrentTrack', 0, () => {
      const engine = new QueueEngine(3);
      engine.setQueueSize(2);
      engine.start(0, true, RepeatMode.OFF);
      engine.setShuffleOrder([1]); // bag [1]
      // "下一首播放" on the current song: future records the current index.
      engine.applyQueueEdit(0, 0, 0, 2, 0, false);
      expect(engine.getCurrentQueueIndex()).assertEqual(0);
      expect(engine.getFuture().length).assertEqual(1);
      expect(engine.getFuture()[0]).assertEqual(0);
      expect(engine.getBag().indexOf(0)).assertEqual(-1);

      const state = new PersistedPlaybackState(
        sampleSongs().slice(0, 2), 0, 0, RepeatMode.OFF, true, 1.0,
        engine.getBag(), true, engine.getFuture());
      const restoredState = PersistedPlaybackState.fromJson(state.toJson());
      expect(restoredState!.shuffleFuture.length).assertEqual(1);
      expect(restoredState!.shuffleFuture[0]).assertEqual(0);
      expect(validateShufflePlan(restoredState!.shufflePlan, 2, 0)).assertTrue();
      expect(validateShuffleFuture(
        restoredState!.shuffleFuture, restoredState!.shufflePlan, 2, 0)).assertTrue();
      const restored = new QueueEngine(99);
      restored.setQueueSize(2);
      restored.start(0, true, RepeatMode.OFF);
      restored.restoreShufflePlan(restoredState!.shufflePlan, restoredState!.shuffleFuture);
      expect(restored.getFuture().length).assertEqual(1);
      expect(restored.getFuture()[0]).assertEqual(0);
      expect(restored.next(false)).assertEqual(0);
      expect(restored.next(false)).assertEqual(1);
    });

    it('filtersCurrentIndexOutOfPersistedPlan', 0, () => {
      const filtered = filterPersistedShufflePlan([2, 1, 0], 1);
      expect(filtered.length).assertEqual(2);
      expect(filtered[0]).assertEqual(2);
      expect(filtered[1]).assertEqual(0);
      expect(filterPersistedShufflePlan([], 0).length).assertEqual(0);
    });

    it('nextUpTrackSurvivesPersistAndRestoreWhenBagEmpty', 0, () => {
      const engine = new QueueEngine(7);
      engine.setQueueSize(2);
      engine.start(0, true, RepeatMode.OFF);
      engine.setShuffleOrder([1]); // bag [1], planned
      // "下一首播放" existing index 1: moves it from bag to future (bag empty, future [1]).
      engine.applyQueueEdit(1, 1, 1, 2, 0, false);
      expect(engine.getBag().length).assertEqual(0);
      expect(engine.getFuture().length).assertEqual(1);
      expect(engine.getFuture()[0]).assertEqual(1);
      expect(engine.isPlannedShuffle()).assertTrue();

      const state = new PersistedPlaybackState(
        sampleSongs().slice(0, 2), 0, 0, RepeatMode.OFF, true, 1.0,
        engine.getBag(), true, engine.getFuture());
      const restoredState = PersistedPlaybackState.fromJson(state.toJson());
      expect(restoredState !== null).assertTrue();
      expect(restoredState!.shuffleFuture.length).assertEqual(1);
      expect(restoredState!.shuffleFuture[0]).assertEqual(1);
      expect(validateShufflePlan(restoredState!.shufflePlan, 2, 0)).assertTrue();
      expect(validateShuffleFuture(
        restoredState!.shuffleFuture, restoredState!.shufflePlan, 2, 0)).assertTrue();

      const restored = new QueueEngine(99);
      restored.setQueueSize(2);
      restored.start(0, true, RepeatMode.OFF);
      restored.restoreShufflePlan(restoredState!.shufflePlan, restoredState!.shuffleFuture);
      expect(restored.next(false)).assertEqual(1);
    });

    it('restoreShufflePlanRestoresBagAndFutureOrder', 0, () => {
      const engine = new QueueEngine(5);
      engine.setQueueSize(4);
      engine.start(0, true, RepeatMode.ALL);
      engine.setShuffleOrder([1, 2, 3]); // bag [3, 2, 1]
      engine.applyQueueEdit(2, 1, 1, 4, 0, false); // move index 2 to next -> future [1], bag [3, 2]
      expect(engine.getFuture().length).assertEqual(1);
      expect(engine.getFuture()[0]).assertEqual(1);

      const restored = new QueueEngine(99);
      restored.setQueueSize(4);
      restored.start(0, true, RepeatMode.ALL);
      restored.restoreShufflePlan(engine.getBag(), engine.getFuture());
      expect(restored.next(false)).assertEqual(engine.next(false)); // future 1
      expect(restored.next(false)).assertEqual(engine.next(false)); // bag top
      expect(restored.next(false)).assertEqual(engine.next(false));
    });

    it('olderWriteCannotAcknowledgeNewerClearDuringFailedPrimaryWrite', 0, async () => {
      const values = new Map<string, string>();
      const mocks = new MockKit();
      let writes = 0;
      let second: Promise<boolean> | null = null;
      mocks.mockProperty(AppPreferences, 'getString',
        async (key: string, fallback: string): Promise<string> => values.get(key) ?? fallback);
      mocks.mockProperty(AppPreferences, 'putStringVerified',
        async (key: string, value: string): Promise<boolean> => {
          if (key === 'shuffle_taste') {
            writes++;
            if (writes === 1) {
              second = ShuffleTasteRepository.clear();
            } else if (writes === 2) {
              return false;
            }
          }
          values.set(key, value);
          return true;
        });
      try {
        const first = ShuffleTasteRepository.clear();
        ShuffleTasteRepository.notePlayed('beforeSecondClear', Date.now());
        expect(await first).assertTrue();
        expect(await second).assertFalse();
        expect((values.get('shuffle_taste') ?? '').includes('beforeSecondClear')).assertTrue();
        ShuffleTasteRepository.flush();
        for (let i = 0; i < 50 && writes < 3; i++) {
          await new Promise<void>((resolve: () => void) => setTimeout(resolve, 10));
        }
        expect(writes).assertEqual(3);
        expect(values.get('shuffle_taste.bak') ?? 'missing').assertEqual('');
        expect((values.get('shuffle_taste') ?? '').includes('beforeSecondClear')).assertFalse();
      } finally {
        mocks.clearAll();
      }
    });

    it('clearKeepsBackupClearedWhenRetriedByFlush', 0, async () => {
      const values = new Map<string, string>();
      const oldPayload = '{"version":1,"entries":{"oldSong":{"lastPlayedAt":1,"skipPoints":0,"skipUpdatedAt":0}}}';
      values.set('shuffle_taste', oldPayload);
      values.set('shuffle_taste.bak', oldPayload);
      let failPrimaryOnce = true;
      const mocks = new MockKit();
      mocks.mockProperty(AppPreferences, 'getString',
        async (key: string, fallback: string): Promise<string> => values.get(key) ?? fallback);
      mocks.mockProperty(AppPreferences, 'putString',
        async (key: string, value: string): Promise<void> => {
          values.set(key, value);
        });
      mocks.mockProperty(AppPreferences, 'putStringVerified',
        async (key: string, value: string): Promise<boolean> => {
          if (key === 'shuffle_taste' && failPrimaryOnce) {
            failPrimaryOnce = false;
            return false;
          }
          values.set(key, value);
          return true;
        });
      try {
        const cleared = await ShuffleTasteRepository.clear();
        expect(cleared).assertFalse();
        expect(values.get('shuffle_taste.bak') ?? '').assertEqual('');
        expect(values.get('shuffle_taste') ?? '').assertEqual(oldPayload);

        ShuffleTasteRepository.flush();
        for (let i = 0; i < 50 && values.get('shuffle_taste') === oldPayload; i++) {
          await new Promise<void>((resolve: () => void) => setTimeout(resolve, 10));
        }
        const rewritten = values.get('shuffle_taste') ?? '';
        expect(rewritten !== oldPayload).assertTrue();
        expect(rewritten.indexOf('oldSong') < 0).assertTrue();
        expect(values.get('shuffle_taste.bak') ?? '').assertEqual('');
      } finally {
        mocks.clearAll();
      }
    });
  });
}
