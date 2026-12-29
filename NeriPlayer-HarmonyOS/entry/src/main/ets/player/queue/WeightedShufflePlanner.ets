// SPDX-License-Identifier: GPL-3.0

import {
  ShuffleTasteEntry,
  ShuffleTasteState,
  ShuffleTuning,
  isBenched,
  weightFor
} from './ShuffleTaste';

/** Candidate queue entry for a weighted shuffle pass. */
export class ShuffleCandidate {
  index: number;
  key: string;
  artistKey: string;
  albumKey: string;

  constructor(index: number, key: string, artistKey: string, albumKey: string) {
    this.index = index;
    this.key = key;
    this.artistKey = artistKey;
    this.albumKey = albumKey;
  }
}

/**
 * Uniform random source in (0, 1); production uses the default Math.random,
 * tests inject seeded callbacks. Declared as a class because ArkTS forbids
 * object-literal implementations of interfaces with method signatures.
 */
export class ShuffleRng {
  private readonly source: () => number;

  constructor(source: () => number = (): number => Math.random()) {
    this.source = source;
  }

  nextUnit(): number {
    return this.source();
  }
}

interface WeightedItem {
  index: number;
  weight: number;
  key: string;
  artistKey: string;
  albumKey: string;
}

function clampUnit(value: number): number {
  if (!Number.isFinite(value)) {
    return 0.5;
  }
  if (value < 1e-12) {
    return 1e-12;
  }
  if (value > 1 - 1e-12) {
    return 1 - 1e-12;
  }
  return value;
}

function entryFor(state: ShuffleTasteState, key: string): ShuffleTasteEntry | undefined {
  return state.entries[key];
}

/**
 * Excludes benched candidates unless doing so would leave the pool empty
 * (all benched or only the current track left), so playback always has a choice.
 */
function eligibleItems(
  candidates: ShuffleCandidate[],
  taste: ShuffleTasteState,
  now: number
): WeightedItem[] {
  const nonBenched: WeightedItem[] = [];
  const all: WeightedItem[] = [];
  for (const candidate of candidates) {
    const entry = entryFor(taste, candidate.key);
    const item: WeightedItem = {
      index: candidate.index,
      weight: weightFor(entry, now),
      key: candidate.key,
      artistKey: candidate.artistKey,
      albumKey: candidate.albumKey
    };
    all.push(item);
    if (!isBenched(entry, now)) {
      nonBenched.push(item);
    }
  }
  return nonBenched.length > 0 ? nonBenched : all;
}

/**
 * Full-neighborhood validity of position `pos` (artist window on both sides,
 * album window on both sides). Swapping positions `a` and `b` only changes
 * the items at `a` and `b`, so checking isPosValid(a) and isPosValid(b) on a
 * trial array is both necessary and sufficient for a side-effect-free swap.
 */
function isPosValid(
  plan: number[],
  pos: number,
  byIndex: Map<number, WeightedItem>
): boolean {
  const item = byIndex.get(plan[pos]);
  if (item === undefined) {
    return true;
  }
  if (item.artistKey.length > 0) {
    const from = Math.max(0, pos - ShuffleTuning.ARTIST_GAP);
    const to = Math.min(plan.length - 1, pos + ShuffleTuning.ARTIST_GAP);
    for (let k = from; k <= to; k++) {
      if (k === pos) {
        continue;
      }
      const other = byIndex.get(plan[k]);
      if (other !== undefined && other.artistKey === item.artistKey) {
        return false;
      }
    }
  }
  if (item.albumKey.length > 0) {
    for (let d = -ShuffleTuning.ALBUM_GAP; d <= ShuffleTuning.ALBUM_GAP; d++) {
      if (d === 0) {
        continue;
      }
      const k = pos + d;
      if (k < 0 || k >= plan.length) {
        continue;
      }
      const other = byIndex.get(plan[k]);
      if (other !== undefined && other.albumKey === item.albumKey) {
        return false;
      }
    }
  }
  return true;
}

/** Backward-only conflict check for position `pos` against predecessors. */
function hasBackwardConflict(
  plan: number[],
  pos: number,
  byIndex: Map<number, WeightedItem>
): boolean {
  const item = byIndex.get(plan[pos]);
  if (item === undefined) {
    return false;
  }
  if (item.artistKey.length > 0) {
    const from = Math.max(0, pos - ShuffleTuning.ARTIST_GAP);
    for (let k = from; k < pos; k++) {
      const other = byIndex.get(plan[k]);
      if (other !== undefined && other.artistKey === item.artistKey) {
        return true;
      }
    }
  }
  if (item.albumKey.length > 0) {
    for (let d = 1; d <= ShuffleTuning.ALBUM_GAP && pos - d >= 0; d++) {
      const other = byIndex.get(plan[pos - d]);
      if (other !== undefined && other.albumKey === item.albumKey) {
        return true;
      }
    }
  }
  return false;
}

/**
 * Deterministic two-stage constrained repair for artist/album clustering:
 * - Stage 1 (forward pass, i = 1..n-1): fix backward conflicts at i by swapping
 *   with a later position j within REPAIR_WINDOW when both i and j stay clean.
 * - Stage 2 (up to 4 bounded passes): remaining conflicts (including tail
 *   positions that have no later swap partner) swap within a window on BOTH
 *   sides of i, accepting only swaps that leave both i and j fully valid.
 * Inevitable pigeonhole clusters are left in place. O(passes * n * window).
 */
function repairClustering(order: number[], items: WeightedItem[]): number[] {
  if (order.length < 2) {
    return order;
  }
  const byIndex: Map<number, WeightedItem> = new Map<number, WeightedItem>();
  for (const item of items) {
    byIndex.set(item.index, item);
  }
  const plan: number[] = order.slice();

  for (let i = 1; i < plan.length; i++) {
    if (!hasBackwardConflict(plan, i, byIndex)) {
      continue;
    }
    const maxJ = Math.min(plan.length - 1, i + ShuffleTuning.REPAIR_WINDOW);
    for (let j = i + 1; j <= maxJ; j++) {
      const trial = plan.slice();
      trial[i] = plan[j];
      trial[j] = plan[i];
      if (isPosValid(trial, i, byIndex) && isPosValid(trial, j, byIndex)) {
        plan[i] = trial[i];
        plan[j] = trial[j];
        break;
      }
    }
  }

  const passes = 4;
  for (let pass = 0; pass < passes; pass++) {
    let changed = false;
    for (let i = 1; i < plan.length; i++) {
      if (isPosValid(plan, i, byIndex)) {
        continue;
      }
      const lo = Math.max(0, i - ShuffleTuning.REPAIR_WINDOW);
      const hi = Math.min(plan.length - 1, i + ShuffleTuning.REPAIR_WINDOW);
      for (let j = lo; j <= hi; j++) {
        if (j === i) {
          continue;
        }
        const trial = plan.slice();
        trial[i] = plan[j];
        trial[j] = plan[i];
        if (isPosValid(trial, i, byIndex) && isPosValid(trial, j, byIndex)) {
          plan[i] = trial[i];
          plan[j] = trial[j];
          changed = true;
          break;
        }
      }
    }
    if (!changed) {
      break;
    }
  }
  return plan;
}

/**
 * Builds one cycle's weighted no-replacement order via Efraimidis-Spirakis
 * exponential competition (t_i = -ln(u_i) / w_i ascending == Plackett-Luce),
 * followed by artist/album de-clustering repair.
 *
 * Returns queue indices (candidate.index); position 0 plays first.
 */
export function buildWeightedShuffleOrder(
  candidates: ShuffleCandidate[],
  taste: ShuffleTasteState,
  now: number,
  rng: ShuffleRng
): number[] {
  if (candidates.length === 0) {
    return [];
  }
  const items = eligibleItems(candidates, taste, now);
  const scored: number[][] = [];
  for (const item of items) {
    const u = clampUnit(rng.nextUnit());
    const t = -Math.log(u) / item.weight;
    scored.push([t, item.index]);
  }
  scored.sort((left: number[], right: number[]): number => {
    if (left[0] !== right[0]) {
      return left[0] - right[0];
    }
    return left[1] - right[1];
  });
  const rawOrder: number[] = [];
  for (const pair of scored) {
    rawOrder.push(pair[1]);
  }
  return repairClustering(rawOrder, items);
}

/**
 * Single weighted draw (Plackett-Luce first pick) for a playlist's initial
 * shuffle track. Excludes benched tracks unless all are benched.
 */
export function pickWeightedStartIndex(
  candidates: ShuffleCandidate[],
  taste: ShuffleTasteState,
  now: number,
  rng: ShuffleRng
): number {
  if (candidates.length === 0) {
    return -1;
  }
  const items = eligibleItems(candidates, taste, now);
  let total = 0;
  for (const item of items) {
    total += item.weight;
  }
  if (total <= 0) {
    return items[0].index;
  }
  let target = clampUnit(rng.nextUnit()) * total;
  for (let i = 0; i < items.length; i++) {
    target -= items[i].weight;
    if (target < 0 || i === items.length - 1) {
      return items[i].index;
    }
  }
  return items[items.length - 1].index;
}

/**
 * Random insertion slot for a newly appended track inside the current
 * remaining cycle: 0 = plays immediately next, remainingCount = last in cycle.
 */
export function pickInsertSlot(remainingCount: number, rng: ShuffleRng): number {
  if (remainingCount <= 0) {
    return 0;
  }
  const u = clampUnit(rng.nextUnit());
  return Math.floor(u * (remainingCount + 1));
}
