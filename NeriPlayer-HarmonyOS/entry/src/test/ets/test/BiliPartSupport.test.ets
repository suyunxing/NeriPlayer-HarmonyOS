// SPDX-License-Identifier: GPL-3.0

import { describe, it, expect } from '@ohos/hypium';
import { SongItem } from '../../../main/ets/model/SongItem';
import { MusicPlatform } from '../../../main/ets/model/MusicPlatform';
import { BiliVideoInfo, BiliVideoPage } from '../../../main/ets/network/BiliApi';
import {
  bilibiliCidOf,
  BiliPlayIntentGuard,
  prefetchBiliPlayback,
  buildBiliPartSong,
  buildBiliPartSongs,
  decodeBiliPartRows,
  encodeBiliPartRows,
  parseBiliPartMetadata,
  selectBiliPartIndex,
  shouldOpenBiliPartsPicker
} from '../../../main/ets/network/BiliPartSupport';

function partPage(cid: number, pageNo: number, title: string, durationSec: number): BiliVideoPage {
  const page = new BiliVideoPage();
  page.cid = cid;
  page.page = pageNo;
  page.title = title;
  page.durationMs = durationSec * 1000;
  return page;
}

function videoInfo(aid: number, bvid: string, ownerName: string, pages: BiliVideoPage[]): BiliVideoInfo {
  const info = new BiliVideoInfo();
  info.aid = aid;
  info.bvid = bvid;
  info.ownerName = ownerName;
  info.pages = pages;
  return info;
}

function biliSong(subAudioId: string, album: string): SongItem {
  const song = new SongItem(7, 'Part', 'UP', album, 0);
  song.platform = MusicPlatform.BILIBILI;
  song.channelId = 'bilibili';
  song.audioId = 'BV1part';
  song.subAudioId = subAudioId;
  return song;
}

export default function biliPartSupportTest(): void {
  describe('BiliPartSupport', () => {
    it('parseMetadataSplitsSingleSeparatorLikeAndroid', 0, () => {
      const split = parseBiliPartMetadata('01. Signal - Artist One', 'Uploader');
      expect(split.title).assertEqual('Signal');
      expect(split.artist).assertEqual('Artist One');
      const multi = parseBiliPartMetadata('Signal – Remix — Live', 'Uploader');
      expect(multi.title).assertEqual('Signal – Remix — Live');
      expect(multi.artist).assertEqual('Uploader');
      const onlyPrefix = parseBiliPartMetadata(' 12. ', 'Uploader');
      expect(onlyPrefix.title).assertEqual('12.');
      expect(onlyPrefix.artist).assertEqual('Uploader');
      const noSpaces = parseBiliPartMetadata('Signal-Artist', 'Uploader');
      expect(noSpaces.title).assertEqual('Signal-Artist');
      expect(noSpaces.artist).assertEqual('Uploader');
      const enDash = parseBiliPartMetadata('Track – Singer', 'Uploader');
      expect(enDash.title).assertEqual('Track');
      expect(enDash.artist).assertEqual('Singer');
    });

    it('buildPartSongMatchesAndroidFieldsKeepingBvidAudioId', 0, () => {
      const info = videoInfo(77, 'BV1part', 'Uploader', [partPage(11, 1, 'Intro', 30), partPage(22, 2, 'Chorus', 200)]);
      const song = buildBiliPartSong(partPage(22, 2, '02. Chorus - Singer', 200), info, 'https://cover');
      expect(song.id).assertEqual(77);
      expect(song.name).assertEqual('Chorus');
      expect(song.artist).assertEqual('Singer');
      expect(song.album).assertEqual('Bilibili|22|BV1part');
      expect(song.durationMs).assertEqual(200000);
      expect(song.coverUrl).assertEqual('https://cover');
      expect(song.audioId).assertEqual('BV1part');
      expect(song.subAudioId).assertEqual('22');
      expect(song.channelId).assertEqual('bilibili');
      expect(song.platform).assertEqual(MusicPlatform.BILIBILI);
      const fallback = buildBiliPartSong(partPage(11, 1, 'Intro', 30), info, '');
      expect(fallback.name).assertEqual('Intro');
      expect(fallback.artist).assertEqual('Uploader');
      const noOwner = buildBiliPartSong(partPage(11, 1, 'Intro', 30), videoInfo(1, 'BV1x', '', []), '');
      expect(noOwner.artist).assertEqual('Bilibili');
    });

    it('buildPartSongsSkipsZeroCid', 0, () => {
      const info = videoInfo(77, 'BV1part', 'Uploader', [
        partPage(0, 1, 'Broken', 10), partPage(11, 2, 'A', 30), partPage(22, 3, 'B', 40)
      ]);
      const songs = buildBiliPartSongs(info, 'https://cover');
      expect(songs.length).assertEqual(2);
      expect(songs[0].subAudioId).assertEqual('11');
      expect(songs[1].subAudioId).assertEqual('22');
    });

    it('bilibiliCidOfPrefersExplicitThenAlbumSecondSegment', 0, () => {
      expect(bilibiliCidOf(biliSong('42903667400', 'Bilibili'))).assertEqual(42903667400);
      expect(bilibiliCidOf(biliSong('', 'Bilibili|22|BV1part'))).assertEqual(22);
      expect(bilibiliCidOf(biliSong('', 'Bilibili'))).assertEqual(0);
      expect(bilibiliCidOf(biliSong('bad', 'Bilibili|22|BV1part'))).assertEqual(22);
      expect(bilibiliCidOf(biliSong('0', 'Bilibili|22|BV1part'))).assertEqual(22);
      const netease = new SongItem(1, 'Song', 'Artist', 'Bilibili|22|BV1part', 0);
      netease.platform = MusicPlatform.NETEASE;
      netease.audioId = '123';
      expect(bilibiliCidOf(netease)).assertEqual(0);
    });

    it('selectBiliPartIndexHonorsCidPageAndMissing', 0, () => {
      const pages = [partPage(11, 1, 'A', 30), partPage(22, 2, 'B', 200), partPage(33, 3, 'C', 40)];
      expect(selectBiliPartIndex(pages, 22, 0)).assertEqual(1);
      expect(selectBiliPartIndex(pages, 99, 0)).assertEqual(-1);
      expect(selectBiliPartIndex(pages, 0, 3)).assertEqual(2);
      expect(selectBiliPartIndex(pages, 0, 9)).assertEqual(-1);
      expect(selectBiliPartIndex(pages, 0, 0)).assertEqual(0);
      expect(selectBiliPartIndex([], 0, 0)).assertEqual(-1);
    });

    it('pickerGateOnlyForWholeBiliVideos', 0, () => {
      expect(shouldOpenBiliPartsPicker(biliSong('', 'Bilibili'))).assertTrue();
      expect(shouldOpenBiliPartsPicker(biliSong('22', 'Bilibili|22|BV1part'))).assertFalse();
      const netease = new SongItem(1, 'Song', 'Artist', 'Album', 0);
      netease.platform = MusicPlatform.NETEASE;
      netease.audioId = '123';
      expect(shouldOpenBiliPartsPicker(netease)).assertFalse();
      const noId = biliSong('', 'Bilibili');
      noId.audioId = '';
      expect(shouldOpenBiliPartsPicker(noId)).assertFalse();
    });

    it('prefetchStopsOnRepeatedPagesAndIgnoresSupersededIntent', 0, async () => {
      const guard = new BiliPlayIntentGuard();
      let calls = 0;
      const partial = await prefetchBiliPlayback(guard, guard.next(), () => true, () => 30,
        async (): Promise<boolean> => { calls++; return true; });
      expect(partial).assertFalse();
      expect(calls).assertEqual(2);
      const token = guard.next();
      const cancelled = await prefetchBiliPlayback(guard, token, () => true, () => calls,
        async (): Promise<boolean> => { calls++; guard.next(); return true; });
      expect(cancelled).assertFalse();
      expect(guard.isCurrent(token)).assertFalse();
      expect(calls).assertEqual(3);
    });

    it('prefetchAllowsOneFilteredPageAndReportsLimitOrFailure', 0, async () => {
      const guard = new BiliPlayIntentGuard();
      let calls = 0;
      const ok = await prefetchBiliPlayback(guard, guard.next(), () => calls < 3, () => Math.floor(calls / 2),
        async (): Promise<boolean> => { calls++; return true; });
      expect(ok).assertTrue();
      expect(calls).assertEqual(3);
      const capped = await prefetchBiliPlayback(guard, guard.next(), () => true, () => calls,
        async (): Promise<boolean> => { calls++; return true; });
      expect(capped).assertFalse();
      expect(calls).assertEqual(53);
      const failed = await prefetchBiliPlayback(guard, guard.next(), () => true, () => calls,
        async (): Promise<boolean> => false);
      expect(failed).assertFalse();
    });

    it('playIntentGuardInvalidatesStaleProbe', 0, () => {
      const guard = new BiliPlayIntentGuard();
      expect(guard.isCurrent(guard.current())).assertTrue();
      const first = guard.next();
      expect(guard.isCurrent(first)).assertTrue();
      const second = guard.next();
      // 旧探测领到的代号在更新意图（全部播放/随机播放/新搜索）之后必须失效。
      expect(guard.isCurrent(first)).assertFalse();
      expect(guard.isCurrent(second)).assertTrue();
      expect(guard.current()).assertEqual(second);
      guard.next();
      expect(guard.isCurrent(second)).assertFalse();
    });

    it('rowsCodecRoundTripAndToleratesBrokenJson', 0, () => {
      const pages = [partPage(11, 1, 'A', 30), partPage(22, 2, 'B', 200)];
      const rows = decodeBiliPartRows(encodeBiliPartRows(pages));
      expect(rows.length).assertEqual(2);
      expect(rows[1].page).assertEqual(2);
      expect(rows[1].cid).assertEqual(22);
      expect(rows[1].title).assertEqual('B');
      expect(rows[1].durationMs).assertEqual(200000);
      expect(decodeBiliPartRows('not json').length).assertEqual(0);
      expect(decodeBiliPartRows('').length).assertEqual(0);
    });
  });
}
