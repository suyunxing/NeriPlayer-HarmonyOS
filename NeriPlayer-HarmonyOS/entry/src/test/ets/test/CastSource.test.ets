// SPDX-License-Identifier: GPL-3.0

import { describe, expect, it } from '@ohos/hypium';
import { BusinessError } from '@kit.BasicServicesKit';
import {
  HttpStreamDownloader, StreamDownloadHeaders, StreamEvents, StrictStreamOptions
} from '../../../main/ets/network/HttpStreamDownloader';
import {
  CAST_LIMIT, CastBody, CastReason, CastRoute, castRoute, CastSourceError, CastStage, preferDlnaMp3, usableDlnaMp3
} from '../../../main/ets/player/cast/CastSourcePolicy';

// Drive the same event handlers as NetworkKit, without a socket or a cache file.
async function rejectedHtml(status: Promise<number>, endFirst: boolean, cancel: boolean = false,
  deadlineMs: number = 5000): Promise<string> {
  const body = new CastBody();
  let chunks = 0;
  let progress = 0;
  let destroyed = 0;
  let abort: () => void = (): void => { throw new Error('abort not bound'); };
  const result = HttpStreamDownloader.receive({
    onHeaders: (metadata: StreamDownloadHeaders): void => {
      if (!body.headers(metadata.contentType, metadata.contentLength, metadata.contentRange, 2 * CAST_LIMIT)) {
        throw new Error('invalid cast response');
      }
    },
    onData: (): boolean => {
      chunks++;
      return false;
    },
    onProgress: (): void => { progress++; }
  }, (events: StreamEvents): Promise<number> => {
    const headers: Record<string, string> = { 'Content-Type': 'text/html; private', 'Content-Length': '8' };
    events.headersReceive(headers);
    events.dataReceive(new ArrayBuffer(8));
    events.dataReceiveProgress({ receiveSize: 8, totalSize: 8 });
    if (endFirst) {
      events.dataEnd();
    }
    return status;
  }, (): void => { destroyed++; }, {
    deadlineMs: deadlineMs,
    bindAbort: (stop: () => void): void => { abort = stop; }
  });
  expect(destroyed).assertEqual(0);
  if (cancel) {
    abort();
  }
  try {
    await result;
  } catch (error) {
    expect(destroyed).assertEqual(1);
    expect(chunks).assertEqual(0);
    expect(progress).assertEqual(0);
    expect(body.failure?.reason).assertEqual(CastReason.HEADERS);
    if (cancel) {
      return (error as Error).message;
    }
    return body.streamFailure(error as Error).diagnostic();
  }
  throw new Error('HTML response accepted');
}

export default function castSourceTest(): void {
  describe('CastSource', () => {
    const now = 1700000000000;
    const free = 2 * CAST_LIMIT;

    it('prefersLateHttpStatusToHtmlEvenAfterDataEnd', 0, async () => {
      expect(await rejectedHtml(Promise.resolve(403), true))
        .assertEqual('Cast source failed stage=response reason=status code=403');
      expect(await rejectedHtml(Promise.resolve(429), false))
        .assertEqual('Cast source failed stage=response reason=status code=429');
    });

    it('reportsRejectedHeadersOnlyForSuccessfulHttpStatus', 0, async () => {
      for (const code of [200, 206]) {
        expect(await rejectedHtml(Promise.resolve(code), code === 200))
          .assertEqual('Cast source failed stage=response reason=headers');
      }
      const failure = new Error('private response') as BusinessError;
      failure.code = 2300028;
      expect(await rejectedHtml(Promise.reject(failure), true))
        .assertEqual('Cast source failed stage=cache_request reason=transport code=2300028');
    });

    it('keepsAbortAndDeadlineActiveWhileWaitingForStatus', 0, async () => {
      const pending = new Promise<number>(() => {});
      expect(await rejectedHtml(pending, true, true)).assertEqual('aborted');
      expect(await rejectedHtml(pending, false, false, 0))
        .assertEqual('Cast source failed stage=cache_request reason=timeout');
    });

    it('waitsForStatusAfterDataEndOnlyForStrictStreams', 0, async () => {
      const start = (events: StreamEvents): Promise<number> => {
        events.dataEnd();
        return Promise.resolve(206);
      };
      const strict: StrictStreamOptions = { deadlineMs: 5000, bindAbort: (): void => {} };
      for (const mode of [true, false]) {
        const code = await HttpStreamDownloader.receive({
          onHeaders: (): void => {},
          onData: (): boolean => true
        }, start, (): void => {}, mode ? strict : undefined);
        expect(code).assertEqual(mode ? 206 : 0);
      }
    });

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

    it('onlyDlnaOnlyNeteaseNeedsCompatibilityLookup', 0, () => {
      const aac = 'https://m7.music.126.net/jdyyaac/song.m4a?expires=1700000900';
      expect(preferDlnaMp3(4, 42, aac, now)).assertTrue();
      expect(preferDlnaMp3(4, 42, '', now)).assertTrue();
      expect(preferDlnaMp3(4, 42, 'https://m7.music.126.net/song.mp3?expires=1700000900', now)).assertFalse();
      expect(preferDlnaMp3(4, 42, 'https://x.bilivideo.cn/a.m4s?deadline=1700000900', now)).assertFalse();
      expect(preferDlnaMp3(4, Number.NaN, aac, now)).assertFalse();
      for (const protocols of [0, 2, 6]) {
        expect(preferDlnaMp3(protocols, 42, aac, now)).assertFalse();
      }
    });

    it('dlnaMp3MustPassBothSourceAndReceiverPolicies', 0, () => {
      expect(usableDlnaMp3('https://m7.music.126.net/jdymusic/song.mp3?x=1', now)).assertTrue();
      for (const url of ['', 'https://m7.music.126.net/song.aac?x=.mp3', 'https://other.example/song.mp3',
        'https://r.googlevideo.com/song.mp3', 'https://m7.music.126.net/song.mp3?expires=1',
        'https://m7.music.126.net/song.mp3?password=x', 'https://m7.music.126.net/song.mp3?music_u=x']) {
        expect(usableDlnaMp3(url, now)).assertFalse();
      }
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
