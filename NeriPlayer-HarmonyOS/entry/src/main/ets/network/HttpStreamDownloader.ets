// SPDX-License-Identifier: GPL-3.0
// Ported from the Android upstream project NeriPlayer (github.com/cwuom/NeriPlayer).

import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Logger } from '../app/Logger';
import { HttpClient } from './HttpClient';

export class StreamDownloadHeaders {
  responseCode: number = 0;
  contentLength: number = -1;
  contentType: string = '';
  contentRange: string = '';
  etag: string = '';
  lastModified: string = '';
  contentRangeStart: number = -1;
  acceptRanges: boolean = false;
}

export enum StrictStreamFailure {
  STATUS,
  TIMEOUT,
  TRANSPORT
}

/** Only numeric metadata crosses the strict transport boundary. */
export class StrictStreamError extends Error {
  readonly kind: StrictStreamFailure;
  readonly code: number;

  constructor(kind: StrictStreamFailure, code: number = 0) {
    super('stream failed');
    this.kind = kind;
    const valid = kind === StrictStreamFailure.STATUS ? code >= 100 && code <= 599 : code > 0 && code <= 2147483647;
    this.code = Number.isInteger(code) && valid ? code : 0;
  }
}

/** Opt-in for whole-file consumers. Legacy resume/probe semantics stay unchanged. */
export interface StrictStreamOptions {
  deadlineMs: number;
  bindAbort: (abort: () => void) => void;
}

export interface StreamDownloadCallbacks {
  /** Called once with the parsed response headers. */
  onHeaders: (headers: StreamDownloadHeaders) => void;
  /**
   * Called for every body chunk in order. Return false to abort the
   * transfer (e.g. cancelled download); the promise then rejects with a
   * 'aborted' error.
   */
  onData: (chunk: ArrayBuffer, receivedBytes: number) => boolean;
  /** Optional progress hook with totals reported by the stack. */
  onProgress?: (received: number, total: number) => void;
}

/** NetworkKit emits these events independently of the HTTP status promise. */
export interface StreamEvents {
  headersReceive: (headers: Object) => void;
  dataReceive: (chunk: ArrayBuffer) => void;
  dataReceiveProgress: (info: http.DataReceiveProgressInfo) => void;
  dataEnd: () => void;
}

/**
 * Streaming HTTP download over requestInStream, supporting Range/If-Range
 * resume requests (mirroring the Android OkHttp-based transfer core).
 */
export class HttpStreamDownloader {
  /**
   * Downloads url to the callbacks. rangeStart >= 0 sends
   * `Range: bytes=<rangeStart>-` plus `If-Range` when a validator exists.
   * extraHeaders override the default User-Agent (e.g. Bilibili CDN
   * Referer/Cookie). Resolves with the final response code after dataEnd;
   * rejects on transport errors or when onData aborts.
   */
  static download(
    url: string,
    rangeStart: number,
    validator: string,
    callbacks: StreamDownloadCallbacks,
    timeoutMs: number = 30000,
    extraHeaders: Record<string, string> = {},
    strict?: StrictStreamOptions
  ): Promise<number> {
    const header: Record<string, string> = {
      'User-Agent': HttpClient.DEFAULT_UA
    };
    for (const key of Object.keys(extraHeaders)) {
      header[key] = extraHeaders[key];
    }
    if (rangeStart >= 0) {
      header['Range'] = `bytes=${rangeStart}-`;
      if (validator.length > 0) {
        header['If-Range'] = validator;
      }
    }
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.GET,
      header: header,
      connectTimeout: timeoutMs,
      readTimeout: timeoutMs,
      usingProxy: HttpClient.usingProxyValue()
    };
    if (strict !== undefined) {
      options.maxRedirects = 0;
      options.usingCache = false;
    }
    const request = http.createHttp();
    return HttpStreamDownloader.receive(callbacks, (events: StreamEvents): Promise<number> => {
      request.on('headersReceive', events.headersReceive);
      request.on('dataReceive', events.dataReceive);
      request.on('dataReceiveProgress', events.dataReceiveProgress);
      request.on('dataEnd', events.dataEnd);
      return request.requestInStream(url, options);
    }, (): void => request.destroy(), strict);
  }

  static receive(callbacks: StreamDownloadCallbacks, start: (events: StreamEvents) => Promise<number>,
    destroy: () => void, strict?: StrictStreamOptions): Promise<number> {
    return new Promise<number>((resolve, reject) => {
      let received = 0;
      let ended = false;
      let rejectedHeaders = false;
      let timer = -1;
      let settled = false;
      // Latest response code known from the requestInStream promise. dataEnd
      // may fire before that promise settles, in which case the
      // legacy callers get 0. Strict callers must wait for both events.
      let responseCode = 0;
      const finish = (fn: () => void): void => {
        if (settled) {
          return;
        }
        settled = true;
        if (timer !== -1) {
          clearTimeout(timer);
        }
        try {
          destroy();
        } catch (error) {
          // A failed destroy must not prevent settlement or propagate out of cancel().
        }
        fn();
      };
      const headersReceive = (rawHeader: Object): void => {
        if (settled || rejectedHeaders) {
          return;
        }
        const header = rawHeader as Record<string, string>;
        if (strict !== undefined) {
          const fields: Record<string, string> = {};
          for (const key of Object.keys(header)) {
            fields[key.toLowerCase()] = header[key];
          }
          const metadata = new StreamDownloadHeaders();
          metadata.contentType = String(fields['content-type'] ?? '');
          metadata.contentRange = String(fields['content-range'] ?? '');
          const length = fields['content-length'];
          if (length !== undefined) {
            metadata.contentLength = /^\d+$/.test(String(length)) ? Number(length) : 0;
          }
          try {
            callbacks.onHeaders(metadata);
          } catch (error) {
            // An HTML error page can arrive before its 403/429. Drop the body,
            // but keep the request alive for the status under the original deadline.
            rejectedHeaders = true;
            if (responseCode !== 0) {
              finish(() => reject(new Error('invalid stream headers')));
            }
          }
          return;
        }
        const parsed = new StreamDownloadHeaders();
        parsed.etag = header['etag'] ?? '';
        parsed.lastModified = header['last-modified'] ?? '';
        parsed.acceptRanges = (header['accept-ranges'] ?? '').indexOf('bytes') >= 0;
        const lengthRaw = header['content-length'];
        if (lengthRaw !== undefined && lengthRaw.length > 0) {
          parsed.contentLength = Number(lengthRaw);
        }
        const rangeRaw = header['content-range'];
        if (rangeRaw !== undefined) {
          const start = rangeRaw.indexOf(' ');
          const dash = rangeRaw.indexOf('-');
          if (start >= 0 && dash > start) {
            const startValue = Number(rangeRaw.substring(start + 1, dash));
            parsed.contentRangeStart = Number.isNaN(startValue) ? -1 : startValue;
          }
        }
        callbacks.onHeaders(parsed);
      };
      const dataReceive = (chunk: ArrayBuffer): void => {
        if (settled || rejectedHeaders) {
          return;
        }
        received += chunk.byteLength;
        if (!callbacks.onData(chunk, received)) {
          finish(() => reject(new Error('aborted')));
          return;
        }
      };
      const dataReceiveProgress = (info: http.DataReceiveProgressInfo): void => {
        if (!settled && !rejectedHeaders && callbacks.onProgress !== undefined) {
          callbacks.onProgress(info.receiveSize, info.totalSize);
        }
      };
      const dataEnd = (): void => {
        ended = true;
        if (strict === undefined || responseCode !== 0) {
          finish(() => resolve(responseCode));
        }
      };
      if (strict !== undefined) {
        timer = setTimeout(() => finish(() => reject(new StrictStreamError(StrictStreamFailure.TIMEOUT))),
          strict.deadlineMs);
        strict.bindAbort(() => finish(() => reject(new Error('aborted'))));
      }
      try {
        if (settled) {
          return;
        }
        start({ headersReceive, dataReceive, dataReceiveProgress, dataEnd }).then((code: number) => {
          if (settled) {
            return;
          }
          responseCode = code;
          if (strict !== undefined) {
            if (code !== 200 && code !== 206) {
              finish(() => reject(new StrictStreamError(StrictStreamFailure.STATUS, code)));
            } else if (rejectedHeaders) {
              finish(() => reject(new Error('invalid stream headers')));
            } else if (ended) {
              finish(() => resolve(code));
            }
            return;
          }
          if (code >= 200 && code < 300) {
            // dataEnd normally settles the promise with the recorded code;
            // this timeout only guards stacks that skip dataEnd.
            setTimeout(() => finish(() => resolve(code)), 1000);
            return;
          }
          finish(() => resolve(code));
        }).catch((error: BusinessError) => {
          if (strict !== undefined) {
            finish(() => reject(new StrictStreamError(StrictStreamFailure.TRANSPORT, error?.code)));
          } else {
            finish(() => reject(new Error(`HTTP stream failed: code=${error.code} message=${error.message}`)));
          }
        });
      } catch (error) {
        if (strict !== undefined) {
          const failure = new StrictStreamError(StrictStreamFailure.TRANSPORT, (error as BusinessError)?.code);
          finish(() => reject(failure));
        } else {
          finish(() => reject(new Error('stream setup failed')));
        }
      }
    });
  }

  /** Convenience probe: one-chunk ranged GET to inspect resume support. */
  static async probeRangeSupport(url: string): Promise<StreamDownloadHeaders> {
    const headers = new StreamDownloadHeaders();
    await HttpStreamDownloader.download(url, 0, '', {
      onHeaders: (parsed: StreamDownloadHeaders) => {
        headers.contentLength = parsed.contentLength;
        headers.etag = parsed.etag;
        headers.lastModified = parsed.lastModified;
        headers.acceptRanges = parsed.acceptRanges;
        headers.contentRangeStart = parsed.contentRangeStart;
      },
      onData: (chunk: ArrayBuffer) => {
        // Abort after the first chunk: only the headers matter here.
        return chunk.byteLength < 0;
      }
    }).catch((error: Error) => {
      Logger.debug(`probeRangeSupport ended: ${error.message}`);
    });
    return headers;
  }
}
