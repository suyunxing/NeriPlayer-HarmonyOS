// SPDX-License-Identifier: GPL-3.0

import { describe, expect, it } from '@ohos/hypium';
import { SystemCastPolicy } from '../../../main/ets/player/cast/SystemCastPolicy';

export default function systemCastTest(): void {
  describe('SystemCastPolicy', () => {
    it('filterRequiresBothSongAndEligibility', 0, () => {
      expect(SystemCastPolicy.filter(false, true)).assertEqual(0);
      expect(SystemCastPolicy.filter(true, false)).assertEqual(0);
      expect(SystemCastPolicy.filter(true, true)).assertEqual(6);
    });

    it('acceptsCombinedProtocolsButNotLocalOrAudioOnly', 0, () => {
      expect(SystemCastPolicy.supports()).assertFalse();
      expect(SystemCastPolicy.supports(0)).assertFalse();
      expect(SystemCastPolicy.supports(8)).assertFalse();
      expect(SystemCastPolicy.supports(2)).assertTrue();
      expect(SystemCastPolicy.supports(4)).assertTrue();
      expect(SystemCastPolicy.supports(8 | 2 | 4)).assertTrue();
    });

    it('allowsOpaqueIdsButNotPathsOrQueryStrings', 0, () => {
      expect(SystemCastPolicy.id('np-cast-12')).assertEqual('np-cast-12');
      expect(SystemCastPolicy.id('file:///data/test.mp3')).assertEqual('');
      expect(SystemCastPolicy.id('42?token=private')).assertEqual('');
    });

    it('rejectsCredentialsAndLocalUris', 0, () => {
      expect(SystemCastPolicy.publicUri('https://example.com/song.mp3')).assertTrue();
      expect(SystemCastPolicy.publicUri('https://user:pass@example.com/song.mp3')).assertFalse();
      expect(SystemCastPolicy.publicUri('https://example.com/song?access_token=value')).assertFalse();
      expect(SystemCastPolicy.publicUri('file:///data/test.mp3')).assertFalse();
    });

    it('omitsMalformedOrSensitiveLyricsAndMetadata', 0, () => {
      expect(SystemCastPolicy.lyric('not LRC')).assertEqual('');
      expect(SystemCastPolicy.lyric('[00:01.000]https://example.com')).assertEqual('');
      expect(SystemCastPolicy.lyric('[00:01.000]Cookie: private')).assertEqual('');
      expect(SystemCastPolicy.text('/storage/Users/test.mp3')).assertEqual('');
      expect(SystemCastPolicy.text('歌手 A/B')).assertEqual('歌手 A/B');
    });

    it('limitsWholeLrcByUtf8BytesWithoutSplittingCharacters', 0, () => {
      const prefix = '[00:00.000]';
      const line = prefix + '歌'.repeat(13648) + '🎵'; // 11 + 40944 + 4 bytes
      expect(SystemCastPolicy.lyric(line).length).assertEqual(line.length);
      expect(SystemCastPolicy.lyric(line + '1')).assertEqual('');
      expect(SystemCastPolicy.lyric(prefix + '歌'.repeat(14000))).assertEqual('');
    });
  });
}
