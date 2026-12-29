// SPDX-License-Identifier: GPL-3.0

import { SongItem } from '../model/SongItem';
import { BiliApi } from '../network/BiliApi';
import { BiliFavPage, biliFavMediaToSongItem } from '../network/BiliFavParser';
import { SyncSourceAdapter } from './SyncSourceAdapter';

/**
 * Bilibili favorite-folder source. The folder has no remote update timestamp,
 * so the fingerprint is the media count from one cheap first-page request;
 * the coordinator additionally forces a full diff at least once a day to
 * cover count-invariant changes (items replaced without a count change).
 */
export class BiliSyncSource implements SyncSourceAdapter {
  private readonly mediaId: number;
  /** First page fetched by peekFingerprint, reused by fetchSongs (no duplicate request). */
  private peekedFirstPage: BiliFavPage | null = null;

  constructor(mediaId: number) {
    this.mediaId = mediaId;
  }

  async peekFingerprint(): Promise<string> {
    const page = await BiliApi.getFavFolderPage(this.mediaId, 1);
    this.peekedFirstPage = page;
    return `c${page.totalCount}`;
  }

  async fetchSongs(): Promise<SongItem[]> {
    const firstPage = this.peekedFirstPage;
    this.peekedFirstPage = null;
    const result = await BiliApi.getAllFavFolderItemsResult(this.mediaId, firstPage);
    if (!result.isComplete()) {
      // 部分快照绝不能覆盖镜像歌单（会把失败页对应的歌曲删掉）；保留现有成员
      // 并让本次同步失败，用户可稍后重试（对齐上游 BiliAccountLibrary 抛错口径）。
      if (result.riskControl) {
        throw new Error('B 站风控限制（HTTP 412），请稍后再试或切换网络');
      }
      throw new Error(`B 站收藏夹分页拉取不完整（缺少 ${result.missingPages} 页），已保留当前歌单内容`);
    }
    const songs: SongItem[] = [];
    for (const item of result.items) {
      songs.push(biliFavMediaToSongItem(item));
    }
    return songs;
  }
}
