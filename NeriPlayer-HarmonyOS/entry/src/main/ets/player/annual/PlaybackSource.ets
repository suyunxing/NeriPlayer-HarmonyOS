// SPDX-License-Identifier: GPL-3.0

import { SongItem } from '../../model/SongItem';
import { LocalDirectoryScanner } from '../../data/LocalDirectoryScanner';
import { SettingsRepository } from '../../data/SettingsRepository';
import { BiliCookieRepository } from '../../data/auth/BiliCookieRepository';
import { buildBiliCookieHeader } from '../../data/auth/BiliAuth';
import { trustedListenTogetherStreamUrl } from '../../listentogether/mapping/ListenTogetherStreamUrlPolicy';
import { ListenTogetherChannels } from '../../listentogether/protocol/ListenTogetherChannels';
import { streamHeadersFor } from '../../network/StreamHeaders';

/** Shared source policy only. The caller retains exclusive ownership of its FD. */
export async function openLocalSong(song: SongItem, open: (uri: string) => boolean): Promise<boolean> {
  const paths: string[] = [];
  if (song.localFilePath.length > 0) {
    paths.push(song.localFilePath);
  }
  if (song.mediaUri.length > 0 && song.mediaUri !== song.localFilePath) {
    paths.push(song.mediaUri);
  }
  if (paths.length === 0 || paths.some(open)) {
    return paths.length > 0;
  }
  const uri = SettingsRepository.getString(SettingsRepository.KEY_LOCAL_SCAN_DIRECTORY_URI, '');
  return uri.length > 0 && await LocalDirectoryScanner.ensureReadPermission(uri) && paths.some(open);
}

/** Never supply login headers outside the trusted HTTPS CDN hosts. */
export function playbackHeaders(url: string): Record<string, string> {
  if (trustedListenTogetherStreamUrl(ListenTogetherChannels.BILIBILI, url) === null) {
    return {};
  }
  const cookie = url.startsWith('https://') && BiliCookieRepository.isLoggedIn()
    ? buildBiliCookieHeader(BiliCookieRepository.getCookies()) : '';
  return streamHeadersFor(url, cookie);
}
