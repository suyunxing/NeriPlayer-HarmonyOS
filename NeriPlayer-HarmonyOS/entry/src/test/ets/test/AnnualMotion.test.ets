// SPDX-License-Identifier: GPL-3.0

import { describe, expect, it } from '@ohos/hypium';
import { annualCursor, pageOffset, pageOpacity, pageScale, sleeveShift } from '../../../main/ets/view/annual/AnnualMotion';
import { annualCoverUrl, colourSubject } from '../../../main/ets/view/annual/AnnualArtwork';
import { AnnualReport, AnnualMonth, AnnualTrack } from '../../../main/ets/data/annual/AnnualReport';

export default function annualMotionTest(): void {
  describe('AnnualMotion', () => {
    it('bothVisibleItemsReportTheSameCursorInEitherDirection', 0, () => {
      expect(annualCursor(2, -0.35, 10, 2)).assertEqual(2.35);
      expect(annualCursor(3, 0.65, 10, 3)).assertEqual(2.35);
      expect(annualCursor(1, 0.63, 10, 1)).assertEqual(0.37);
    });
    it('cancelAndOverscrollDoNotLeakBetweenPages', 0, () => {
      let current = 1;
      for (const pos of [-0.2, -0.44, -0.07, 0]) {
        current = annualCursor(1, pos, 4, current);
      }
      expect(current).assertEqual(1);
      expect(annualCursor(0, 0.2, 4, 0)).assertEqual(0);
      expect(annualCursor(3, -0.6, 4, 3)).assertEqual(3);
      expect(annualCursor(7, NaN, 4, 2)).assertEqual(2);
      expect(annualCursor(2, -Infinity, 4, 1)).assertEqual(1);
    });
    it('reducingMotionKeepsFinalGeometryEvenDuringSwipe', 0, () => {
      const still = pageOffset(1, 1.75, false);
      expect(still).assertEqual(0);
      expect(pageScale(still)).assertEqual(1);
      expect(pageOpacity(still)).assertEqual(1);
      expect(sleeveShift(still, 0)).assertEqual(0);
    });
    it('usesOneThumbnailForTheDisplayAndSeedWithoutChangingQueries', 0, () => {
      const url = 'https://p1.music.126.net/album.jpg';
      expect(annualCoverUrl(url)).assertEqual(`${url}?param=640y640`);
      expect(annualCoverUrl(`${url}?param=384y384`)).assertEqual(`${url}?param=384y384`);
      expect(annualCoverUrl(`${url}?v=5`)).assertEqual(`${url}?v=5`);
      expect(annualCoverUrl('file:///art.jpg')).assertEqual('file:///art.jpg');
    });
    it('foregroundTravelsFurtherAndReversesWithFinger', 0, () => {
      expect(sleeveShift(-0.5, 0)).assertEqual(-15);
      expect(sleeveShift(0.5, 0) > sleeveShift(0.5, 3)).assertTrue();
      expect(pageOffset(9, 0.5, true)).assertEqual(1);
      expect(pageOffset(0, 1.5, true)).assertEqual(-1);
      expect(pageOpacity(0.5) < pageOpacity(0)).assertTrue();
    });
    it('usesSelectedPeriodAndNeverColoursAStreakFromTheChampion', 0, () => {
      const report = new AnnualReport();
      const covers = new Map<string, string>();
      for (let m = 1; m <= 12; m++) {
        const row = new AnnualMonth();
        row.month = m;
        row.listenMs = m;
        const track = new AnnualTrack();
        track.id = `t${m}`;
        covers.set(track.id, `art${m}`);
        row.track = track;
        report.months.push(row);
        report.topTracks.push(track);
      }
      expect(colourSubject(report, covers, 'months', 1, 3)).assertEqual('art4');
      expect(colourSubject(report, covers, 'seasons', 1, 3)).assertEqual('art8');
      expect(colourSubject(report, covers, 'streak', 0, 0)).assertEqual('');
      covers.delete('t1');
      expect(colourSubject(report, covers, 'track', 0, 0)).assertEqual('');
      expect(colourSubject(report, covers, 'cover', 0, 0)).assertEqual('art2');
    });
  });
}
