// SPDX-License-Identifier: GPL-3.0

import { describe, it, expect } from '@ohos/hypium';
import { AnnualMonth, AnnualReport, AnnualTrack } from '../../../main/ets/data/annual/AnnualReport';
import { annualKeyword, annualReason, annualSeasons, AnnualSeason } from '../../../main/ets/view/annual/AnnualInsights';

function month(numberOfMonth: number, ms: number, count: number = 0): AnnualMonth {
  const row = new AnnualMonth();
  row.month = numberOfMonth;
  row.listenMs = ms;
  row.playCount = count;
  if (ms > 0) {
    row.track = new AnnualTrack();
    row.track.title = `${numberOfMonth}月`;
  }
  return row;
}

function percents(report: AnnualReport): string {
  return annualSeasons(report).map((item: AnnualSeason): number => item.percent).join(',');
}

export default function annualInsightsTest(): void {
  describe('AnnualInsights', () => {
    it('emptyReportHasNoPeakOrInventedShare', 0, () => {
      const report = new AnnualReport();
      report.months = [month(1, 0)];
      expect(percents(report)).assertEqual('0,0,0,0');
      for (const item of annualSeasons(report)) {
        expect(item.month).assertEqual(0);
        expect(item.track === null).assertTrue();
      }
      expect(annualKeyword(report)).assertEqual('留白');
    });
    it('groupsAllMonthsAndKeepsOnlyThePeakMonthTrack', 0, () => {
      const report = new AnnualReport();
      for (let i = 1; i <= 12; i++) {
        report.months.push(month(i, i, 13 - i));
      }
      const before = JSON.stringify(report);
      const seasons = annualSeasons(report);
      expect(seasons.map((item: AnnualSeason): string => item.name).join('')).assertEqual('春夏秋冬');
      expect(seasons.map((item: AnnualSeason): number => item.listenMs).join(',')).assertEqual('12,21,30,15');
      expect(seasons.map((item: AnnualSeason): number => item.playCount).join(',')).assertEqual('27,18,9,24');
      expect(seasons.map((item: AnnualSeason): number => item.month).join(',')).assertEqual('5,8,11,12');
      expect(seasons[3].track?.title).assertEqual('12月');
      expect(percents(report)).assertEqual('15,27,39,19');
      expect(JSON.stringify(report)).assertEqual(before);
    });
    it('countOnlySeasonGetsAMonthButNoTimeShare', 0, () => {
      const report = new AnnualReport();
      report.months = [month(3, 0, 90), month(4, 1), month(5, 1), month(6, 0, 2), month(8, 0, 3)];
      const seasons = annualSeasons(report);
      expect(percents(report)).assertEqual('100,0,0,0');
      expect(seasons[0].month).assertEqual(4);
      expect(seasons[1].month).assertEqual(8);
      expect(seasons[1].track === null).assertTrue();
    });
    it('usesCountsAndBreaksEqualRemaindersInSeasonOrder', 0, () => {
      const report = new AnnualReport();
      report.months = [month(1, 0, 1), month(3, 0, 1), month(9, 0, 1)];
      expect(percents(report)).assertEqual('34,0,33,33');
    });
    it('singleSampleDoesNotImplyPreferenceOrFullCoverage', 0, () => {
      const report = new AnnualReport();
      report.coverage.partial = true;
      report.metrics.activeDays = 1;
      report.metrics.trackCount = 1;
      report.metrics.playCount = 1;
      const track = new AnnualTrack();
      track.playCount = 1;
      report.topTracks = [track];
      expect(annualKeyword(report)).assertEqual('序曲');
      expect(annualReason(report)).assertEqual('目前有 1 天的听歌记录，收录了 1 首歌。');
    });
    it('requiresRepeatedPlaysAndAtLeastHalfOfRecordedPlays', 0, () => {
      const report = new AnnualReport();
      report.metrics.activeDays = 2;
      report.metrics.trackCount = 3;
      const track = new AnnualTrack();
      report.topTracks = [track];
      track.playCount = 2;
      report.metrics.playCount = 4;
      expect(annualKeyword(report)).assertEqual('回响');
      track.playCount = 3;
      report.metrics.playCount = 7;
      expect(annualKeyword(report)).assertEqual('回响');
      report.metrics.playCount = 6;
      expect(annualKeyword(report)).assertEqual('重逢');
      expect(annualReason(report)).assertEqual('记录的 6 次播放里，有 3 次是同一首歌。');
    });
    it('usesActiveMonthsNotGapsAndPrioritizesAWeekLongStreak', 0, () => {
      const report = new AnnualReport();
      report.coverage.partial = true;
      report.metrics.trackCount = 50;
      report.metrics.activeDays = 12;
      report.months = [month(1, 1), month(3, 1), month(5, 0), month(7, 1), month(9, 1), month(11, 1)];
      expect(annualKeyword(report)).assertEqual('远游');
      report.months.push(month(12, 0, 1));
      report.highlights.streakDays = 6;
      expect(annualKeyword(report)).assertEqual('常伴');
      expect(annualReason(report)).assertEqual('6 个月里，共有 12 天留下了听歌记录。');
      report.highlights.streakDays = 7;
      expect(annualKeyword(report)).assertEqual('长跑');
      expect(annualReason(report)).assertEqual('最长的一段，连续 7 天都有听歌记录。');
    });
  });
}
