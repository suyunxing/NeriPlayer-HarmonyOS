// SPDX-License-Identifier: GPL-3.0

import { describe, it, expect } from '@ohos/hypium';
import { DailyTrackStats, PlaybackStatsRepository, StatsRoot } from '../../../main/ets/data/PlaybackStatsRepository';
import { annualId, annualYears, buildAnnualReport } from '../../../main/ets/data/annual/AnnualReportBuilder';
import { annualDuration } from '../../../main/ets/data/annual/AnnualReport';
import { chapterAlbums } from '../../../main/ets/view/annual/AnnualArtwork';
import { annualChapters, chapterSongs, chapterTrack, initialYear, replaySongs } from '../../../main/ets/view/annual/AnnualStory';
import { SongItem } from '../../../main/ets/model/SongItem';
import { SyncPlaybackCounterShard } from '../../../main/ets/sync/SyncModels';

function row(ms: number, count: number = 0): DailyTrackStats {
  const value = new DailyTrackStats();
  value.listenMs = ms;
  value.playCount = count;
  return value;
}

export default function annualReportTest(): void {
  const now = new Date(2024, 11, 31, 20);
  const empty = new Map<string, SongItem>();
  describe('AnnualReportBuilder', () => {
    it('usesCivilYearNotLifetimeOrRollingWindow', 0, () => {
      const root = new StatsRoot();
      root.tracks['a'] = row(99999, 300);
      root.daily['2023-12-31'] = { 'a': row(10) };
      root.daily['2024-01-01'] = { 'a': row(20) };
      root.daily['2024-12-31'] = { 'b': row(30) };
      root.daily['2025-01-01'] = { 'a': row(40) };
      expect(buildAnnualReport(root, empty, 2024, now)!.metrics.listenMs).assertEqual(50);
      expect(buildAnnualReport(root, empty, 2024, new Date(2024, 0, 1))!.metrics.listenMs).assertEqual(20);
      expect(annualYears(root, now).join(',')).assertEqual('2024,2023');
      expect(buildAnnualReport(root, empty, 2025, now) === null).assertTrue();
    });
    it('rejectsMalformedAndFutureDaysValidatesMetricsSeparately', 0, () => {
      const root = new StatsRoot();
      for (const day of ['2024-2-01', '2024-02-30', '2024-00-15', '2024-01-00', '2024-03-01']) {
        root.daily[day] = { 'x': row(99, 99) };
      }
      root.daily['2024-02-28'] = { 'a': row(Infinity, -1) };
      root.daily['2024-02-29'] = { 'a': row(7, NaN), 'b': row(-3, 4) };
      const result = buildAnnualReport(root, empty, 2024, new Date(2024, 1, 29))!;
      expect(result.metrics.activeDays).assertEqual(1);
      expect(result.metrics.listenMs).assertEqual(7);
      expect(result.metrics.playCount).assertEqual(4);
      expect(result.metrics.trackCount).assertEqual(2);
    });
    it('malformedRowsDoNotDiscardTheWholeSnapshot', 0, () => {
      const root = PlaybackStatsRepository.parseJson('{"daily":{"2024-01-01":null,"2024-02-01":{"a":null,"b":1500}}}')!;
      expect(buildAnnualReport(root, empty, 2024, now)!.metrics.listenMs).assertEqual(1500);
    });
    it('calendarStreaksLeapDayDstAndEarlierTie', 0, () => {
      const root = new StatsRoot();
      for (const day of ['03-11', '03-10', '03-09', '02-28', '03-01', '02-29']) {
        root.daily[`2024-${day}`] = { 'a': row(50, 1) };
      }
      const result = buildAnnualReport(root, empty, 2024, now)!;
      expect(result.highlights.streakDays).assertEqual(3);
      expect(result.highlights.streakStart).assertEqual('2024-02-28');
      expect(result.highlights.streakEnd).assertEqual('2024-03-01');
      expect(result.highlights.peakDay).assertEqual('2024-02-28');
      expect(result.months[2].listenMs).assertEqual(200);
    });
    it('legacyDurationAndPauseDoNotInventPlays', 0, () => {
      const root = PlaybackStatsRepository.parseJson('{"daily":{"2024-01-01":{"b":999,"a":1}}}')!;
      const result = buildAnnualReport(root, empty, 2024, now)!;
      expect(result.topTracks[0].id).assertEqual(annualId('b'));
      expect(result.metrics.playCount).assertEqual(0);
      expect(result.coverage.partial).assertTrue();
      expect(annualDuration(result.metrics.listenMs)).assertEqual('不到 1 分钟');
      expect(annualDuration(60000)).assertEqual('1 分钟');
    });
    it('neverDoubleCountsShardsOrRoundsIndividualRows', 0, () => {
      const root = new StatsRoot();
      const a = row(30100, 3);
      a.counterShards = [new SyncPlaybackCounterShard('one', 0, 30100, 3)];
      root.daily['2024-03-12'] = { 'a': a, 'b': row(29900) };
      const result = buildAnnualReport(root, empty, 2024, now)!;
      expect(result.metrics.playCount).assertEqual(3);
      expect(result.metrics.listenMs).assertEqual(60000);
      expect(annualDuration(result.metrics.listenMs)).assertEqual('1 分钟');
    });
    it('countsThe101stBeforeRanking', 0, () => {
      const root = new StatsRoot();
      const rows: Record<string, DailyTrackStats> = {};
      for (let i = 0; i < 100; i++) {
        rows[`s${i}`] = row(1, 2);
      }
      rows['last'] = row(300000, 1);
      root.daily['2024-01-01'] = rows;
      const result = buildAnnualReport(root, empty, 2024, now)!;
      expect(result.topTracks.length).assertEqual(10);
      expect(result.metrics.trackCount).assertEqual(101);
      expect(result.metrics.listenMs).assertEqual(300100);
      expect(result.highlights.track!.id).assertEqual(annualId('last'));
    });
    it('retentionBoundaryIsPartialAndTracksAreNotLifetimeFallback', 0, () => {
      const root = new StatsRoot();
      const rows: Record<string, DailyTrackStats> = {};
      for (let i = 0; i < 8000; i++) {
        rows[`s${i}`] = row(1, 1);
      }
      root.daily['2024-01-01'] = rows;
      root.daily['2024-01-02'] = { 'z': row(2, 1) };
      root.daily = PlaybackStatsRepository.trimDailyBuckets(root.daily);
      const result = buildAnnualReport(root, empty, 2024, now)!;
      expect(result.metrics.trackCount).assertEqual(8000);
      expect(result.metrics.listenMs).assertEqual(8001);
      expect(result.coverage.partial).assertTrue();
      root.daily = {};
      root.tracks['a'] = row(9999);
      expect(buildAnnualReport(root, empty, 2024, now) === null).assertTrue();
    });
    it('retainsMissingChampionAndDistinctSourcesWithoutLeakingPaths', 0, () => {
      const root = new StatsRoot();
      const index = new Map<string, SongItem>();
      index.set('b', new SongItem(2, '同名', ' A / B '));
      index.set('c', new SongItem(3, '同名', 'A / B'));
      index.set('d', new SongItem(4, 'file:///private/music', '/private/account'));
      root.daily['2024-02-01'] = { 'c': row(30, 2), 'b': row(30, 2), 'a||/private/1': row(10, 3), 'd': row(4) };
      const report = buildAnnualReport(root, index, 2024, now)!;
      expect(report.topTracks[0].title).assertEqual('');
      expect(report.topTracks[1].id).assertEqual(annualId('b'));
      expect(report.metrics.trackCount).assertEqual(4);
      expect(report.topArtists.length).assertEqual(1);
      expect(report.topArtists[0].listenMs).assertEqual(60);
      expect(JSON.stringify(report).includes('private')).assertFalse();
    });
  });
  describe('AnnualStory', () => {
    it('matchesSleevesByMonthSeasonPeakAndArtistWithoutPromotingMissingArt', 0, () => {
      const root = new StatsRoot();
      root.daily['2024-02-01'] = { 'a': row(100, 1) };
      root.daily['2024-03-01'] = { 'b': row(50, 3) };
      root.daily['2024-04-01'] = { 'c': row(80, 2) };
      root.daily['2024-05-01'] = { 'd': row(10, 1) };
      const index = new Map<string, SongItem>();
      index.set('a', new SongItem(1, 'A', 'One'));
      index.set('b', new SongItem(2, 'B', 'Two'));
      index.set('c', new SongItem(3, 'C', 'One'));
      const report = buildAnnualReport(root, index, 2024, now)!;
      const art = new Map<string, string>();
      art.set(annualId('a'), 'A');
      art.set(annualId('b'), 'B');
      art.set(annualId('c'), 'C');
      art.set(annualId('d'), 'B');
      expect(chapterAlbums(report, art, 'cover', 0, 0).join()).assertEqual('B,C,A');
      expect(chapterAlbums(report, art, 'seasons', 0, 0).join()).assertEqual('C,B');
      expect(chapterAlbums(report, art, 'seasons', 3, 0).join()).assertEqual('A');
      expect(chapterAlbums(report, art, 'months', 0, 2).join()).assertEqual('B');
      expect(chapterAlbums(report, art, 'artist', 0, 0).join()).assertEqual('A,C');
      expect(chapterAlbums(report, art, 'peak', 0, 0).join()).assertEqual('A');
      expect(chapterAlbums(report, art, 'streak', 0, 0).length).assertEqual(0);
      art.delete(annualId('b'));
      expect(chapterAlbums(report, art, 'track', 0, 0).length).assertEqual(0);
      expect(chapterAlbums(report, art, 'months', 0, 2).length).assertEqual(0);
    });
    it('omitsUnsupportedChaptersAndSelectsJanuaryDefault', 0, () => {
      const root = new StatsRoot();
      root.daily['2024-02-01'] = { 'a': row(0, 5) };
      const report = buildAnnualReport(root, empty, 2024, now)!;
      expect(annualChapters(report).join(',')).assertEqual('cover,total,track,ticket');
      expect(initialYear([2024, 2023], new Date(2024, 0, 2))).assertEqual(2023);
      expect(initialYear([2024, 2023], now)).assertEqual(2024);
      expect(replaySongs(report, empty).length).assertEqual(0);
    });
    it('choosesTimeLeadersAndSkipsUnmappedSongsWithoutChangingRanks', 0, () => {
      const root = new StatsRoot();
      root.daily['2024-02-01'] = { 'a': row(20, 9), 'b': row(30, 2) };
      root.daily['2024-03-01'] = { 'c': row(80, 1) };
      const report = buildAnnualReport(root, empty, 2024, now)!;
      const mapped = new Map<string, SongItem>();
      mapped.set(annualId('b'), new SongItem(2));
      mapped.set(annualId('c'), new SongItem(3));
      expect(annualChapters(report).includes('months')).assertTrue();
      expect(annualChapters(report).join(',')).assertEqual('cover,total,seasons,months,peak,track,keyword,ticket');
      expect(chapterTrack(report, 'seasons', 3)!.id).assertEqual(annualId('b'));
      expect(chapterSongs(report, 'seasons', mapped, 0)[0].id).assertEqual(3);
      expect(chapterSongs(report, 'seasons', mapped, 2).length).assertEqual(0);
      expect(chapterSongs(report, 'months', mapped, 1)[0].id).assertEqual(2);
      expect(chapterTrack(report, 'months')!.id).assertEqual(annualId('c'));
      expect(chapterSongs(report, 'total', mapped)[0].id).assertEqual(2);
      expect(chapterSongs(report, 'ticket', mapped)[0].id).assertEqual(3);
      expect(replaySongs(report, mapped).length).assertEqual(2);
      expect(report.topTracks[0].id).assertEqual(annualId('a'));
    });
  });
}
