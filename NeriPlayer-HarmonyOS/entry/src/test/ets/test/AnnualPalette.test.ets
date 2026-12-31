// SPDX-License-Identifier: GPL-3.0

import { describe, it, expect } from '@ohos/hypium';
import { AnnualPalette, coverPalette, paletteFor, transitionPalette } from '../../../main/ets/view/annual/AnnualPalette';
import { ColorScience } from '../../../main/ets/view/theme/ColorScience';

function checkContrast(palette: AnnualPalette): void {
  for (const surface of [palette.paper, palette.tint]) {
    for (const text of [palette.ink, palette.soft, palette.mark]) {
      expect(ColorScience.contrastRatio(surface, text) >= 4.5).assertTrue();
    }
  }
}

export default function annualPaletteTest(): void {
  describe('AnnualPalette', () => {
    it('missingOrMalformedSeedPreservesChapterAndSeason', 0, () => {
      const original = paletteFor('seasons', 3);
      expect(coverPalette('seasons', 3, null) === original).assertTrue();
      for (const bad of ['', 'F03B28', '#f03', '#00112233', '#7G8800']) {
        expect(coverPalette('seasons', 3, bad) === original).assertTrue();
      }
    });

    it('coverChangesPaperInkAndControlsWithoutLosingSeason', 0, () => {
      const red = coverPalette('seasons', 0, '#ff2400');
      const blue = coverPalette('seasons', 0, '#0030FF');
      expect(red.paper !== blue.paper && red.tint !== blue.tint).assertTrue();
      expect(red.ink !== blue.ink && red.soft !== blue.soft && red.mark !== blue.mark).assertTrue();
      expect(red.paper !== coverPalette('seasons', 2, '#ff2400').paper).assertTrue();
      expect(coverPalette('track', 0, '#FFFFFF').paper !== coverPalette('track', 0, '#000000').paper).assertTrue();
    });

    it('neutralAndSaturatedCoversKeepContrastAndChapterPolarity', 0, () => {
      for (const seed of ['#000000', '#FFFFFF', '#7E7F80', '#FF0000', '#00FF00', '#0000FF', '#FFFF00', '#00FFFF']) {
        for (const kind of ['cover', 'total', 'streak', 'months', 'peak', 'track', 'artist', 'keyword']) {
          const colors = coverPalette(kind, 0, seed);
          expect(ColorScience.relativeLuminance(colors.paper) > 0.5)
            .assertEqual(ColorScience.relativeLuminance(paletteFor(kind, 0).paper) > 0.5);
          checkContrast(colors);
        }
      }
    });

    it('pageTurnPreservesEndpointsAndContinuousPaperInBothDirections', 0, () => {
      const light = coverPalette('cover', 0, '#FA2200');
      const dark = coverPalette('peak', 0, '#22CCFF');
      expect(transitionPalette(light, dark, 0) === light).assertTrue();
      expect(transitionPalette(light, dark, 1) === dark).assertTrue();
      expect(transitionPalette(light, dark, -0.1) === light).assertTrue();
      expect(transitionPalette(light, dark, 1.1) === dark).assertTrue();
      let last = ColorScience.relativeLuminance(light.paper);
      for (let step = 1; step <= 100; step++) {
        const frame = transitionPalette(light, dark, step / 100);
        const level = ColorScience.relativeLuminance(frame.paper);
        expect(level < last && last - level < 0.03).assertTrue();
        last = level;
        checkContrast(frame);
        checkContrast(transitionPalette(dark, light, step / 100));
      }
    });

    it('samePolarityAndStockToCoverTransitionsStayReadable', 0, () => {
      const target = coverPalette('artist', 0, '#FF00FF');
      for (const progress of [0.1, 0.25, 0.5, 0.75, 0.9]) {
        checkContrast(transitionPalette(paletteFor('peak', 0), target, progress));
        checkContrast(transitionPalette(paletteFor('total', 0), target, progress));
        checkContrast(transitionPalette(paletteFor('streak', 0), paletteFor('months', 0), progress));
      }
    });
  });
}
