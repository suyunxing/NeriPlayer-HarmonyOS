// SPDX-License-Identifier: GPL-3.0

import { describe, expect, it } from '@ohos/hypium';
import { CAST_LIMIT, CastBody, CastRoute, castRoute } from '../../../main/ets/player/cast/CastSourcePolicy';

export default function castSourceTest(): void {
  describe('CastSource', () => {
    const now = 1700000000000;
    const free = 2 * CAST_LIMIT;

    it('routesByFinalCdnIncludingFallback', 0, () => {
      expect(castRoute('https://m7.music.126.net/x.mp3', now, false)).assertEqual(CastRoute.DIRECT);
      expect(castRoute('https://x.bilivideo.cn/a.m4s?deadline=1700000900', now, true)).assertEqual(CastRoute.CACHE);
      expect(castRoute('https://r1.googlevideo.com/v?expire=1700000900', now, true)).assertEqual(CastRoute.DIRECT);
    });

    it('refreshesStaleOpaqueAndMalformedCurrentUrls', 0, () => {
      expect(castRoute('https://m7.music.126.net/x.mp3', now, true)).assertEqual(CastRoute.REJECT);
      expect(castRoute('https://x.bilivideo.com/a?deadline=1700000089', now, true)).assertEqual(CastRoute.REJECT);
      expect(castRoute('https://r.googlevideo.com/v?expire=bad', now, true)).assertEqual(CastRoute.REJECT);
      expect(castRoute('https://r.googlevideo.com/v?expire=1', now, false)).assertEqual(CastRoute.REJECT);
    });

    it('neverForwardsPrivateOrUntrustedSources', 0, () => {
      for (const url of ['file:///x', 'fd://19', 'http://127.0.0.1:1234/ytm-stream', 'http://[::1]/audio',
        'https://192.168.1.10/a', 'https://x.bilivideo.com.example.org/a', 'http://x.bilivideo.cn/a',
        'https://user@x.music.126.net/a', 'https://x.music.126.net/a?token=private']) {
        expect(castRoute(url, now, false)).assertEqual(CastRoute.REJECT);
      }
    });

    it('requiresFinalCodeLengthAndMatchingDiskSize', 0, () => {
      const body = new CastBody();
      expect(body.headers('audio/mp4; codecs=mp4a', 128, '', free)).assertTrue();
      expect(body.accept(64)).assertTrue();
      expect(body.percent()).assertEqual(50);
      expect(body.complete(200, 64)).assertFalse();
      expect(body.accept(64)).assertTrue();
      expect(body.percent()).assertEqual(99);
      expect(body.complete(0, 128)).assertFalse();
      expect(body.complete(403, 128)).assertFalse();
      expect(body.complete(206, 128)).assertFalse();
      expect(body.complete(200, 127)).assertFalse();
      expect(body.complete(200, 128)).assertTrue();
    });

    it('rejectsMissingLengthInvalidMimeAndInsufficientSpace', 0, () => {
      expect(new CastBody().headers('audio/mp4', -1, '', free)).assertFalse();
      expect(new CastBody().headers('text/html', 128, '', free)).assertFalse();
      expect(new CastBody().headers('application/json', 128, '', free)).assertFalse();
      expect(new CastBody().headers('audio/mp4', 128, '', 128)).assertFalse();
      expect(new CastBody().headers('audio/mp4', CAST_LIMIT + 1, '', free)).assertFalse();
    });

    it('enforcesReceivedChunkBudgetBeforeWriting', 0, () => {
      const body = new CastBody();
      expect(body.accept(1)).assertFalse();
      expect(body.headers('application/octet-stream', CAST_LIMIT, '', free)).assertTrue();
      expect(body.accept(CAST_LIMIT - 1)).assertTrue();
      expect(body.accept(2)).assertFalse();
      expect(body.complete(200, CAST_LIMIT)).assertFalse();
    });

    it('acceptsOnlyFullAndConsistentRanges', 0, () => {
      for (const range of ['bytes 1-127/128', 'bytes 0-63/128', 'bytes 0-127/*', 'bytes 0-126/127']) {
        expect(new CastBody().headers('video/mp4', 128, range, free)).assertFalse();
      }
      const body = new CastBody();
      expect(body.headers('video/mp4', 128, 'bytes 0-127/128', free)).assertTrue();
      expect(body.accept(128)).assertTrue();
      expect(body.complete(200, 128)).assertFalse();
      expect(body.complete(206, 128)).assertTrue();
    });
  });
}
