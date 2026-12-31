// SPDX-License-Identifier: GPL-3.0

import { trustedListenTogetherStreamUrl } from '../../listentogether/mapping/ListenTogetherStreamUrlPolicy';
import { ListenTogetherChannels } from '../../listentogether/protocol/ListenTogetherChannels';
import { streamHeadersFor } from '../../network/StreamHeaders';

export const CAST_LIMIT: number = 128 * 1024 * 1024;
const FREE_RESERVE: number = 16 * 1024 * 1024;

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

/** Validate an entire identity-encoded object, never a segment, playlist or error page. */
export class CastBody {
  private expected: number = 0;
  private ranged: boolean = false;
  private received: number = 0;

  headers(type: string, length: number, range: string, free: number): boolean {
    const mime = type.split(';')[0].trim().toLowerCase();
    if (this.expected !== 0 || !/^(audio\/(mpeg|mp4|aac|flac|ogg|webm|x-m4a)|video\/mp4|application\/octet-stream)$/.test(mime)) {
      return false;
    }
    if (range.length > 0) {
      const match = /^bytes 0-(\d+)\/(\d+)$/i.exec(range.trim());
      if (match === null || Number(match[1]) + 1 !== Number(match[2]) ||
        (length !== -1 && length !== Number(match[2]))) {
        return false;
      }
      length = Number(match[2]);
      this.ranged = true;
    }
    if (!Number.isSafeInteger(length) || length <= 0 || length > CAST_LIMIT || !(free >= length + FREE_RESERVE)) {
      return false;
    }
    this.expected = length;
    return true;
  }

  accept(bytes: number): boolean {
    if (bytes < 0 || this.received + bytes > this.expected || this.received + bytes > CAST_LIMIT) {
      return false;
    }
    this.received += bytes;
    return true;
  }

  percent(): number {
    return this.expected > 0 ? Math.min(99, Math.floor(this.received * 100 / this.expected)) : 0;
  }

  complete(code: number, size: number): boolean {
    return code === (this.ranged ? 206 : 200) && this.expected > 0 && this.received === this.expected && size === this.expected;
  }
}
