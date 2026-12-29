import { describe, it, expect } from '@ohos/hypium';
import { PersistedPlaybackState, validateShufflePlan } from '../../../main/ets/model/PersistedPlaybackState';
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
  });
}
