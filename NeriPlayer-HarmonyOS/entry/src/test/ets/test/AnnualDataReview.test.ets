// SPDX-License-Identifier: GPL-3.0

import { describe, expect, it, MockKit } from '@ohos/hypium';
import { AppPreferences } from '../../../main/ets/data/AppPreferences';
import { HistoryRepository } from '../../../main/ets/data/HistoryRepository';
import { LocalDirectoryScanner } from '../../../main/ets/data/LocalDirectoryScanner';
import { LocalMediaScanner } from '../../../main/ets/data/LocalMediaScanner';
import { LocalPlaylistRepository } from '../../../main/ets/data/LocalPlaylistRepository';
import { PlaybackStatsRepository, StatsRoot, TrackStats } from '../../../main/ets/data/PlaybackStatsRepository';
import { buildSongIndex } from '../../../main/ets/data/StatsSongIndex';
import { DownloadedSongEntry, DownloadStorage } from '../../../main/ets/download/DownloadStorage';
import { MusicPlatform } from '../../../main/ets/model/MusicPlatform';
import { Playlist } from '../../../main/ets/model/Playlist';
import { stableKeyOf } from '../../../main/ets/model/SongIdentity';
import { SongItem } from '../../../main/ets/model/SongItem';

function localSong(file: string, name: string): SongItem {
  return new SongItem(0, name, '', '', 0, 0, '', `file:///${file}.wav`, MusicPlatform.LOCAL);
}

export default function annualDataReviewTest(): void {
  describe('AnnualDataReview', () => {
    it('indexesBothLocalCachesBelowPlaylistHistoryAndDownloadMetadata', 0, async () => {
      const directory = localSong('directory', 'directory');
      const picker = localSong('picker', 'picker');
      picker.sourceStableKey = '42|album|';
      const edited = localSong('edited', 'original');
      edited.customName = 'custom';
      const playlist = new Playlist();
      playlist.songs = [edited, localSong('recent', 'playlist'), localSong('saved', 'playlist')];
      const saved = localSong('saved', 'download');
      const mocks = new MockKit();
      try {
        mocks.mockProperty(LocalDirectoryScanner, 'loadCached', async (): Promise<SongItem[]> =>
          [directory, localSong('edited', 'directory')]);
        mocks.mockProperty(LocalMediaScanner, 'loadCached', async (): Promise<SongItem[]> =>
          [picker, localSong('directory', 'picker'), localSong('edited', 'picker')]);
        mocks.mockProperty(LocalPlaylistRepository, 'loadAll', async (): Promise<Playlist[]> => [playlist]);
        mocks.mockProperty(HistoryRepository, 'getRecent', async (): Promise<SongItem[]> =>
          [localSong('recent', 'history'), localSong('saved', 'history')]);
        mocks.mockProperty(DownloadStorage, 'getCatalog', async (): Promise<DownloadedSongEntry[]> =>
          [new DownloadedSongEntry(stableKeyOf(saved), '', saved.toJson(), 1)]);
        const index = await buildSongIndex();
        expect(index.size).assertEqual(5);
        expect(index.get(stableKeyOf(directory))?.name).assertEqual('directory');
        expect(index.get(picker.sourceStableKey)?.name).assertEqual('picker');
        expect(index.get(stableKeyOf(edited))?.displayName).assertEqual('custom');
        expect(index.get(stableKeyOf(playlist.songs[1]))?.name).assertEqual('history');
        expect(index.get(stableKeyOf(saved))?.name).assertEqual('download');
      } finally {
        // Hypium 1.0.28 clearAll() resets the bookkeeping but not mocked static properties.
        mocks.clear(LocalDirectoryScanner);
        mocks.clear(LocalMediaScanner);
        mocks.clear(LocalPlaylistRepository);
        mocks.clear(HistoryRepository);
        mocks.clear(DownloadStorage);
      }
    });

    it('firstSameGenerationSyncAfterColdStartDoesNotRestartAnOpenReport', 0, async () => {
      const root = new StatsRoot();
      root.clearedAt = 17;
      const mocks = new MockKit();
      let notices = 0;
      try {
        mocks.mockProperty(AppPreferences, 'getString', async (): Promise<string> => JSON.stringify(root));
        mocks.mockProperty(AppPreferences, 'putString', async (): Promise<void> => {});
        mocks.mockProperty(AppPreferences, 'putStringVerified', async (): Promise<boolean> => true);
        mocks.mockProperty(AppStorage, 'get', (): number => 0);
        mocks.mockProperty(AppStorage, 'setOrCreate', (): void => { notices++; });
        await PlaybackStatsRepository.replaceFromSync(root);
        expect(notices).assertEqual(0);
      } finally {
        mocks.clear(AppPreferences);
        mocks.clear(AppStorage);
      }
    });

    it('reverifiesBothCopiesAfterCachedPrimaryFlushFailuresAndNotifiesOnlyOnce', 0, async () => {
      const key = 'playback_stats';
      const rows = new Map<string, string>();
      rows.set(key, JSON.stringify(new StatsRoot()));
      const verified: string[] = [];
      const notifications: number[] = [];
      const incoming = new StatsRoot();
      incoming.clearedAt = 42;
      let failPrimary = true;
      const mocks = new MockKit();
      try {
        mocks.mockProperty(AppPreferences, 'getString', async (name: string, fallback: string): Promise<string> =>
          rows.get(name) ?? fallback);
        mocks.mockProperty(AppPreferences, 'putString', async (name: string, value: string): Promise<void> => {
          rows.set(name, value);
        });
        mocks.mockProperty(AppPreferences, 'putStringVerified', async (name: string, value: string): Promise<boolean> => {
          verified.push(name);
          rows.set(name, value); // put succeeded and is readable even if flush fails.
          return name !== key || !failPrimary;
        });
        mocks.mockProperty(AppStorage, 'get', (name: string): number | undefined =>
          name === 'annual.generation' ? notifications[notifications.length - 1] : undefined);
        mocks.mockProperty(AppStorage, 'setOrCreate', (name: string, value: number): void => {
          expect(name).assertEqual('annual.generation');
          notifications.push(value);
        });
        await PlaybackStatsRepository.replaceFromSync(new StatsRoot());
        expect(verified.length).assertEqual(0);
        expect(notifications.length).assertEqual(0);
        for (let attempt = 0; attempt < 2; attempt++) {
          let rejected = false;
          try {
            await PlaybackStatsRepository.replaceFromSync(incoming);
          } catch (_error) {
            rejected = true;
          }
          expect(rejected).assertTrue();
          expect(rows.get(key)).assertEqual(JSON.stringify(incoming));
          expect(notifications.length).assertEqual(0);
        }
        failPrimary = false;
        await PlaybackStatsRepository.replaceFromSync(incoming);
        expect(verified.join(',')).assertEqual([`${key}.bak`, key, `${key}.bak`, key, `${key}.bak`, key].join(','));
        expect(notifications.join(',')).assertEqual('42');
        const first = JSON.stringify(incoming);
        incoming.tracks['song'] = new TrackStats();
        await PlaybackStatsRepository.replaceFromSync(incoming);
        await PlaybackStatsRepository.replaceFromSync(new StatsRoot());
        expect(rows.get(`${key}.bak`)).assertEqual(first);
        expect(rows.get(key)).assertEqual(JSON.stringify(incoming));
        expect(verified.length).assertEqual(6);
        expect(notifications.join(',')).assertEqual('42');
      } finally {
        mocks.clear(AppPreferences);
        mocks.clear(AppStorage);
      }
    });
  });
}
