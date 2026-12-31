// SPDX-License-Identifier: GPL-3.0

import { HistoryRepository } from './HistoryRepository';
import { LocalPlaylistRepository } from './LocalPlaylistRepository';
import { DownloadStorage } from '../download/DownloadStorage';
import { SongItem } from '../model/SongItem';
import { stableKeyOf } from '../model/SongIdentity';

export async function buildSongIndex(): Promise<Map<string, SongItem>> {
  const index = new Map<string, SongItem>();
  for (const playlist of await LocalPlaylistRepository.loadAll()) {
    for (const song of playlist.songs) {
      index.set(stableKeyOf(song), song);
    }
  }
  for (const song of await HistoryRepository.getRecent()) {
    index.set(stableKeyOf(song), song);
  }
  for (const entry of await DownloadStorage.getCatalog()) {
    if (entry.songJson.length > 0) {
      try {
        const song = SongItem.fromJson(entry.songJson);
        index.set(stableKeyOf(song), song);
      } catch (_error) {
        // Corrupt snapshot rows simply miss their display metadata.
      }
    }
  }
  return index;
}
