// SPDX-License-Identifier: GPL-3.0

import { describe, expect, it } from '@ohos/hypium';
import { BusinessError } from '@kit.BasicServicesKit';
import {
  CAST_LIMIT, CastBody, CastReason, CastRoute, castRoute, CastSourceError, CastStage
} from '../../../main/ets/player/cast/CastSourcePolicy';

export default function castSourceTest(): void {
  describe('CastSource', () => {
    const now = 1700000000000;
    const free = 2 * CAST_LIMIT;

    it('retainsOnlyStructuredFailureAcrossCacheAndResolve', 0, () => {
      const raw = new Error('https://example.org/private?token=x Cookie: secret /data/private') as BusinessError;
      raw.code = 2300028;
      const request = CastSourceError.from(raw, CastStage.REQUEST, CastReason.TRANSPORT);
      const result = CastSourceError.from(request, CastStage.RESOLVE, CastReason.UNAVAILABLE);
      expect(result.message).assertEqual('cast source unavailable');
      expect(result.diagnostic()).assertEqual('Cast source failed stage=cache_request reason=transport code=2300028');
      expect(new CastSourceError(CastStage.RESOLVE, CastReason.UNSUPPORTED).diagnostic())
        .assertEqual('Cast source failed stage=resolve reason=unsupported');
    });

    it('dropsInvalidStatusAndBusinessCodes', 0, () => {
      for (const value of [0, -1, 403.5, Number.NaN, Number.POSITIVE_INFINITY, 2147483648]) {
        expect(new CastSourceError(CastStage.STORAGE, CastReason.WRITE, value).code).assertEqual(0);
      }
      for (const status of [99, 600, 2300028, Number.NaN, 404.5]) {
        expect(new CastSourceError(CastStage.RESPONSE, CastReason.STATUS, status).diagnostic())
          .assertEqual('Cast source failed stage=response reason=status');
      }
    });

    it('distinguishesStorageFailuresFromRejectedResponses', 0, () => {
      const full = new CastBody();
      expect(full.headers('audio/mp4', 128, '', 128)).assertFalse();
      expect(full.failure?.diagnostic()).assertEqual('Cast source failed stage=storage reason=space');
      const bad = new CastBody();
      expect(bad.headers('text/html; private', 128, '', free)).assertFalse();
      expect(bad.failure?.diagnostic()).assertEqual('Cast source failed stage=response reason=headers');
      const body = new CastBody();
      expect(body.headers('audio/mp4', 128, '', free)).assertTrue();
      expect(body.complete(403, 0)).assertFalse();
      expect(body.failure?.diagnostic()).assertEqual('Cast source failed stage=response reason=status code=403');
      expect(body.complete(200, 0)).assertFalse();
      expect(body.failure?.stage).assertEqual(CastStage.RESPONSE);
      expect(body.accept(128)).assertTrue();
      expect(body.complete(200, 127)).assertFalse();
      expect(body.failure?.stage).assertEqual(CastStage.STORAGE);
    });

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
