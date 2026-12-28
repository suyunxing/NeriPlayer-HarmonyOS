import { describe, it, expect } from '@ohos/hypium';
import {
  parseBiliFavFolderList,
  parseBiliFavResourcePage,
  biliFavMediaToSongItem,
  biliFavMediaDedupKey,
  ensureBiliHttps,
  stripBiliEm,
  BiliFavMedia,
  BiliFavFolderSummary,
  BiliFavPage,
  BiliFavPageSource,
  collectBiliFavFolderPages,
  isBiliRiskControlError,
  biliFavBusinessError,
  biliFavResponseStructureError
} from '../../../main/ets/network/BiliFavParser';
import { MusicPlatform } from '../../../main/ets/model/MusicPlatform';

/** Field shapes mirror bilibili-API-collect / Android parseFavFolder. */
const FOLDER_LIST_ALL_JSON =
  '{"code":0,"message":"0","ttl":1,"data":{"count":3,"list":[' +
  '{"id":1234567,"fid":111,"mid":42,"title":"默认收藏夹","cover":"http://i0.hdslb.com/bfs/a.jpg","media_count":12},' +
  '{"id":2233445,"fid":222,"mid":42,"name":"音乐收藏","cover":"//i0.hdslb.com/bfs/b.jpg","total":5},' +
  '{"id":0,"fid":333,"mid":42,"title":"坏的条目","media_count":1},' +
  '{"id":1234567,"fid":111,"mid":42,"title":"重复条目","media_count":1},' +
  '{"id":9988776,"fid":444,"mid":42,"title":"","media_count":1}' +
  ']}}';

const RESOURCE_PAGE_JSON =
  '{"code":0,"data":{"info":{"id":1234567,"fid":111,"mid":42,"title":"默认收藏夹","cover":"http://i0.hdslb.com/bfs/a.jpg","media_count":42},' +
  '"has_more":true,"medias":[' +
  '{"id":901,"type":2,"bvid":"BV1xx411c7mD","title":"<em class=\\"keyword\\">晴天</em> 钢琴版","cover":"//i0.hdslb.com/bfs/c.jpg","intro":"好听的钢琴","duration":315,"upper":{"mid":42,"name":"UP主甲"},"cnt_info":{"play":1000,"danmaku":3}},' +
  '{"id":902,"type":2,"bv_id":"BV1yy411c8mE","title":"无bvid字段的备选","cover":"https://i0.hdslb.com/bfs/d.jpg","duration":200,"upper":{"mid":43,"name":"UP主乙"}},' +
  '{"id":903,"type":2,"bvid":"","title":"空bvid条目应被过滤","duration":10,"upper":{"mid":44,"name":"UP主丙"}}' +
  ']}}';

const RESOURCE_LAST_PAGE_JSON =
  '{"code":0,"data":{"info":{"id":1234567,"media_count":3},"has_more":false,"medias":[' +
  '{"id":903,"type":2,"bvid":"BV1zz411c9mF","title":"最后一页","duration":60,"upper":{"mid":45,"name":"UP主丁"}}' +
  ']}}';

const NOT_LOGGED_IN_JSON = '{"code":-101,"message":"账号未登录"}';

function favMedia(id: number, bvid: string): BiliFavMedia {
  const media = new BiliFavMedia();
  media.type = 2;
  media.id = id;
  media.bvid = bvid;
  media.title = `T${id}`;
  return media;
}

function favPage(items: BiliFavMedia[], totalCount: number, hasMore: boolean): BiliFavPage {
  const page = new BiliFavPage();
  page.items = items;
  page.totalCount = totalCount;
  page.hasMore = hasMore;
  return page;
}

function bvidList(items: BiliFavMedia[]): string {
  const out: string[] = [];
  for (const item of items) {
    out.push(item.bvid);
  }
  return out.join(',');
}

export default function biliFavParserTest(): void {
  describe('BiliFavParser', () => {
    it('parseFolderListDropsInvalidAndDedups', 0, () => {
      const result = parseBiliFavFolderList(FOLDER_LIST_ALL_JSON);
      expect(result.totalCount).assertEqual(3);
      expect(result.folders.length).assertEqual(2);
      const first = result.folders[0];
      expect(first instanceof BiliFavFolderSummary).assertTrue();
      expect(first.mediaId).assertEqual(1234567);
      expect(first.title).assertEqual('默认收藏夹');
      expect(first.coverUrl).assertEqual('https://i0.hdslb.com/bfs/a.jpg');
      expect(first.mediaCount).assertEqual(12);
      const second = result.folders[1];
      // title fallback to "name", media_count fallback to "total", "//" cover fix.
      expect(second.title).assertEqual('音乐收藏');
      expect(second.mediaCount).assertEqual(5);
      expect(second.coverUrl).assertEqual('https://i0.hdslb.com/bfs/b.jpg');
    });

    it('parseFolderListHandlesEmptyAndCorrupt', 0, () => {
      const empty = parseBiliFavFolderList('{"code":0,"data":{"count":0}}');
      expect(empty.folders.length).assertEqual(0);
      const noData = parseBiliFavFolderList(NOT_LOGGED_IN_JSON);
      expect(noData.folders.length).assertEqual(0);
      expect(noData.totalCount).assertEqual(0);
      const corrupt = parseBiliFavFolderList('not json at all');
      expect(corrupt.folders.length).assertEqual(0);
    });

    it('parseResourcePageMapsInfoAndMedias', 0, () => {
      const page = parseBiliFavResourcePage(RESOURCE_PAGE_JSON);
      expect(page.info !== null).assertTrue();
      expect(page.info!.mediaId).assertEqual(1234567);
      expect(page.totalCount).assertEqual(42);
      expect(page.hasMore).assertTrue();
      expect(page.items.length).assertEqual(2); // blank bvid entry dropped

      const first = page.items[0];
      expect(first instanceof BiliFavMedia).assertTrue();
      expect(first.bvid).assertEqual('BV1xx411c7mD');
      expect(first.title).assertEqual('晴天 钢琴版');
      expect(first.coverUrl).assertEqual('https://i0.hdslb.com/bfs/c.jpg');
      expect(first.durationSec).assertEqual(315);
      expect(first.upperName).assertEqual('UP主甲');
      // bvid fallback to bv_id
      expect(page.items[1].bvid).assertEqual('BV1yy411c8mE');
    });

    it('parseResourcePageLastPageHasNoMore', 0, () => {
      const page = parseBiliFavResourcePage(RESOURCE_LAST_PAGE_JSON);
      expect(page.hasMore).assertFalse();
      expect(page.totalCount).assertEqual(3);
      expect(page.items.length).assertEqual(1);
      expect(page.items[0].bvid).assertEqual('BV1zz411c9mF');
    });

    it('parseResourcePageNotLoggedInYieldsEmpty', 0, () => {
      const page = parseBiliFavResourcePage(NOT_LOGGED_IN_JSON);
      expect(page.info).assertNull();
      expect(page.items.length).assertEqual(0);
      expect(page.hasMore).assertFalse();
    });

    it('mediaToSongItemMapsFields', 0, () => {
      const media = new BiliFavMedia();
      media.id = 901;
      media.type = 2;
      media.bvid = 'BV1xx411c7mD';
      media.title = '晴天 钢琴版';
      media.coverUrl = 'https://i0.hdslb.com/bfs/c.jpg';
      media.durationSec = 315;
      media.upperName = 'UP主甲';
      const song = biliFavMediaToSongItem(media);
      expect(song.platform).assertEqual(MusicPlatform.BILIBILI);
      expect(song.audioId).assertEqual('BV1xx411c7mD');
      expect(song.id).assertEqual(901);
      expect(song.name).assertEqual('晴天 钢琴版');
      expect(song.artist).assertEqual('UP主甲');
      expect(song.album).assertEqual('Bilibili');
      expect(song.durationMs).assertEqual(315000);
      expect(song.channelId).assertEqual('bilibili');
    });

    it('mediaToSongItemDefaultsArtist', 0, () => {
      const media = new BiliFavMedia();
      media.bvid = 'BV1aa';
      media.title = 'T';
      const song = biliFavMediaToSongItem(media);
      expect(song.artist).assertEqual('Bilibili');
    });

    it('dedupKeyCombinesTypeIdBvid', 0, () => {
      const a = new BiliFavMedia();
      a.type = 2;
      a.id = 1;
      a.bvid = 'BV1x';
      expect(biliFavMediaDedupKey(a)).assertEqual('2:1:BV1x');
    });

    it('ensureHttpsUpgradesProtocols', 0, () => {
      expect(ensureBiliHttps('http://x.com/a.jpg')).assertEqual('https://x.com/a.jpg');
      expect(ensureBiliHttps('//x.com/a.jpg')).assertEqual('https://x.com/a.jpg');
      expect(ensureBiliHttps('https://x.com/a.jpg')).assertEqual('https://x.com/a.jpg');
      expect(ensureBiliHttps('')).assertEqual('');
    });

    it('riskControlErrorRecognizesHttp412', 0, () => {
      expect(isBiliRiskControlError(new Error('HTTP 412 for GET https://api.bilibili.com/x/v3/fav/resource/list'))).assertTrue();
      expect(isBiliRiskControlError(new Error('B 站风控限制（HTTP 412），请稍后再试或切换网络'))).assertTrue();
      expect(isBiliRiskControlError(new Error('HTTP 500 for GET'))).assertFalse();
      expect(isBiliRiskControlError(new Error('timeout'))).assertFalse();
    });

    it('businessErrorSurfacesNonZeroCodeInsteadOfEmptyFolder', 0, () => {
      expect(biliFavBusinessError(NOT_LOGGED_IN_JSON).indexOf('code=-101') >= 0).assertTrue();
      expect(biliFavBusinessError('{"code":-352,"message":"风控校验失败"}').indexOf('code=-352') >= 0).assertTrue();
      expect(biliFavBusinessError(RESOURCE_PAGE_JSON)).assertEqual('');
      expect(biliFavBusinessError('{"message":"no code"}')).assertEqual('');
      expect(biliFavBusinessError('<html>412 Access denied</html>')).assertEqual('');
    });

    it('structureErrorRejectsBrokenHttp200Envelopes', 0, () => {
      expect(biliFavResponseStructureError(RESOURCE_PAGE_JSON)).assertEqual('');
      expect(biliFavResponseStructureError(RESOURCE_LAST_PAGE_JSON)).assertEqual('');
      expect(biliFavResponseStructureError('{"code":0,"data":{"has_more":false,"medias":[]}}')).assertEqual('');
      expect(biliFavResponseStructureError('{"code":0,"data":{"info":{"media_count":20},"has_more":true,"medias":[{"id":1,"type":2,"bvid":"BV1","title":"t"}]}}')).assertEqual('');
      // Non-zero business codes are reported by biliFavBusinessError, not here.
      expect(biliFavResponseStructureError(NOT_LOGGED_IN_JSON)).assertEqual('');
      expect(biliFavResponseStructureError('<html>Access denied</html>').length > 0).assertTrue();
      expect(biliFavResponseStructureError('{"code":0}').length > 0).assertTrue();
      expect(biliFavResponseStructureError('{"code":0,"data":null}').length > 0).assertTrue();
      expect(biliFavResponseStructureError('{"code":0,"data":[]}').length > 0).assertTrue();
      expect(biliFavResponseStructureError('{"data":{}}').length > 0).assertTrue();
      expect(biliFavResponseStructureError('[]').length > 0).assertTrue();
      expect(biliFavResponseStructureError('null').length > 0).assertTrue();
    });

    it('structureErrorRejectsMalformedInnerFields', 0, () => {
      // {} passed the old envelope check and parsed into a successful empty page.
      expect(biliFavResponseStructureError('{"code":0,"data":{}}').length > 0).assertTrue();
      expect(biliFavResponseStructureError('{"code":0,"data":{"medias":[]}}').length > 0).assertTrue();
      expect(biliFavResponseStructureError('{"code":0,"data":{"has_more":"false","medias":[]}}').length > 0).assertTrue();
      expect(biliFavResponseStructureError('{"code":0,"data":{"has_more":0,"medias":[]}}').length > 0).assertTrue();
      expect(biliFavResponseStructureError('{"code":0,"data":{"has_more":false,"medias":"bad"}}').length > 0).assertTrue();
      expect(biliFavResponseStructureError('{"code":0,"data":{"has_more":false,"medias":{}}}').length > 0).assertTrue();
      // Missing/null medias is only legal for a genuinely empty last page.
      expect(biliFavResponseStructureError('{"code":0,"data":{"has_more":true}}').length > 0).assertTrue();
      expect(biliFavResponseStructureError('{"code":0,"data":{"info":{"media_count":5},"has_more":false,"medias":null}}').length > 0).assertTrue();
      expect(biliFavResponseStructureError('{"code":0,"data":{"count":5,"has_more":false}}').length > 0).assertTrue();
      // Missing/invalid/negative counts cannot prove an empty folder.
      expect(biliFavResponseStructureError('{"code":0,"data":{"has_more":false}}').length > 0).assertTrue();
      expect(biliFavResponseStructureError('{"code":0,"data":{"has_more":false,"info":{"media_count":"bad"}}}').length > 0).assertTrue();
      expect(biliFavResponseStructureError('{"code":0,"data":{"has_more":false,"count":-1}}').length > 0).assertTrue();
      expect(biliFavResponseStructureError('{"code":0,"data":{"has_more":false,"info":{"media_count":null}}}').length > 0).assertTrue();
      // Explicit zero counts remain accepted (numeric or numeric string, info or count fallback).
      expect(biliFavResponseStructureError('{"code":0,"data":{"has_more":false,"count":0}}')).assertEqual('');
      expect(biliFavResponseStructureError('{"code":0,"data":{"has_more":false,"info":{"media_count":"0"}}}')).assertEqual('');
      expect(biliFavResponseStructureError('{"code":0,"data":{"has_more":false,"info":{"media_count":null},"count":0}}')).assertEqual('');
    });

    it('validEmptyFolderWithoutMediasParsesAsEmptyLastPage', 0, () => {
      const json = '{"code":0,"data":{"info":{"id":1234567,"media_count":0},"has_more":false}}';
      expect(biliFavResponseStructureError(json)).assertEqual('');
      const page = parseBiliFavResourcePage(json);
      expect(page.items.length).assertEqual(0);
      expect(page.hasMore).assertFalse();
      expect(page.totalCount).assertEqual(0);
      const nullMedias = '{"code":0,"data":{"info":{"id":1234567,"media_count":0},"has_more":false,"medias":null}}';
      expect(biliFavResponseStructureError(nullMedias)).assertEqual('');
      expect(parseBiliFavResourcePage(nullMedias).items.length).assertEqual(0);
    });

    it('collectFavPagesOrdersDedupesAndNeverRefetchesFirstPage', 0, async () => {
      const calls: number[] = [];
      const waits: number[] = [];
      const pages: Record<number, BiliFavPage> = {
        2: favPage([favMedia(3, 'BV3'), favMedia(4, 'BV4')], 65, true),
        3: favPage([favMedia(4, 'BV4'), favMedia(5, 'BV5')], 65, true),
        4: favPage([favMedia(6, 'BV6')], 65, false)
      };
      const source: BiliFavPageSource = {
        fetchPage: (page: number): Promise<BiliFavPage> => {
          calls.push(page);
          return Promise.resolve(pages[page]);
        },
        wait: (ms: number): Promise<void> => {
          waits.push(ms);
          return Promise.resolve();
        }
      };
      const first = favPage([favMedia(1, 'BV1'), favMedia(2, 'BV2')], 65, true);
      const result = await collectBiliFavFolderPages(first, 20, 2, 250, source);
      // Page 1 comes from the caller and is never requested again.
      expect(calls.join(',')).assertEqual('2,3,4');
      // One 250ms gap between the two batches ([2,3] then [4]).
      expect(waits.join(',')).assertEqual('250');
      expect(bvidList(result.items)).assertEqual('BV1,BV2,BV3,BV4,BV5,BV6');
      expect(result.missingPages).assertEqual(0);
      expect(result.isComplete()).assertTrue();
      expect(result.riskControl).assertFalse();
    });

    it('collectFavPagesCountsOrdinaryPageFailureAndContinues', 0, async () => {
      const calls: number[] = [];
      const failed: number[] = [];
      const pages: Record<number, BiliFavPage> = {
        3: favPage([favMedia(5, 'BV5')], 65, true),
        4: favPage([favMedia(6, 'BV6')], 65, false)
      };
      const source: BiliFavPageSource = {
        fetchPage: (page: number): Promise<BiliFavPage> => {
          calls.push(page);
          if (page === 2) {
            return Promise.reject(new Error('HTTP 500'));
          }
          return Promise.resolve(pages[page]);
        },
        wait: (_ms: number): Promise<void> => Promise.resolve(),
        onPageError: (page: number, _error: Error): void => {
          failed.push(page);
        }
      };
      const first = favPage([favMedia(1, 'BV1')], 65, true);
      const result = await collectBiliFavFolderPages(first, 20, 2, 250, source);
      expect(calls.join(',')).assertEqual('2,3,4');
      expect(failed.join(',')).assertEqual('2');
      expect(result.missingPages).assertEqual(1);
      expect(result.isComplete()).assertFalse();
      expect(result.riskControl).assertFalse();
      expect(bvidList(result.items)).assertEqual('BV1,BV5,BV6');
    });

    it('collectFavPagesStopsAfter412AndCountsSkippedPages', 0, async () => {
      const calls: number[] = [];
      const source: BiliFavPageSource = {
        fetchPage: (page: number): Promise<BiliFavPage> => {
          calls.push(page);
          if (page === 2) {
            return Promise.reject(new Error('B 站风控限制（HTTP 412），请稍后再试或切换网络'));
          }
          return Promise.resolve(favPage([favMedia(page, `BV${page}`)], 1000, true));
        },
        wait: (_ms: number): Promise<void> => Promise.resolve()
      };
      const first = favPage([favMedia(1, 'BV1')], 1000, true);
      // 1000 items / 20 per page = 50 pages; batch [2,3,4] hits 412 on page 2.
      const result = await collectBiliFavFolderPages(first, 20, 3, 250, source);
      expect(calls.join(',')).assertEqual('2,3,4');
      // page 2 failed (1) + pages 5..50 skipped after the 412 batch (46).
      expect(result.missingPages).assertEqual(47);
      expect(result.riskControl).assertTrue();
      expect(result.isComplete()).assertFalse();
    });

    it('collectFavPagesKeepsRiskControlWhenSameBatchReachesLastPage', 0, async () => {
      const calls: number[] = [];
      const source: BiliFavPageSource = {
        fetchPage: (page: number): Promise<BiliFavPage> => {
          calls.push(page);
          if (page === 2) {
            return Promise.reject(new Error('HTTP 412 for GET'));
          }
          return Promise.resolve(favPage([favMedia(3, 'BV3')], 41, false));
        },
        wait: (_ms: number): Promise<void> => Promise.resolve()
      };
      // 41 items => 3 pages; batch [2,3]: page 2 hits 412 while page 3 reports the last page.
      const first = favPage([favMedia(1, 'BV1')], 41, true);
      const result = await collectBiliFavFolderPages(first, 20, 3, 250, source);
      expect(calls.join(',')).assertEqual('2,3');
      expect(result.missingPages).assertEqual(1);
      expect(result.riskControl).assertTrue();
      expect(result.isComplete()).assertFalse();
    });

    it('stripEmRemovesHighlightTags', 0, () => {
      expect(stripBiliEm('<em class="keyword">晴天</em> 钢琴版')).assertEqual('晴天 钢琴版');
      expect(stripBiliEm('A &amp; B')).assertEqual('A & B');
    });
  });
}
