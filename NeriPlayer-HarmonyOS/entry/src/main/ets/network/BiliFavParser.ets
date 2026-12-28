// SPDX-License-Identifier: GPL-3.0
// Ported from the Android upstream project NeriPlayer (github.com/cwuom/NeriPlayer).

import { SongItem } from '../model/SongItem';
import { MusicPlatform } from '../model/MusicPlatform';

/**
 * Pure parsers for the Bilibili favorite-folder endpoints, following the
 * field shapes read by Android BiliClient (parseFavFolder + fav/resource/list
 * mapping). No platform imports: unit-testable in the local hypium
 * environment. Business codes are NOT treated as errors here (Android getJson
 * parses the body blindly); callers see empty results instead.
 */

export class BiliFavFolderSummary {
  mediaId: number = 0;
  fid: number = 0;
  mid: number = 0;
  title: string = '';
  coverUrl: string = '';
  mediaCount: number = 0;
}

export class BiliFavMedia {
  type: number = 0;
  id: number = 0;
  bvid: string = '';
  title: string = '';
  coverUrl: string = '';
  intro: string = '';
  durationSec: number = 0;
  upperMid: number = 0;
  upperName: string = '';
}

export class BiliFavFolderListResult {
  folders: BiliFavFolderSummary[] = [];
  totalCount: number = 0;
}

export class BiliFavPage {
  info: BiliFavFolderSummary | null = null;
  items: BiliFavMedia[] = [];
  hasMore: boolean = false;
  totalCount: number = 0;
}

/** Upgrades http:// and protocol-relative covers to https (Android ensureHttps). */
export function ensureBiliHttps(url: string): string {
  if (url.startsWith('//')) {
    return `https:${url}`;
  }
  if (url.startsWith('http://')) {
    return `https://${url.substring(7)}`;
  }
  return url;
}

function numberOf(value: Object | undefined): number {
  return value === undefined || value === null || Number.isNaN(Number(value)) ? 0 : Number(value);
}

function textOf(value: Object | undefined): string {
  return value === undefined || value === null ? '' : String(value);
}

/** Parses one fav-folder entry (list-all/list/info shapes share the fields). */
function parseFolderSummary(raw: Record<string, Object>): BiliFavFolderSummary {
  const out = new BiliFavFolderSummary();
  out.mediaId = numberOf(raw['id']);
  out.fid = numberOf(raw['fid']);
  out.mid = numberOf(raw['mid']);
  out.title = textOf(raw['title']);
  if (out.title.length === 0) {
    out.title = textOf(raw['name']);
  }
  out.coverUrl = ensureBiliHttps(textOf(raw['cover']));
  const mediaCount = raw['media_count'];
  out.mediaCount = mediaCount !== undefined && mediaCount !== null
    ? numberOf(mediaCount)
    : numberOf(raw['total']);
  return out;
}

/**
 * Parses /x/v3/fav/folder/created/list-all (and created/list pages): entries
 * with mediaId 0 or blank titles are dropped (Android mergeFavFolders).
 */
export function parseBiliFavFolderList(json: string): BiliFavFolderListResult {
  const result = new BiliFavFolderListResult();
  try {
    const root = JSON.parse(json) as Record<string, Object>;
    const dataRaw = root['data'];
    if (dataRaw === undefined || dataRaw === null) {
      return result;
    }
    const data = dataRaw as Record<string, Object>;
    result.totalCount = numberOf(data['count']);
    const listRaw = data['list'];
    if (listRaw === undefined || listRaw === null) {
      return result;
    }
    const list = listRaw as Object[];
    const seen = new Set<number>();
    for (const entryRaw of list) {
      if (entryRaw === undefined || entryRaw === null) {
        continue;
      }
      const folder = parseFolderSummary(entryRaw as Record<string, Object>);
      if (folder.mediaId === 0 || folder.title.length === 0 || seen.has(folder.mediaId)) {
        continue;
      }
      seen.add(folder.mediaId);
      result.folders.push(folder);
    }
  } catch (error) {
    // Malformed body degrades to an empty list (Android never throws here).
  }
  return result;
}

/** Parses /x/v3/fav/resource/list: folder info + media page + has_more. */
export function parseBiliFavResourcePage(json: string): BiliFavPage {
  const page = new BiliFavPage();
  try {
    const root = JSON.parse(json) as Record<string, Object>;
    const dataRaw = root['data'];
    if (dataRaw === undefined || dataRaw === null) {
      return page;
    }
    const data = dataRaw as Record<string, Object>;
    const infoRaw = data['info'];
    if (infoRaw !== undefined && infoRaw !== null) {
      const info = parseFolderSummary(infoRaw as Record<string, Object>);
      if (info.mediaId !== 0) {
        page.info = info;
        page.totalCount = info.mediaCount;
      }
    }
    if (page.info === null) {
      page.totalCount = numberOf(data['count']);
    }
    const hasMore = data['has_more'];
    page.hasMore = hasMore !== undefined && hasMore !== null && Boolean(hasMore);
    const mediasRaw = data['medias'];
    if (mediasRaw === undefined || mediasRaw === null) {
      return page;
    }
    const medias = mediasRaw as Object[];
    for (const mediaRaw of medias) {
      if (mediaRaw === undefined || mediaRaw === null) {
        continue;
      }
      const media = mediaRaw as Record<string, Object>;
      const item = new BiliFavMedia();
      item.type = numberOf(media['type']);
      item.id = numberOf(media['id']);
      item.bvid = textOf(media['bvid']);
      if (item.bvid.length === 0) {
        item.bvid = textOf(media['bv_id']);
      }
      item.title = stripBiliEm(textOf(media['title']));
      item.coverUrl = ensureBiliHttps(textOf(media['cover']));
      item.intro = textOf(media['intro']);
      item.durationSec = numberOf(media['duration']);
      const upperRaw = media['upper'];
      if (upperRaw !== undefined && upperRaw !== null) {
        const upper = upperRaw as Record<string, Object>;
        item.upperMid = numberOf(upper['mid']);
        item.upperName = textOf(upper['name']);
      }
      if (item.bvid.length > 0 && item.title.length > 0) {
        page.items.push(item);
      }
    }
  } catch (error) {
    // Malformed body degrades to an empty page.
  }
  return page;
}

/** Search titles carry <em class="keyword"> highlights; folder titles may too. */
export function stripBiliEm(text: string): string {
  return text.replace(/<[^>]+>/g, '').replace(/&amp;/g, '&').trim();
}

/** Maps a fav-folder media entry to the app SongItem model (audioId = bvid). */
export function biliFavMediaToSongItem(media: BiliFavMedia): SongItem {
  const song = new SongItem(
    media.id,
    media.title,
    media.upperName.length > 0 ? media.upperName : 'Bilibili',
    'Bilibili',
    0,
    media.durationSec * 1000,
    media.coverUrl,
    '',
    MusicPlatform.BILIBILI
  );
  song.channelId = 'bilibili';
  song.audioId = media.bvid;
  return song;
}

/** Dedup key used by the Android full-fetch loop ("type:id:bvid"). */
export function biliFavMediaDedupKey(media: BiliFavMedia): string {
  return `${media.type}:${media.id}:${media.bvid}`;
}

/**
 * 收藏夹全量拉取结果（上游 BiliPagedItems）：missingPages>0 表示 items 只是部分
 * 内容（非风控分页失败或被 412 中止后的剩余分页）。会覆盖持久化镜像歌单的调用方
 * 必须拒绝不完整结果，不能拿部分快照做对账删除。
 */
export class BiliFavCollectionResult {
  items: BiliFavMedia[] = [];
  missingPages: number = 0;
  riskControl: boolean = false;

  isComplete(): boolean {
    return this.missingPages === 0;
  }
}

/** 可注入的分页请求/等待边界，便于用 fake 做确定性单测。 */
export interface BiliFavPageSource {
  fetchPage: (page: number) => Promise<BiliFavPage>;
  wait: (ms: number) => Promise<void>;
  onPageError?: (page: number, error: Error) => void;
}

/**
 * 收藏夹全量分页的纯编排（对齐 Android getAllFavFolderItemsResult +
 * fetchPagesInChunks + isRiskControl）：
 * - 第 1 页由调用方传入（不重复请求），第 2..totalPages 页按 maxParallel 分批，
 *   批次间用 source.wait(gapMs) 间隔；
 * - 普通分页失败计入 missingPages 并继续后续批次；命中 HTTP 412 风控则不再请求
 *   剩余批次，剩余页一并计入 missingPages，且 chunkRisk 始终记录到 riskControl
 *   （即使同批已有末页 has_more=false 让 stop 成立）；
 * - 结果按页序合并并按 type:id:bvid 去重。
 */
export async function collectBiliFavFolderPages(firstPage: BiliFavPage, pageSize: number,
  maxParallel: number, gapMs: number, source: BiliFavPageSource): Promise<BiliFavCollectionResult> {
  const result = new BiliFavCollectionResult();
  const items: BiliFavMedia[] = [];
  const seen = new Set<string>();
  appendBiliFavItems(items, seen, firstPage.items);
  result.items = items;
  if (!firstPage.hasMore || firstPage.totalCount <= items.length) {
    return result;
  }
  const totalPages = Math.ceil(firstPage.totalCount / pageSize);
  let stop = false;
  for (let start = 2; start <= totalPages && !stop; start += maxParallel) {
    if (start > 2) {
      const waiting: Promise<void> = source.wait(gapMs);
      await waiting;
    }
    const pages: number[] = [];
    for (let pn = start; pn < start + maxParallel && pn <= totalPages; pn++) {
      pages.push(pn);
    }
    let chunkRisk = false;
    const fetched = await Promise.all(pages.map((pn: number): Promise<BiliFavPage | null> =>
      source.fetchPage(pn).catch((error: Error): BiliFavPage | null => {
        if (isBiliRiskControlError(error)) {
          chunkRisk = true;
        } else if (source.onPageError !== undefined) {
          source.onPageError(pn, error);
        }
        return null;
      })
    ));
    for (const page of fetched) {
      if (page === null) {
        result.missingPages += 1;
        continue;
      }
      appendBiliFavItems(items, seen, page.items);
      if (!page.hasMore) {
        stop = true;
      }
    }
    if (chunkRisk) {
      result.riskControl = true;
      if (!stop) {
        result.missingPages += Math.max(0, totalPages - pages[pages.length - 1]);
        stop = true;
      }
    }
  }
  return result;
}

function appendBiliFavItems(items: BiliFavMedia[], seen: Set<string>, pageItems: BiliFavMedia[]): void {
  for (const item of pageItems) {
    const key = biliFavMediaDedupKey(item);
    if (!seen.has(key)) {
      seen.add(key);
      items.push(item);
    }
  }
}

/** True when an error is Bilibili's anti-crawl HTTP 412 risk-control response. */
export function isBiliRiskControlError(error: Error): boolean {
  return error.message.indexOf('HTTP 412') >= 0;
}

/**
 * Non-zero JSON business code from a favorite-folder response, formatted as a
 * user-facing error, or '' when the response is a successful document.
 * HTTP 200 with code != 0 (e.g. -101 not logged in / -352 risk control) must
 * fail loudly instead of degrading to an empty folder (Android
 * BiliHttpErrorBoundaryTest). Malformed/non-JSON bodies (412 HTML pages) are
 * handled by the HTTP layer instead.
 */
export function biliFavBusinessError(json: string): string {
  try {
    const root = JSON.parse(json) as Record<string, Object>;
    const codeRaw = root['code'];
    if (codeRaw === undefined || codeRaw === null) {
      return '';
    }
    const code = Number(codeRaw);
    if (!Number.isFinite(code) || code === 0) {
      return '';
    }
    const messageRaw = root['message'] ?? root['msg'] ?? '';
    const message = String(messageRaw);
    const suffix = message.length > 0 ? ` ${message}` : '';
    return `B 站收藏夹接口返回错误（code=${code}${suffix}）`;
  } catch (_error) {
    return '';
  }
}

/**
 * Validates the structural envelope of a favorite-folder response so a broken
 * HTTP 200 body (non-JSON anti-bot page, missing business code, or code=0
 * without a data object) is rejected instead of parsing into a successful
 * empty page (which would stop pagination without counting missingPages).
 * Returns '' for a well-formed envelope (non-zero business codes are reported
 * separately by biliFavBusinessError).
 */
export function biliFavResponseStructureError(json: string): string {
  let parsed: Object;
  try {
    parsed = JSON.parse(json) as Object;
  } catch (_error) {
    return 'B 站收藏夹接口返回了非 JSON 响应';
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
    return 'B 站收藏夹接口返回了非对象响应';
  }
  const root = parsed as Record<string, Object>;
  const codeRaw = root['code'];
  if (codeRaw === undefined || codeRaw === null || !Number.isFinite(Number(codeRaw))) {
    return 'B 站收藏夹接口响应缺少业务码';
  }
  if (Number(codeRaw) !== 0) {
    return '';
  }
  const dataRaw = root['data'];
  if (dataRaw === undefined || dataRaw === null || typeof dataRaw !== 'object' || Array.isArray(dataRaw)) {
    return 'B 站收藏夹接口响应缺少有效的 data 对象';
  }
  const data = dataRaw as Record<string, Object>;
  const hasMoreRaw = data['has_more'];
  if (typeof hasMoreRaw !== 'boolean') {
    return 'B 站收藏夹接口响应缺少布尔 has_more 字段';
  }
  const hasMore = hasMoreRaw as boolean;
  const mediasRaw = data['medias'];
  if (mediasRaw === undefined || mediasRaw === null) {
    // 仅合法空收藏夹允许省略/为 null 的 medias：无后续页，且有效计数字段
    // 明确为 0。缺失/非法/负数计数无法证明收藏夹为空，必须拒绝。
    if (hasMore) {
      return 'B 站收藏夹接口响应缺少媒体列表 medias';
    }
    const totalCount = favMediaCountOf(data);
    if (totalCount === null) {
      return 'B 站收藏夹接口响应缺少有效计数，无法确认空收藏夹';
    }
    if (totalCount > 0) {
      return 'B 站收藏夹接口响应缺少媒体列表 medias';
    }
    return '';
  }
  if (!Array.isArray(mediasRaw)) {
    return 'B 站收藏夹接口响应的 medias 不是数组';
  }
  return '';
}

/** 有效非负计数（数字或数字字符串）；缺失/非法/负数返回 null，不伪装成 0。 */
function validFavCount(raw: Object | undefined): number | null {
  if (raw === undefined || raw === null) {
    return null;
  }
  if (typeof raw === 'number') {
    const value = raw as number;
    return Number.isFinite(value) && value >= 0 ? value : null;
  }
  if (typeof raw === 'string') {
    const text = (raw as string).trim();
    if (text.length === 0) {
      return null;
    }
    const value = Number(text);
    return Number.isFinite(value) && value >= 0 ? value : null;
  }
  return null;
}

/** media_count（info 内）优先，其次 count；取不到有效计数返回 null。 */
function favMediaCountOf(data: Record<string, Object>): number | null {
  const infoRaw = data['info'];
  if (infoRaw !== undefined && infoRaw !== null && typeof infoRaw === 'object' && !Array.isArray(infoRaw)) {
    const fromInfo = validFavCount((infoRaw as Record<string, Object>)['media_count']);
    if (fromInfo !== null) {
      return fromInfo;
    }
  }
  return validFavCount(data['count']);
}
