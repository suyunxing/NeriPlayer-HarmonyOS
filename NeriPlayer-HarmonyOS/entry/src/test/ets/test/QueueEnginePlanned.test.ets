import { describe, it, expect } from '@ohos/hypium';
import { QueueEngine } from '../../../main/ets/player/queue/QueueEngine';
import { RepeatMode } from '../../../main/ets/player/PlaybackConstants';
import {
  EnhancedShufflePlanContext,
  ListenTogetherShuffleSyncResult,
  applyListenTogetherShuffleSync,
  dropEnhancedShufflePlan,
  isEnhancedShuffleContextActive,
  shouldDropEnhancedShufflePlan
} from '../../../main/ets/player/queue/EnhancedShufflePolicy';

function expectList(actual: number[], expected: number[]): void {
  expect(actual.length).assertEqual(expected.length);
  for (let i = 0; i < expected.length; i++) {
    expect(actual[i]).assertEqual(expected[i]);
  }
}

function assertNoDuplicatesAndNotCurrent(engine: QueueEngine): void {
  const bag = engine.getBag();
  const cur = engine.getCurrentQueueIndex();
  const seen: Set<number> = new Set<number>();
  for (const idx of bag) {
    expect(idx >= 0 && idx < engine.getQueueSize()).assertTrue();
    expect(idx === cur).assertFalse();
    expect(seen.has(idx)).assertFalse();
    seen.add(idx);
  }
}

function engineWith(size: number, current: number, seed: number = 7): QueueEngine {
  const engine = new QueueEngine(seed);
  engine.setQueueSize(size);
  engine.start(current, true, RepeatMode.ALL);
  return engine;
}

export default function queueEnginePlannedTest(): void {
  describe('QueueEnginePlanned', () => {
    it('setShuffleOrderPlaysInGivenOrderAndKeepsHistoryFutureSemantics', 0, () => {
      const engine = engineWith(4, 1);
      engine.setShuffleOrder([2, 0, 3]); // play order
      expect(engine.isPlannedShuffle()).assertTrue();
      // Internal bag is reversed: next sits at end.
      expectList(engine.getBag(), [3, 0, 2]);

      expect(engine.next(true)).assertEqual(2);
      // previous parks current (2) into future and goes back to 1.
      expect(engine.previous()).assertEqual(1);
      // next pops future (2) without consuming bag item 0.
      expect(engine.next(true)).assertEqual(2);
      expectList(engine.getBag(), [3, 0]);

      expect(engine.next(true)).assertEqual(0);
      expect(engine.next(true)).assertEqual(3);
      expect(engine.getBag().length).assertEqual(0);
    });

    it('setShuffleOrderFiltersInvalidDuplicatesAndCurrent', 0, () => {
      const engine = engineWith(4, 1);
      engine.setShuffleOrder([1, 1, 99, -1, 0, 2]);
      expectList(engine.getBag(), [2, 0]);
      expect(engine.next(true)).assertEqual(0);
      expect(engine.next(true)).assertEqual(2);
    });

    it('insertIntoShuffleBagOffsetsAndDuplicateGuards', 0, () => {
      const engine = engineWith(5, 0);
      engine.setShuffleOrder([1, 2]); // internal [2, 1]
      engine.insertIntoShuffleBag(3, 0); // immediate next -> at end
      expectList(engine.getBag(), [2, 1, 3]);
      expect(engine.next(true)).assertEqual(3);

      // offset == bag.length -> last in cycle.
      engine.insertIntoShuffleBag(4, engine.getBag().length);
      assertNoDuplicatesAndNotCurrent(engine);
      // Remaining after 3 played: [1, 2]; insert 4 at front of internal array -> [4, 2, 1].
      expectList(engine.getBag(), [4, 2, 1]);

      // Duplicate index already in bag / history / current ignored.
      engine.insertIntoShuffleBag(4, 0);
      engine.insertIntoShuffleBag(3, 0);
      engine.insertIntoShuffleBag(0, 0); // 0 is in bag
      engine.insertIntoShuffleBag(engine.getCurrentQueueIndex(), 0);
      engine.insertIntoShuffleBag(-1, 0);
      engine.insertIntoShuffleBag(99, 0);
      expectList(engine.getBag(), [4, 2, 1]);
    });

    it('applyQueueEditRemapsPlannedBagAndDropsReplacementCurrentIndex', 0, () => {
      const engine = engineWith(5, 1);
      engine.setShuffleOrder([0, 2, 3, 4]); // internal [4, 3, 2, 0]
      // Remove current index 1 -> size 4, replacement at new index 1.
      engine.applyQueueEdit(1, -1, -1, 4, 1, false);
      // Raw shift gives [3, 2, 1, 0]; replacement current (1) is removed.
      expectList(engine.getBag(), [3, 2, 0]);
      assertNoDuplicatesAndNotCurrent(engine);
      expect(engine.isPlannedShuffle()).assertTrue();
      expect(engine.next(true)).assertEqual(0);
      expect(engine.next(true)).assertEqual(2);
      expect(engine.next(true)).assertEqual(3);
    });

    it('addToQueueEndNewSongInsertsIntoRemainingBagWithoutRebuild', 0, () => {
      const engine = engineWith(3, 0);
      engine.setShuffleOrder([1, 2]); // internal [2, 1], history empty
      engine.applyQueueEdit(-1, -1, -1, 4, 0, false);
      const offset = 1; // simulate pickInsertSlot returning 1 of remainingCount=2
      engine.insertIntoShuffleBag(4 - 1, offset);
      // internal [2, 1] with insertPos = 2 - 1 = 1 -> [2, 3, 1] -> play 1, 3, 2.
      assertNoDuplicatesAndNotCurrent(engine);
      expect(engine.next(true)).assertEqual(1);
      expect(engine.next(true)).assertEqual(3);
      expect(engine.next(true)).assertEqual(2);
    });

    it('addToQueueEndExistingSongReappendDoesNotDuplicateInBag', 0, () => {
      const engine = engineWith(3, 1);
      engine.setShuffleOrder([0, 2]); // internal [2, 0]
      // Simulate PlayerManager.addToQueueEnd moving existingIndex=2 to end (index 2).
      engine.applyQueueEdit(2, -1, -1, 3, 1, false);
      expectList(engine.getBag(), [0]);
      engine.insertIntoShuffleBag(2, 0);
      expectList(engine.getBag(), [0, 2]);
      assertNoDuplicatesAndNotCurrent(engine);
      expect(engine.next(true)).assertEqual(2);
      expect(engine.next(true)).assertEqual(0);
    });

    it('addToQueueEndCurrentSongReappendNeverPutsCurrentIntoBag', 0, () => {
      const engine = engineWith(3, 0);
      engine.setShuffleOrder([1, 2]); // internal [2, 1]
      // Simulate PlayerManager: remove index 0, push current song at end (index 2).
      // resolveCurrentIndexAfterEdit finds currentSong stableKey at index 2.
      engine.applyQueueEdit(0, -1, -1, 3, 2, false);
      expect(engine.getCurrentQueueIndex()).assertEqual(2);
      engine.insertIntoShuffleBag(2, 0); // must be ignored (current index)
      assertNoDuplicatesAndNotCurrent(engine);
      // Old songs at indices 1 and 2 shifted to 0 and 1; current (now at 2) is absent.
      expectList(engine.getBag(), [1, 0]);
      expect(engine.next(true)).assertEqual(0);
      expect(engine.next(true)).assertEqual(1);
    });

    it('insertNextInPlannedModeParksInFutureAndLeavesBagOrder', 0, () => {
      const engine = engineWith(4, 1);
      engine.setShuffleOrder([0, 2, 3]); // internal [3, 2, 0]
      // Insert existing index 3 right after current (insertIndex 2, newSongIndex 2).
      engine.applyQueueEdit(3, 2, 2, 4, 1, false);
      expectList(engine.getFuture(), [2]);
      expect(engine.getBag().indexOf(2)).assertEqual(-1);
      expect(engine.next(true)).assertEqual(2);
      assertNoDuplicatesAndNotCurrent(engine);
    });

    it('toJsonFromJsonRoundTripsPlannedFlagAndBagOrder', 0, () => {
      const engine = engineWith(6, 0);
      engine.setShuffleOrder([4, 2, 5, 1, 3]);
      const json = engine.toJson();
      const restored = QueueEngine.fromJson(json, 6);
      expect(restored !== null).assertTrue();
      expect(restored!.isPlannedShuffle()).assertTrue();
      expectList(restored!.getBag(), engine.getBag());

      // Clone next must match live next on a non-empty planned bag.
      expect(restored!.next(true)).assertEqual(engine.next(true));
      expect(restored!.next(true)).assertEqual(engine.next(true));

      // Legacy JSON without plannedShuffle defaults to false.
      const legacy = QueueEngine.fromJson(
        '{"shuffle":true,"repeatMode":1,"currentIndex":0,"bag":[2,1],"history":[],"future":[],"randomState":5}', 4);
      expect(legacy !== null).assertTrue();
      expect(legacy!.isPlannedShuffle()).assertFalse();
    });

    it('modeTransitionsClearPlannedFlag', 0, () => {
      const engine = engineWith(4, 0);
      engine.setShuffleOrder([1, 2, 3]);
      expect(engine.isPlannedShuffle()).assertTrue();

      engine.rebuildShuffleBag(0);
      expect(engine.isPlannedShuffle()).assertFalse();

      engine.setShuffleOrder([1, 2, 3]);
      engine.setShuffle(true);
      expect(engine.isPlannedShuffle()).assertFalse();

      engine.setShuffleOrder([1, 2, 3]);
      engine.setShuffle(false);
      expect(engine.isPlannedShuffle()).assertFalse();

      engine.setShuffle(true);
      engine.setShuffleOrder([1, 2, 3]);
      engine.start(0, true, RepeatMode.ALL);
      expect(engine.isPlannedShuffle()).assertFalse();

      engine.setShuffleOrder([1, 2, 3]);
      engine.reset();
      expect(engine.isPlannedShuffle()).assertFalse();

      // rebuildShuffleBag clears it inside applyQueueEdit rebuild branch too.
      engine.start(0, true, RepeatMode.ALL);
      engine.setShuffleOrder([1, 2, 3]);
      engine.applyQueueEdit(-1, -1, -1, 5, 0, true);
      expect(engine.isPlannedShuffle()).assertFalse();
    });

    it('singleTrackQueueReturnsCurrentWithoutCrashing', 0, () => {
      const engine = engineWith(1, 0);
      engine.setShuffleOrder([]);
      expect(engine.isPlannedShuffle()).assertTrue();
      expect(engine.next(true)).assertEqual(0);
      expect(engine.getBag().length).assertEqual(0);
    });

    it('replanningReservesNextUpAndRepeatedRollbackWithoutDroppingEither', 0, () => {
      const engine = engineWith(4, 0);
      engine.restoreShufflePlan([3, 2], [1, 0, 1]);
      engine.setShuffleOrder([1, 2, 3]);
      expectList(engine.getBag(), [3, 2]);
      expectList(engine.getFuture(), [1, 0, 1]);
      const played: number[] = [];
      for (let i = 0; i < 5; i++) {
        played.push(engine.next(false));
      }
      expectList(played, [1, 0, 1, 2, 3]);
    });

    it('dragRemapsPlannedSongAndFutureWithoutLosingTheirSlots', 0, () => {
      const engine = engineWith(4, 0);
      engine.restoreShufflePlan([3, 2], [1]);
      engine.applyQueueEdit(2, 1, -1, 4, 0, false);
      expectList(engine.getBag(), [3, 1]);
      expectList(engine.getFuture(), [2]);
      engine.applyQueueEdit(2, 3, -1, 4, 0, false);
      expectList(engine.getBag(), [2, 1]);
      expectList(engine.getFuture(), [3]);
      expect(engine.next(false)).assertEqual(3);
      expect(engine.next(false)).assertEqual(1);
      expect(engine.next(false)).assertEqual(2);
    });

    it('previousRemovesRevisitedTrackFromPlannedBag', 0, () => {
      const engine = engineWith(3, 0);
      engine.setShuffleOrder([1, 2]); // internal bag [2, 1]
      expect(engine.next(true)).assertEqual(1);
      expect(engine.next(true)).assertEqual(2);
      engine.setShuffleOrder([0, 1]); // refilled cycle around 2: internal [1, 0]
      expect(engine.previous()).assertEqual(1);
      expect(engine.getBag().indexOf(1)).assertEqual(-1);
      assertNoDuplicatesAndNotCurrent(engine);
      expect(engine.next(true)).assertEqual(2); // future returns to old current
      expect(engine.next(true)).assertEqual(0);
    });

    it('consecutivePreviousAcrossCycleRefillNeverReplaysCurrent', 0, () => {
      const engine = engineWith(3, 0);
      engine.setShuffleOrder([1, 2]);
      expect(engine.next(true)).assertEqual(1);
      expect(engine.next(true)).assertEqual(2);
      engine.setShuffleOrder([0, 1]); // refilled bag [1, 0]
      expect(engine.previous()).assertEqual(1);
      expect(engine.previous()).assertEqual(0);
      expectList(engine.getBag(), []);
      expectList(engine.getFuture(), [2, 1]);
      assertNoDuplicatesAndNotCurrent(engine);
      expect(engine.next(true)).assertEqual(1);
      expect(engine.next(true)).assertEqual(2);
    });

    it('roomWithIdenticalStateDropsPersonalEnhancedPlan', 0, () => {
      const engine = engineWith(4, 1);
      engine.setShuffleOrder([2, 0, 3]); // internal bag [3, 0, 2]
      const context = new EnhancedShufflePlanContext();
      context.listenTogetherActive = true;
      context.enhancedShuffleEnabled = true;
      context.shuffleEnabled = engine.shuffle; // room shuffle matches local
      context.plannedShuffle = engine.isPlannedShuffle();
      expect(isEnhancedShuffleContextActive(context)).assertFalse();
      expect(shouldDropEnhancedShufflePlan(context)).assertTrue();
      // Room shuffle flag equals the local engine (no mode rebuild branch),
      // yet the shared sync helper must still drop the personal plan.
      const syncResult = applyListenTogetherShuffleSync(engine, true, context);
      expect(syncResult).assertEqual(ListenTogetherShuffleSyncResult.PLAN_DROPPED);
      expect(engine.isPlannedShuffle()).assertFalse();
      expect(engine.shuffle).assertTrue();
      assertNoDuplicatesAndNotCurrent(engine);
      expect(engine.getBag().length).assertEqual(3);
      expect(engine.getFuture().length).assertEqual(0);
      expect(engine.getHistory().length).assertEqual(0);
      expect(dropEnhancedShufflePlan(engine)).assertFalse();
      expect(applyListenTogetherShuffleSync(engine, true, context))
        .assertEqual(ListenTogetherShuffleSyncResult.NONE);
      // A room shuffle toggle still goes through the mode-change branch.
      expect(applyListenTogetherShuffleSync(engine, false, context))
        .assertEqual(ListenTogetherShuffleSyncResult.MODE_CHANGED);
      expect(engine.shuffle).assertFalse();
      expect(engine.isPlannedShuffle()).assertFalse();
    });

    it('localContextKeepsPlanAndLeavingRoomRebuildsItPerSettings', 0, () => {
      const engine = engineWith(4, 1);
      engine.setShuffleOrder([2, 0, 3]);
      const local = new EnhancedShufflePlanContext();
      local.listenTogetherActive = false;
      local.enhancedShuffleEnabled = true;
      local.shuffleEnabled = true;
      local.plannedShuffle = engine.isPlannedShuffle();
      expect(isEnhancedShuffleContextActive(local)).assertTrue();
      expect(shouldDropEnhancedShufflePlan(local)).assertFalse();

      expect(dropEnhancedShufflePlan(engine)).assertTrue();
      expect(engine.isPlannedShuffle()).assertFalse();
      // Leaving the room with enhanced shuffle enabled installs a fresh plan.
      const exitEnabled = new EnhancedShufflePlanContext();
      exitEnabled.listenTogetherActive = false;
      exitEnabled.enhancedShuffleEnabled = true;
      exitEnabled.shuffleEnabled = engine.shuffle;
      exitEnabled.plannedShuffle = engine.isPlannedShuffle();
      expect(isEnhancedShuffleContextActive(exitEnabled)).assertTrue();
      engine.setShuffleOrder([3, 0, 2]);
      expect(engine.isPlannedShuffle()).assertTrue();
      expect(engine.next(true)).assertEqual(3);
      expect(engine.next(true)).assertEqual(0);
      expect(engine.next(true)).assertEqual(2);

      // Leaving with the setting off never keeps/installs a planned cycle.
      const exitDisabled = new EnhancedShufflePlanContext();
      exitDisabled.listenTogetherActive = false;
      exitDisabled.enhancedShuffleEnabled = false;
      exitDisabled.shuffleEnabled = true;
      exitDisabled.plannedShuffle = true;
      expect(isEnhancedShuffleContextActive(exitDisabled)).assertFalse();
      expect(shouldDropEnhancedShufflePlan(exitDisabled)).assertTrue();
    });
  });
}
