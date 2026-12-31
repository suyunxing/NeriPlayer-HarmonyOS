// SPDX-License-Identifier: GPL-3.0
// Ported from the Android upstream project NeriPlayer (github.com/cwuom/NeriPlayer):
// BiliSongResolver.kt (buildBiliPartSong / parseBiliPartMetadata / selectBiliPlaybackPage)
// and ExploreScreen.shouldShowBiliPartsPicker.

import { SongItem } from '../model/SongItem';
import { MusicPlatform } from '../model/MusicPlatform';
import { BiliVideoInfo, BiliVideoPage } from './BiliApi';

/** 分 P 标题/艺人解析结果。 */
export class BiliPartMetadata {
  title: string = '';
  artist: string = '';
}

/** 分 P 选择面板的一行（经 JSON 传递，避免 @Prop 直接传类数组）。 */
export class BiliPartRow {
  page: number = 0;
  cid: number = 0;
  title: string = '';
  durationMs: number = 0;
}

function isDigit(ch: string): boolean {
  return ch >= '0' && ch <= '9';
}

function isSpaceChar(ch: string): boolean {
  return ch === ' ' || ch === '\t' || ch === '\n' || ch === '\r' || ch === '\u3000';
}

/**
 * 分 P 元数据解析（Android parseBiliPartMetadata 直译）：
 * 剥去「1. 」序号前缀；仅当存在恰好一个「空白 - 空白」分隔符时拆成标题/艺人，
 * 其余情况保留整段标题并回退 UP 主名。分隔符支持 - / – / —。
 */
export function parseBiliPartMetadata(part: string, fallbackArtist: string): BiliPartMetadata {
  const out = new BiliPartMetadata();
  const raw = part.trim();
  let normalized = raw;
  let digits = 0;
  while (digits < raw.length && isDigit(raw.charAt(digits))) {
    digits++;
  }
  if (digits > 0 && digits < raw.length && raw.charAt(digits) === '.') {
    let after = digits + 1;
    while (after < raw.length && isSpaceChar(raw.charAt(after))) {
      after++;
    }
    const stripped = raw.substring(after).trim();
    if (stripped.length > 0) {
      normalized = stripped;
    }
  }
  out.title = normalized;
  out.artist = fallbackArtist;
  const separators: number[] = [];
  for (let i = 1; i < normalized.length - 1; i++) {
    const ch = normalized.charAt(i);
    if ((ch === '-' || ch === '–' || ch === '—')
      && isSpaceChar(normalized.charAt(i - 1)) && isSpaceChar(normalized.charAt(i + 1))) {
      separators.push(i);
    }
  }
  if (separators.length !== 1) {
    return out;
  }
  const separator = separators[0];
  const title = normalized.substring(0, separator).trim();
  const artist = normalized.substring(separator + 1).trim();
  if (title.length === 0 || artist.length === 0) {
    return out;
  }
  out.title = title;
  out.artist = artist;
  return out;
}

/** 分 P 专辑标记（与 Android buildBiliSongAlbum 同形：Bilibili|cid|bvid）。 */
export function buildBiliPartAlbum(cid: number, bvid: string): string {
  return `Bilibili|${cid}|${bvid}`;
}

/**
 * 分 P 歌曲构造：audioId 沿用鸿蒙既有约定（bvid），subAudioId 存 cid 供取流
 * 精确选页；album 写入 Bilibili|cid|bvid 与 Android 同步数据兼容。
 */
export function buildBiliPartSong(page: BiliVideoPage, info: BiliVideoInfo, coverUrl: string): SongItem {
  const fallbackArtist = info.ownerName.length > 0 ? info.ownerName : 'Bilibili';
  const meta = parseBiliPartMetadata(page.title, fallbackArtist);
  const song = new SongItem(
    info.aid,
    meta.title,
    meta.artist,
    buildBiliPartAlbum(page.cid, info.bvid),
    0,
    page.durationMs,
    coverUrl,
    '',
    MusicPlatform.BILIBILI
  );
  song.channelId = 'bilibili';
  song.audioId = info.bvid;
  song.subAudioId = `${page.cid}`;
  return song;
}

/** 把整视频的全部分 P 映射成可播放队列。 */
export function buildBiliPartSongs(info: BiliVideoInfo, coverUrl: string): SongItem[] {
  const songs: SongItem[] = [];
  for (const page of info.pages) {
    if (page.cid > 0) {
      songs.push(buildBiliPartSong(page, info, coverUrl));
    }
  }
  return songs;
}

function positiveCidText(text: string): number {
  const trimmed = text.trim();
  if (trimmed.length === 0) {
    return 0;
  }
  for (let i = 0; i < trimmed.length; i++) {
    if (!isDigit(trimmed.charAt(i))) {
      return 0;
    }
  }
  const value = Number(trimmed);
  return Number.isSafeInteger(value) && value > 0 ? value : 0;
}

/** B 站歌曲所属分 P 的 cid：显式 subAudioId 优先，否则回退 album 第 2 段。 */
export function bilibiliCidOf(song: SongItem): number {
  if (song.platform !== MusicPlatform.BILIBILI && song.channelId.toLowerCase() !== 'bilibili') {
    return 0;
  }
  const explicit = positiveCidText(song.subAudioId);
  if (explicit > 0) {
    return explicit;
  }
  const first = song.album.indexOf('|');
  if (first < 0) {
    return 0;
  }
  const rest = song.album.substring(first + 1);
  const next = rest.indexOf('|');
  return positiveCidText(next >= 0 ? rest.substring(0, next) : rest);
}

/**
 * 是否需要在点击时先查询视频分 P：仅 B 站整视频歌曲（尚无 cid）需要；
 * 已是具体分 P 的歌曲直接播放，避免重复嗅探。
 */
export function shouldOpenBiliPartsPicker(song: SongItem): boolean {
  if (song.platform !== MusicPlatform.BILIBILI) {
    return false;
  }
  if (song.audioId.trim().length === 0) {
    return false;
  }
  return bilibiliCidOf(song) <= 0;
}

/**
 * 按链接给出的 cid / 页码定位分 P 下标；显式指定但未命中时返回 -1
 * （不静默改播其它分 P），都未指定时返回首个分 P。
 */
export function selectBiliPartIndex(pages: BiliVideoPage[], preferredCid: number, preferredPage: number): number {
  if (preferredCid > 0) {
    for (let i = 0; i < pages.length; i++) {
      if (pages[i].cid === preferredCid) {
        return i;
      }
    }
    return -1;
  }
  if (preferredPage > 0) {
    for (let i = 0; i < pages.length; i++) {
      if (pages[i].page === preferredPage) {
        return i;
      }
    }
    return -1;
  }
  return pages.length > 0 ? 0 : -1;
}

/** 将分 P 列表序列化为面板可消费的 JSON（仅保留面板需要的字段）。 */
export function encodeBiliPartRows(pages: BiliVideoPage[]): string {
  const rows: BiliPartRow[] = [];
  for (const page of pages) {
    const row = new BiliPartRow();
    row.page = page.page;
    row.cid = page.cid;
    row.title = page.title;
    row.durationMs = page.durationMs;
    rows.push(row);
  }
  return JSON.stringify(rows);
}

/**
 * 分 P 探测的异步意图守卫：任何新的播放动作（全部播放/随机播放/点选分 P/另一行）
 * 或新一轮搜索结果都调用 next() 推进代号；探测 await 返回后用 isCurrent(token)
 * 判断是否仍是最新意图，过期探测直接丢弃——避免旧探测在更新的播放/搜索之后
 * 打开旧视频面板或回退播放覆盖新操作。
 */
export class BiliPlayIntentGuard {
  private seq: number = 0;

  /** 领取新代号并使此前所有代号失效。 */
  next(): number {
    this.seq += 1;
    return this.seq;
  }

  /** 当前最新代号（不推进）。 */
  current(): number {
    return this.seq;
  }

  /** 代号是否仍是最新：false 表示期间发生过更新的播放/搜索意图。 */
  isCurrent(token: number): boolean {
    return token === this.seq;
  }
}

/** Shared by favorites, series/seasons and uploads. A single filtered page can
 * be empty, but repeated no-progress responses must not stall playback.
 * false means the caller should disclose a partial queue, unless cancelled. */
export async function prefetchBiliPlayback(
  guard: BiliPlayIntentGuard,
  intent: number,
  hasMore: () => boolean,
  songCount: () => number,
  requestPage: () => Promise<boolean>
): Promise<boolean> {
  const maxPages = 50;
  let stalled = 0;
  for (let i = 0; i < maxPages && guard.isCurrent(intent) && hasMore(); i++) {
    const before = songCount();
    if (!(await requestPage()) || !guard.isCurrent(intent)) {
      return false;
    }
    stalled = songCount() > before ? 0 : stalled + 1;
    if (stalled >= 2) {
      break;
    }
  }
  return guard.isCurrent(intent) && !hasMore();
}

/** 解析 encodeBiliPartRows 的结果；损坏/空串返回空数组。 */
export function decodeBiliPartRows(json: string): BiliPartRow[] {
  const rows: BiliPartRow[] = [];
  if (json.length === 0) {
    return rows;
  }
  try {
    const parsed = JSON.parse(json) as Object[];
    for (const entry of parsed) {
      const item = entry as Record<string, Object>;
      const row = new BiliPartRow();
      row.page = Number(item['page'] ?? 0);
      row.cid = Number(item['cid'] ?? 0);
      row.title = String(item['title'] ?? '');
      row.durationMs = Number(item['durationMs'] ?? 0);
      rows.push(row);
    }
  } catch (_error) {
    return [];
  }
  return rows;
}
