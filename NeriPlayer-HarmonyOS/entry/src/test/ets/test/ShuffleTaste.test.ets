import { describe, it, expect } from '@ohos/hypium';
import { SongItem } from '../../../main/ets/model/SongItem';
import { MusicPlatform } from '../../../main/ets/model/MusicPlatform';
import {
  ShuffleTasteEntry,
  ShuffleTasteState,
  ShuffleTuning,
  albumKey,
  applyPlayed,
  applySkip,
  decayedSkip,
  effectiveSkip,
  freshness,
  DepartureTasteOutcome,
  isBenched,
  isQuickSkip,
  parseTasteState,
  primaryArtistKey,
  pruneTasteState,
  quickSkipThresholdMs,
  resolveDepartureTasteOutcome,
  serializeTasteState,
  shouldRecordSkip,
  weightFor
} from '../../../main/ets/player/queue/ShuffleTaste';

const DAY: number = 24 * 60 * 60 * 1000;
const NOW: number = 1700000000000;

export default function shuffleTasteTest(): void {
  describe('ShuffleTaste', () => {
    it('freshnessCooldownAndRampBoundaries', 0, () => {
      expect(freshness(undefined, NOW)).assertEqual(ShuffleTuning.FRESH_MAX);
      const never = new ShuffleTasteEntry();
      expect(freshness(never, NOW)).assertEqual(ShuffleTuning.FRESH_MAX);

      const played = new ShuffleTasteEntry();
      played.lastPlayedAt = NOW - 1000;
      expect(freshness(played, NOW)).assertEqual(ShuffleTuning.COOLDOWN_WEIGHT);

      played.lastPlayedAt = NOW - ShuffleTuning.COOLDOWN_MS + 1;
      expect(freshness(played, NOW)).assertEqual(ShuffleTuning.COOLDOWN_WEIGHT);

      played.lastPlayedAt = NOW - ShuffleTuning.COOLDOWN_MS;
      expect(freshness(played, NOW)).assertEqual(1);

      played.lastPlayedAt = NOW - ShuffleTuning.COOLDOWN_MS - ShuffleTuning.FRESH_RAMP_MS;
      expect(freshness(played, NOW)).assertEqual(ShuffleTuning.FRESH_MAX);

      played.lastPlayedAt = NOW - ShuffleTuning.COOLDOWN_MS - 3 * ShuffleTuning.FRESH_RAMP_MS;
      expect(freshness(played, NOW)).assertEqual(ShuffleTuning.FRESH_MAX);

      // Clock moved backwards: elapsed clamped to 0 -> cooldown floor.
      played.lastPlayedAt = NOW + 60000;
      expect(freshness(played, NOW)).assertEqual(ShuffleTuning.COOLDOWN_WEIGHT);
    });

    it('applyPlayedOnlyRefreshesLastPlayedAt', 0, () => {
      const state = new ShuffleTasteState();
      applySkip(state, 'k', NOW - 100);
      const beforePoints = state.entries['k'].skipPoints;
      applyPlayed(state, 'k', NOW);
      expect(state.entries['k'].lastPlayedAt).assertEqual(NOW);
      expect(state.entries['k'].skipPoints).assertEqual(beforePoints);
      applyPlayed(state, '', NOW);
      expect(Object.keys(state.entries).length).assertEqual(1);
    });

    it('skipPointsAccumulateDecayAndCap', 0, () => {
      const state = new ShuffleTasteState();
      applySkip(state, 'k', NOW);
      expect(state.entries['k'].skipPoints).assertEqual(ShuffleTuning.SKIP_ADD);
      applySkip(state, 'k', NOW);
      expect(state.entries['k'].skipPoints).assertEqual(2);
      for (let i = 0; i < 10; i++) {
        applySkip(state, 'k', NOW);
      }
      expect(state.entries['k'].skipPoints).assertEqual(ShuffleTuning.SKIP_CAP);

      // Half-life 7 days, quarter at 14 days.
      const half = decayedSkip(2, NOW, NOW + ShuffleTuning.SKIP_HALF_LIFE_MS);
      expect(Math.abs(half - 1) < 1e-9).assertTrue();
      const quarter = decayedSkip(4, NOW, NOW + 2 * ShuffleTuning.SKIP_HALF_LIFE_MS);
      expect(Math.abs(quarter - 1) < 1e-9).assertTrue();

      // Clock rollback does not amplify points.
      expect(decayedSkip(3, NOW + 10000, NOW)).assertEqual(3);
      expect(decayedSkip(0, NOW, NOW + DAY)).assertEqual(0);

      // Decay folded in on later skip.
      applySkip(state, 'k', NOW + 100);
      const folded = state.entries['k'].skipPoints;
      expect(folded <= ShuffleTuning.SKIP_CAP).assertTrue();
    });

    it('benchThresholdAndRecoveryAfterDecay', 0, () => {
      const state = new ShuffleTasteState();
      applySkip(state, 'k', NOW);
      expect(isBenched(state.entries['k'], NOW)).assertFalse();
      applySkip(state, 'k', NOW);
      expect(isBenched(state.entries['k'], NOW)).assertTrue();
      expect(isBenched(state.entries['k'], NOW + ShuffleTuning.SKIP_HALF_LIFE_MS)).assertFalse();
      expect(isBenched(undefined, NOW)).assertFalse();
    });

    it('weightMonotonicWithSkipAndFloored', 0, () => {
      const state = new ShuffleTasteState();
      const base = weightFor(state.entries['k'], NOW);
      applySkip(state, 'k', NOW);
      const w1 = weightFor(state.entries['k'], NOW);
      applySkip(state, 'k', NOW);
      const w2 = weightFor(state.entries['k'], NOW);
      expect(base > w1 && w1 > w2).assertTrue();

      const low = new ShuffleTasteEntry();
      low.lastPlayedAt = NOW - 1000;
      low.skipPoints = 100;
      low.skipUpdatedAt = NOW;
      expect(weightFor(low, NOW)).assertEqual(ShuffleTuning.MIN_WEIGHT);
      expect(effectiveSkip(undefined, NOW)).assertEqual(0);
    });

    it('quickSkipThresholdAndOriginTruthTable', 0, () => {
      expect(quickSkipThresholdMs(0)).assertEqual(30000);
      expect(isQuickSkip(29999, 0)).assertTrue();
      expect(isQuickSkip(30000, 0)).assertFalse();

      expect(quickSkipThresholdMs(60000)).assertEqual(15000);
      expect(isQuickSkip(14999, 60000)).assertTrue();
      expect(isQuickSkip(15000, 60000)).assertFalse();

      expect(quickSkipThresholdMs(200000)).assertEqual(30000);
      expect(quickSkipThresholdMs(120000)).assertEqual(30000);

      expect(shouldRecordSkip(true, true, 1000, 200000)).assertTrue();
      expect(shouldRecordSkip(false, true, 1000, 200000)).assertFalse();
      expect(shouldRecordSkip(true, false, 1000, 200000)).assertFalse();
      expect(shouldRecordSkip(true, true, 45000, 200000)).assertFalse();
    });

    it('departureOutcomeNeverCountsUnstartedTrackAsPlayed', 0, () => {
      // Second skip while the previous track is still fading out: the selected
      // track has not started, so stale 90s progress cannot count as played.
      expect(resolveDepartureTasteOutcome(true, true, 90000, 200000, false))
        .assertEqual(DepartureTasteOutcome.NONE);
      expect(resolveDepartureTasteOutcome(true, true, 0, 0, false))
        .assertEqual(DepartureTasteOutcome.NONE);
      expect(resolveDepartureTasteOutcome(false, true, 90000, 200000, false))
        .assertEqual(DepartureTasteOutcome.NONE);
      expect(resolveDepartureTasteOutcome(true, true, 90000, 200000, true))
        .assertEqual(DepartureTasteOutcome.PLAYED);
      expect(resolveDepartureTasteOutcome(true, true, 5000, 200000, true))
        .assertEqual(DepartureTasteOutcome.SKIP);
      expect(resolveDepartureTasteOutcome(true, false, 5000, 200000, true))
        .assertEqual(DepartureTasteOutcome.NONE);
      expect(resolveDepartureTasteOutcome(false, true, 90000, 200000, true))
        .assertEqual(DepartureTasteOutcome.PLAYED);
    });

    it('biliDisplayPlaceholderDoesNotBlockUploaderSpacing', 0, () => {
      const song = new SongItem(1, 'video', 'UP', 'Bilibili', 0);
      expect(albumKey(song)).assertEqual('bilibili');
      song.platform = MusicPlatform.BILIBILI;
      expect(albumKey(song)).assertEqual('');
      song.album = 'Real album';
      expect(albumKey(song)).assertEqual('real album');
      song.albumId = 12;
      expect(albumKey(song)).assertEqual('#12');
    });

    it('artistAndAlbumGroupKeysNormalize', 0, () => {
      const s1 = new SongItem(1, 't', '  Alpha / Beta  ', ' Alb ', 0);
      expect(primaryArtistKey(s1)).assertEqual('alpha');
      expect(albumKey(s1)).assertEqual('alb');

      const s2 = new SongItem(2, 't', 'B & A, C', 'X', 42);
      expect(primaryArtistKey(s2)).assertEqual('b');
      expect(albumKey(s2)).assertEqual('#42');

      const s3 = new SongItem(3, 't', '', ' ', 0);
      expect(primaryArtistKey(s3)).assertEqual('');
      expect(albumKey(s3)).assertEqual('');

      s3.customArtist = 'Custom、Other';
      expect(primaryArtistKey(s3)).assertEqual('custom');
    });

    it('parseAndSerializeTasteStateDropsBadEntriesOnly', 0, () => {
      const state = new ShuffleTasteState();
      applyPlayed(state, 'good', NOW - 5000);
      applySkip(state, 'good', NOW - 1000);
      const json = serializeTasteState(state);
      const back = parseTasteState(json);
      expect(back !== null).assertTrue();
      expect(back!.entries['good'].lastPlayedAt).assertEqual(NOW - 5000);
      expect(back!.entries['good'].skipPoints).assertEqual(1);

      const mixed = '{"version":1,"entries":{' +
        '"ok":{"lastPlayedAt":100,"skipPoints":2,"skipUpdatedAt":50},' +
        '"negTime":{"lastPlayedAt":-5,"skipPoints":0,"skipUpdatedAt":0},' +
        '"badType":{"lastPlayedAt":"soon","skipPoints":0,"skipUpdatedAt":0},' +
        '"notObj":123,"":{"lastPlayedAt":10}}}';
      const parsed = parseTasteState(mixed);
      expect(parsed !== null).assertTrue();
      expect(Object.keys(parsed!.entries).length).assertEqual(1);
      expect(parsed!.entries['ok'].skipPoints).assertEqual(2);

      const noEntries = parseTasteState('{"version":1}');
      expect(noEntries !== null).assertTrue();
      expect(Object.keys(noEntries!.entries).length).assertEqual(0);

      expect(parseTasteState('not json')).assertNull();
      expect(parseTasteState('null')).assertNull();
      expect(parseTasteState('[1,2]')).assertNull();
    });

    it('pruneRemovesExpiredEntriesAndCapsCount', 0, () => {
      const state = new ShuffleTasteState();
      const oldPlayed = new ShuffleTasteEntry();
      oldPlayed.lastPlayedAt = NOW - ShuffleTuning.PROFILE_RETENTION_MS - 10000;
      state.entries['old'] = oldPlayed;

      const recent = new ShuffleTasteEntry();
      recent.lastPlayedAt = NOW - 10000;
      state.entries['recent'] = recent;

      const benched = new ShuffleTasteEntry();
      benched.lastPlayedAt = 0;
      benched.skipPoints = 4;
      benched.skipUpdatedAt = NOW - 1000;
      state.entries['benched'] = benched;

      const pruned = pruneTasteState(state, NOW);
      expect(pruned.entries['old'] === undefined).assertTrue();
      expect(pruned.entries['recent'] !== undefined).assertTrue();
      expect(pruned.entries['benched'] !== undefined).assertTrue();

      const huge = new ShuffleTasteState();
      const cap = ShuffleTuning.PROFILE_MAX_ENTRIES;
      for (let i = 0; i < cap + 5; i++) {
        const e = new ShuffleTasteEntry();
        e.lastPlayedAt = NOW - (cap + 5 - i); // smallest i = oldest
        huge.entries[`k${i}`] = e;
      }
      const capped = pruneTasteState(huge, NOW);
      expect(Object.keys(capped.entries).length).assertEqual(cap);
      expect(capped.entries['k0'] === undefined).assertTrue();
      expect(capped.entries[`k${cap + 4}`] !== undefined).assertTrue();
    });
  });
}
