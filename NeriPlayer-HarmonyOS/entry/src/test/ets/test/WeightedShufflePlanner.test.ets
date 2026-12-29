import { describe, it, expect } from '@ohos/hypium';
import {
  ShuffleTasteState,
  applyPlayed,
  applySkip
} from '../../../main/ets/player/queue/ShuffleTaste';
import {
  ShuffleCandidate,
  ShuffleRng,
  buildWeightedShuffleOrder,
  pickInsertSlot,
  pickWeightedStartIndex
} from '../../../main/ets/player/queue/WeightedShufflePlanner';

const NOW: number = 1700000000000;

/** Deterministic xorshift32 in (0,1); avoids LCG low-bit lattice artifacts. */
function seededRng(seed: number): ShuffleRng {
  let s = (((seed >>> 0) ^ 0x9e3779b9) >>> 0);
  s = (Math.imul(s, 2654435761) >>> 0) || 1;
  const step = (): number => {
    s = (s ^ (s << 13)) >>> 0;
    s = (s ^ (s >>> 17)) >>> 0;
    s = (s ^ (s << 5)) >>> 0;
    return s;
  };
  // Warm up so small sequential seeds decorrelate in the high bits too.
  for (let i = 0; i < 16; i++) {
    step();
  }
  return new ShuffleRng((): number => (step() + 0.5) / 4294967296);
}

function listEq(actual: number[], expected: number[]): boolean {
  if (actual.length !== expected.length) {
    return false;
  }
  for (let i = 0; i < actual.length; i++) {
    if (actual[i] !== expected[i]) {
      return false;
    }
  }
  return true;
}

function sortedCopy(list: number[]): number[] {
  const copy = list.slice();
  copy.sort((a: number, b: number): number => a - b);
  return copy;
}

export default function weightedShufflePlannerTest(): void {
  describe('WeightedShufflePlanner', () => {
    it('deterministicForSameSeedAndDiffersAcrossSeeds', 0, () => {
      const taste = new ShuffleTasteState();
      const candidates: ShuffleCandidate[] = [];
      for (let i = 0; i < 12; i++) {
        candidates.push(new ShuffleCandidate(i, `k${i}`, `a${i}`, `al${i}`));
      }
      const a = buildWeightedShuffleOrder(candidates, taste, NOW, seededRng(42));
      const b = buildWeightedShuffleOrder(candidates, taste, NOW, seededRng(42));
      const c = buildWeightedShuffleOrder(candidates, taste, NOW, seededRng(777));
      expect(listEq(a, b)).assertTrue();
      expect(listEq(a, c)).assertFalse();
    });

    it('returnsPermutationOfCandidateQueueIndices', 0, () => {
      const taste = new ShuffleTasteState();
      const candidates: ShuffleCandidate[] = [
        new ShuffleCandidate(2, 'k2', 'a', 'x'),
        new ShuffleCandidate(5, 'k5', 'b', 'y'),
        new ShuffleCandidate(7, 'k7', 'c', 'z'),
        new ShuffleCandidate(1, 'k1', 'd', 'w')
      ];
      const order = buildWeightedShuffleOrder(candidates, taste, NOW, seededRng(9));
      expect(listEq(sortedCopy(order), [1, 2, 5, 7])).assertTrue();
      expect(buildWeightedShuffleOrder([], taste, NOW, seededRng(9)).length).assertEqual(0);
    });

    it('benchedExcludedUnlessAllBenched', 0, () => {
      const taste = new ShuffleTasteState();
      applySkip(taste, 'bad', NOW);
      applySkip(taste, 'bad', NOW);
      const candidates: ShuffleCandidate[] = [
        new ShuffleCandidate(0, 'good0', '', ''),
        new ShuffleCandidate(1, 'bad', '', ''),
        new ShuffleCandidate(2, 'good1', '', '')
      ];
      for (let s = 1; s <= 20; s++) {
        const order = buildWeightedShuffleOrder(candidates, taste, NOW, seededRng(s));
        expect(order.indexOf(1)).assertEqual(-1);
        expect(sortedCopy(order).length).assertEqual(2);
      }

      // All benched -> fallback includes everyone.
      const allBad = new ShuffleTasteState();
      applySkip(allBad, 'a', NOW);
      applySkip(allBad, 'a', NOW);
      applySkip(allBad, 'b', NOW);
      applySkip(allBad, 'b', NOW);
      const allBenchCandidates: ShuffleCandidate[] = [
        new ShuffleCandidate(0, 'a', '', ''),
        new ShuffleCandidate(1, 'b', '', '')
      ];
      const fallback = buildWeightedShuffleOrder(allBenchCandidates, allBad, NOW, seededRng(3));
      expect(listEq(sortedCopy(fallback), [0, 1])).assertTrue();
    });

    it('longUnplayedOutranksRecentCooldownOnAverage', 0, () => {
      const taste = new ShuffleTasteState();
      const candidates: ShuffleCandidate[] = [];
      for (let i = 0; i < 3; i++) {
        candidates.push(new ShuffleCandidate(i, `fresh${i}`, '', ''));
      }
      for (let i = 3; i < 6; i++) {
        applyPlayed(taste, `cool${i}`, NOW - 10 * 1000);
        candidates.push(new ShuffleCandidate(i, `cool${i}`, '', ''));
      }
      let highSum = 0;
      let lowSum = 0;
      const seeds = 200;
      for (let s = 1; s <= seeds; s++) {
        const order = buildWeightedShuffleOrder(candidates, taste, NOW, seededRng(s));
        for (let pos = 0; pos < order.length; pos++) {
          if (order[pos] < 3) {
            highSum += pos;
          } else {
            lowSum += pos;
          }
        }
      }
      const avgHigh = highSum / (3 * seeds);
      const avgLow = lowSum / (3 * seeds);
      expect(avgHigh < 2.5).assertTrue();
      expect(avgLow > 3.5).assertTrue();

      // Extreme weight: single fresh (w=8) vs nine cooldown (w=0.1).
      const taste2 = new ShuffleTasteState();
      const c2: ShuffleCandidate[] = [new ShuffleCandidate(0, 'top', '', '')];
      for (let i = 1; i <= 9; i++) {
        applyPlayed(taste2, `c${i}`, NOW - 1000);
        c2.push(new ShuffleCandidate(i, `c${i}`, '', ''));
      }
      let firstCount = 0;
      for (let s = 1; s <= 200; s++) {
        if (buildWeightedShuffleOrder(c2, taste2, NOW, seededRng(s))[0] === 0) {
          firstCount += 1;
        }
      }
      expect(firstCount > 140).assertTrue();
    });

    it('declustersArtistsAndAlbumsWhenFeasibleAndToleratesPigeonhole', 0, () => {
      // 8 artists x 2 tracks (artistKey), 8 albums x 2 tracks paired apart.
      const taste = new ShuffleTasteState();
      const candidates: ShuffleCandidate[] = [];
      for (let i = 0; i < 16; i++) {
        const artist = `ar${i % 8}`;
        const album = `alb${Math.floor(i / 2)}`;
        candidates.push(new ShuffleCandidate(i, `k${i}`, artist, album));
      }
      for (let seed = 1; seed <= 15; seed++) {
        const order = buildWeightedShuffleOrder(candidates, taste, NOW, seededRng(seed));
        expect(order.length).assertEqual(16);
        let artistGapViolations = 0;
        let albumGapViolations = 0;
        for (let i = 0; i < order.length; i++) {
          const cur = candidates[order[i]];
          for (let back = 1; back <= 2 && i - back >= 0; back++) {
            const prev = candidates[order[i - back]];
            if (cur.artistKey === prev.artistKey) {
              artistGapViolations += 1;
            }
          }
          if (i >= 1 && cur.albumKey === candidates[order[i - 1]].albumKey) {
            albumGapViolations += 1;
          }
        }
        expect(artistGapViolations).assertEqual(0);
        expect(albumGapViolations).assertEqual(0);
      }

      // Single artist (or empty constraint) never crashes and stays a permutation.
      const solo: ShuffleCandidate[] = [];
      for (let i = 0; i < 20; i++) {
        solo.push(new ShuffleCandidate(i, `s${i}`, 'only', ''));
      }
      const soloOrder = buildWeightedShuffleOrder(solo, taste, NOW, seededRng(5));
      const expectedSolo: number[] = [];
      for (let i = 0; i < 20; i++) {
        expectedSolo.push(i);
      }
      expect(listEq(sortedCopy(soloOrder), expectedSolo)).assertTrue();
    });

    it('duplicateIdentityCopiesEachAppearOnceByIndex', 0, () => {
      // Two queue slots share one stableKey: each index appears once.
      const taste = new ShuffleTasteState();
      applyPlayed(taste, 'shared', NOW - 1);
      const candidates: ShuffleCandidate[] = [
        new ShuffleCandidate(0, 'shared', '', ''),
        new ShuffleCandidate(3, 'shared', '', ''),
        new ShuffleCandidate(6, 'other', '', '')
      ];
      const order = buildWeightedShuffleOrder(candidates, taste, NOW, seededRng(11));
      expect(listEq(sortedCopy(order), [0, 3, 6])).assertTrue();
    });

    it('pickWeightedStartIndexPrefersFreshAndSkipsBenched', 0, () => {
      expect(pickWeightedStartIndex([], new ShuffleTasteState(), NOW, seededRng(1))).assertEqual(-1);

      const taste = new ShuffleTasteState();
      applySkip(taste, 'benched', NOW);
      applySkip(taste, 'benched', NOW);
      const candidates: ShuffleCandidate[] = [
        new ShuffleCandidate(4, 'benched', '', ''),
        new ShuffleCandidate(8, 'fresh', '', '')
      ];
      for (let s = 1; s <= 100; s++) {
        expect(pickWeightedStartIndex(candidates, taste, NOW, seededRng(s))).assertEqual(8);
      }

      // All benched -> still returns one of them.
      const allB = new ShuffleTasteState();
      applySkip(allB, 'a', NOW);
      applySkip(allB, 'a', NOW);
      applySkip(allB, 'b', NOW);
      applySkip(allB, 'b', NOW);
      const allBC: ShuffleCandidate[] = [
        new ShuffleCandidate(4, 'a', '', ''),
        new ShuffleCandidate(8, 'b', '', '')
      ];
      const fallbackPick = pickWeightedStartIndex(allBC, allB, NOW, seededRng(2));
      expect(fallbackPick === 4 || fallbackPick === 8).assertTrue();

      // Fresh vs cooldown statistical preference.
      const taste2 = new ShuffleTasteState();
      const c2: ShuffleCandidate[] = [new ShuffleCandidate(0, 'fresh', '', '')];
      for (let i = 1; i <= 3; i++) {
        applyPlayed(taste2, `c${i}`, NOW - 1000);
        c2.push(new ShuffleCandidate(i, `c${i}`, '', ''));
      }
      let freshPicks = 0;
      for (let s = 1; s <= 300; s++) {
        if (pickWeightedStartIndex(c2, taste2, NOW, seededRng(s)) === 0) {
          freshPicks += 1;
        }
      }
      expect(freshPicks > 240).assertTrue();
    });

    it('pickInsertSlotCoversRangeWithoutFixedTailBias', 0, () => {
      expect(pickInsertSlot(0, seededRng(1))).assertEqual(0);
      const seen: Set<number> = new Set<number>();
      for (let s = 1; s <= 200; s++) {
        const slot = pickInsertSlot(5, seededRng(s));
        expect(slot >= 0 && slot <= 5).assertTrue();
        seen.add(slot);
      }
      expect(seen.size >= 5).assertTrue();
    });
  });
}
