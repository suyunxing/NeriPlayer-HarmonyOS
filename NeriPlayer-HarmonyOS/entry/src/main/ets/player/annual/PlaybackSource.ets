// SPDX-License-Identifier: GPL-3.0

import { BiliCookieRepository } from '../../data/auth/BiliCookieRepository';
import { buildBiliCookieHeader } from '../../data/auth/BiliAuth';
import { trustedListenTogetherStreamUrl } from '../../listentogether/mapping/ListenTogetherStreamUrlPolicy';
import { ListenTogetherChannels } from '../../listentogether/protocol/ListenTogetherChannels';
import { streamHeadersFor } from '../../network/StreamHeaders';

/** Never supply login headers outside the trusted HTTPS CDN hosts. */
export function playbackHeaders(url: string): Record<string, string> {
  if (trustedListenTogetherStreamUrl(ListenTogetherChannels.BILIBILI, url) === null) {
    return {};
  }
  const cookie = url.startsWith('https://') && BiliCookieRepository.isLoggedIn()
    ? buildBiliCookieHeader(BiliCookieRepository.getCookies()) : '';
  return streamHeadersFor(url, cookie);
}
