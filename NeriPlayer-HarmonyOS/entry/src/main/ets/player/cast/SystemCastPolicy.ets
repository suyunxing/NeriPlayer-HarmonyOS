// SPDX-License-Identifier: GPL-3.0

// API 26 avSession.ProtocolType. Keep policy tests independent of the Kit / previewer mocks.
export class SystemCastPolicy {
  static readonly protocols: number = 2 | 4; // TYPE_CAST_PLUS_STREAM | TYPE_DLNA

  static supports(protocols: number = 0): boolean {
    return (protocols & SystemCastPolicy.protocols) !== 0;
  }

  static filter(hasSong: boolean, allowed: boolean): number {
    return hasSong && allowed ? SystemCastPolicy.protocols : 0;
  }

  static id(value: string): string {
    return /^[A-Za-z0-9_.:-]{1,128}$/.test(value) ? value : '';
  }

  static text(value: string): string {
    // Never export URLs, file locations or credential-bearing metadata to a receiver.
    if (/(:\/\/|\\|^\/|\/data\/|\/storage\/|\b(?:authorization|cookie|token|password|signature|access_token)\s*[:=]|\bbearer\s+|\x00)/i.test(value)) {
      return '';
    }
    return value;
  }

  static lyric(value: string): string {
    if (value.length >= 40960 || !/^\[\d+:\d{2}(?:[.:]\d{1,3})?\]/.test(value) || !SystemCastPolicy.text(value)) {
      return '';
    }
    // AVMediaDescription.lyricContent must be strictly smaller than 40960 UTF-8 bytes.
    let bytes: number = 0;
    for (let i = 0; i < value.length; i++) {
      const code = value.charCodeAt(i);
      if (code >= 0xD800 && code <= 0xDBFF) {
        i++;
        if (i >= value.length || value.charCodeAt(i) < 0xDC00 || value.charCodeAt(i) > 0xDFFF) {
          return '';
        }
        bytes += 4;
      } else if (code >= 0xDC00 && code <= 0xDFFF) {
        return '';
      } else {
        bytes += code < 128 ? 1 : (code < 2048 ? 2 : 3);
      }
      if (bytes >= 40960) {
        return '';
      }
    }
    return value;
  }

  static publicUri(uri: string): boolean {
    return /^https?:\/\/[a-z0-9.-]+(?::\d+)?(?:\/[^\s\\#]*)?$/i.test(uri) &&
      !/(?:authorization|cookie|access_token|token|password|api_key|credential|sessionid|bearer)(?:=|%3d|:)/i.test(uri);
  }
}
