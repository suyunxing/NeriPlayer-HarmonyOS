// SPDX-License-Identifier: GPL-3.0

import { BusinessError } from '@kit.BasicServicesKit';
import { trustedListenTogetherStreamUrl } from '../../listentogether/mapping/ListenTogetherStreamUrlPolicy';
import { ListenTogetherChannels } from '../../listentogether/protocol/ListenTogetherChannels';
import { StrictStreamError, StrictStreamFailure } from '../../network/HttpStreamDownloader';
import { streamHeadersFor } from '../../network/StreamHeaders';
import { SystemCastPolicy } from './SystemCastPolicy';

export const CAST_LIMIT: number = 128 * 1024 * 1024;
const FREE_RESERVE: number = 16 * 1024 * 1024;

export enum CastStage {
  LOCAL = 'local',
  RESOLVE = 'resolve',
  REQUEST = 'cache_request',
  STORAGE = 'storage',
  RESPONSE = 'response'
}

export enum CastReason {
  UNAVAILABLE = 'unavailable',
  UNSUPPORTED = 'unsupported',
  TRANSPORT = 'transport',
  TIMEOUT = 'timeout',
  STATUS = 'status',
  HEADERS = 'headers',
  SIZE = 'size',
  AUDIO = 'audio',
  SPACE = 'space',
  WRITE = 'write',
  INTERRUPTED = 'interrupted'
}

/** Never keep the original exception, response text or request metadata. */
export class CastSourceError extends Error {
  readonly stage: CastStage;
  readonly reason: CastReason;
  readonly code: number;

  constructor(stage: CastStage, reason: CastReason, code: number = 0) {
    super('cast source unavailable');
    this.stage = stage;
    this.reason = reason;
    const valid = reason === CastReason.STATUS ? code >= 100 && code <= 599 : code > 0 && code <= 2147483647;
    this.code = Number.isInteger(code) && valid ? code : 0;
  }

  static from(error: Error | CastSourceError, stage: CastStage, reason: CastReason): CastSourceError {
    if (error instanceof CastSourceError) {
      return new CastSourceError(error.stage, error.reason, error.code);
    }
    return new CastSourceError(stage, reason, (error as BusinessError)?.code);
  }

  diagnostic(): string {
    const suffix = this.code === 0 ? '' : ` code=${this.code}`;
    return `Cast source failed stage=${this.stage} reason=${this.reason}${suffix}`;
  }
}

export enum CastRoute {
  REJECT,
  DIRECT,
  CACHE
}

/** Only reuse URLs with a verifiable remaining lifetime; opaque links need a fresh resolve. */
export function castRoute(url: string, nowMs: number, reuse: boolean): CastRoute {
  if (!/^https?:\/\/[a-z0-9.-]+(:[0-9]{1,5})?\/[^\s#\\]+$/i.test(url)) {
    return CastRoute.REJECT;
  }
  let expiring = false;
  const query = url.indexOf('?');
  if (query >= 0) {
    for (const param of url.substring(query + 1).split('&')) {
      const key = param.split('=')[0].toLowerCase();
      if (key === 'deadline' || key === 'expire' || key === 'expires') {
        const value = param.substring(key.length + 1);
        if (!/^\d+$/.test(value) || Number(value) * 1000 <= nowMs + 90000) {
          return CastRoute.REJECT;
        }
        expiring = true;
      }
    }
  }
  if (reuse && !expiring) {
    return CastRoute.REJECT;
  }
  // Resolve by final CDN, not song.platform: a NetEase fallback can be Bilibili.
  // Keep credentials local, never send them to look-alike hosts or over plaintext.
  if (trustedListenTogetherStreamUrl(ListenTogetherChannels.BILIBILI, url) !== null &&
    Object.keys(streamHeadersFor(url, '')).length > 0) {
    return url.startsWith('https://') ? CastRoute.CACHE : CastRoute.REJECT;
  }
  if (trustedListenTogetherStreamUrl(ListenTogetherChannels.NETEASE, url) === null &&
    trustedListenTogetherStreamUrl(ListenTogetherChannels.YOUTUBE_MUSIC, url) === null) {
    return CastRoute.REJECT;
  }
  if (/[?&](token|access_token|authorization|cookie|session|sessdata|music_u)=/i.test(url)) {
    return CastRoute.REJECT;
  }
  return CastRoute.DIRECT;
}

/** A capabilities mask is not a negotiated protocol. Leave dual-mode receivers alone. */
export function preferDlnaMp3(protocols: number, id: number, current: string, nowMs: number): boolean {
  if (protocols !== 4 || !Number.isSafeInteger(id) || id <= 0) { // TYPE_DLNA only
    return false;
  }
  if (current.length === 0) {
    return true;
  }
  // Do not replace a Bilibili fallback just because the queue entry is NetEase.
  return trustedListenTogetherStreamUrl(ListenTogetherChannels.NETEASE, current) !== null &&
    (!/\.mp3$/i.test(current.split('?')[0]) || castRoute(current, nowMs, true) !== CastRoute.DIRECT);
}

export function usableDlnaMp3(url: string, nowMs: number): boolean {
  return /\.mp3$/i.test(url.split('?')[0]) && SystemCastPolicy.publicUri(url) &&
    trustedListenTogetherStreamUrl(ListenTogetherChannels.NETEASE, url) !== null &&
    castRoute(url, nowMs, false) === CastRoute.DIRECT;
}

/** Validate an entire identity-encoded object, never a segment, playlist or error page. */
export class CastBody {
  private expected: number = 0;
  private ranged: boolean = false;
  private received: number = 0;
  failure: CastSourceError | null = null;

  private reject(stage: CastStage, reason: CastReason, code: number = 0): boolean {
    this.failure = new CastSourceError(stage, reason, code);
    return false;
  }

  headers(type: string, length: number, range: string, free: number): boolean {
    const mime = type.split(';')[0].trim().toLowerCase();
    if (this.expected !== 0 || !/^(audio\/(mpeg|mp4|aac|flac|ogg|webm|x-m4a)|video\/mp4|application\/octet-stream)$/.test(mime)) {
      return this.reject(CastStage.RESPONSE, CastReason.HEADERS);
    }
    if (range.length > 0) {
      const match = /^bytes 0-(\d+)\/(\d+)$/i.exec(range.trim());
      if (match === null || Number(match[1]) + 1 !== Number(match[2]) ||
        (length !== -1 && length !== Number(match[2]))) {
        return this.reject(CastStage.RESPONSE, CastReason.HEADERS);
      }
      length = Number(match[2]);
      this.ranged = true;
    }
    if (!Number.isSafeInteger(length) || length <= 0 || length > CAST_LIMIT) {
      return this.reject(CastStage.RESPONSE, CastReason.SIZE);
    }
    if (!(free >= length + FREE_RESERVE)) {
      return this.reject(CastStage.STORAGE, CastReason.SPACE);
    }
    this.expected = length;
    return true;
  }

  streamFailure(error: Error): CastSourceError {
    // Rejected headers are provisional until the transport supplies its final status.
    if (error instanceof StrictStreamError) {
      if (error.kind === StrictStreamFailure.STATUS) {
        return new CastSourceError(CastStage.RESPONSE, CastReason.STATUS, error.code);
      }
      if (error.kind === StrictStreamFailure.TIMEOUT) {
        return new CastSourceError(CastStage.REQUEST, CastReason.TIMEOUT);
      }
      return new CastSourceError(CastStage.REQUEST, CastReason.TRANSPORT, error.code);
    }
    return this.failure ?? CastSourceError.from(error, CastStage.REQUEST, CastReason.TRANSPORT);
  }

  accept(bytes: number): boolean {
    if (bytes < 0 || this.received + bytes > this.expected || this.received + bytes > CAST_LIMIT) {
      return this.reject(CastStage.RESPONSE, CastReason.SIZE);
    }
    this.received += bytes;
    return true;
  }

  percent(): number {
    return this.expected > 0 ? Math.min(99, Math.floor(this.received * 100 / this.expected)) : 0;
  }

  complete(code: number, size: number): boolean {
    if (code !== (this.ranged ? 206 : 200)) {
      return this.reject(CastStage.RESPONSE, CastReason.STATUS, code);
    }
    if (this.expected <= 0 || this.received !== this.expected) {
      return this.reject(CastStage.RESPONSE, CastReason.SIZE);
    }
    if (size !== this.expected) {
      return this.reject(CastStage.STORAGE, CastReason.SIZE);
    }
    this.failure = null;
    return true;
  }
}
