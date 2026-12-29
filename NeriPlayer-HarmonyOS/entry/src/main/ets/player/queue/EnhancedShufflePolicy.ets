// SPDX-License-Identifier: GPL-3.0

import { QueueEngine } from './QueueEngine';

/**
 * Eligibility snapshot for the personal enhanced-shuffle plan. Listen-together
 * rooms arbitrate playback themselves, so a room disables enhanced shuffle
 * even when the setting stays on.
 */
export class EnhancedShufflePlanContext {
  listenTogetherActive: boolean = false;
  enhancedShuffleEnabled: boolean = true;
  shuffleEnabled: boolean = false;
  plannedShuffle: boolean = false;
}

/** True when enhanced shuffle governs local track selection. */
export function isEnhancedShuffleContextActive(context: EnhancedShufflePlanContext): boolean {
  return context.shuffleEnabled && context.enhancedShuffleEnabled && !context.listenTogetherActive;
}

/**
 * True when an existing planned bag must be dropped because enhanced shuffle
 * no longer applies (entered a room or turned the setting off). It is derived
 * from flags alone, so it also fires when a room snapshot's queue, index and
 * shuffle mode already match the local player and no engine rebuild happens.
 */
export function shouldDropEnhancedShufflePlan(context: EnhancedShufflePlanContext): boolean {
  return context.plannedShuffle && !isEnhancedShuffleContextActive(context);
}

/**
 * Drops a leftover planned bag by returning to uniform shuffle (or no bag
 * when shuffle is off). Returns true when a plan was present.
 */
export function dropEnhancedShufflePlan(engine: QueueEngine): boolean {
  if (!engine.isPlannedShuffle()) {
    return false;
  }
  engine.setShuffle(engine.shuffle);
  return true;
}

export enum ListenTogetherShuffleSyncResult {
  NONE = 0,
  MODE_CHANGED = 1,
  PLAN_DROPPED = 2
}

/**
 * Applies the room's shuffle flag and keeps the enhanced-shuffle plan in sync
 * with listen-together eligibility. Called for every applied room state,
 * including one whose queue/index/shuffle match local state, so a leftover
 * personal plan is dropped even when no engine rebuild happens.
 */
export function applyListenTogetherShuffleSync(
  engine: QueueEngine,
  shuffleEnabled: boolean | null,
  context: EnhancedShufflePlanContext
): ListenTogetherShuffleSyncResult {
  if (shuffleEnabled !== null && shuffleEnabled !== engine.shuffle) {
    engine.setShuffle(shuffleEnabled);
    return ListenTogetherShuffleSyncResult.MODE_CHANGED;
  }
  if (shouldDropEnhancedShufflePlan(context)) {
    return dropEnhancedShufflePlan(engine)
      ? ListenTogetherShuffleSyncResult.PLAN_DROPPED
      : ListenTogetherShuffleSyncResult.NONE;
  }
  return ListenTogetherShuffleSyncResult.NONE;
}
