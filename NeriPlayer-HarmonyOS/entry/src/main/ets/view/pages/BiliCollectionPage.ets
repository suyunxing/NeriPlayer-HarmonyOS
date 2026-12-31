// SPDX-License-Identifier: GPL-3.0
// Ported from the Android upstream project NeriPlayer (github.com/cwuom/NeriPlayer),
// commits e95b2ef9 (collection/series archives) and 507c22d7 (uploader
// write-back for archive lists).

import { promptAction } from '@kit.ArkUI';
import { SongItem } from '../../model/SongItem';
import { BiliApi } from '../../network/BiliApi';
import {
  BiliCollectionArchiveItem,
  biliArchiveItemToSongItem
} from '../../network/BiliUploaderSpace';
import { PlayerManager } from '../../player/PlayerManager';
import { Theme } from '../Theme';
import { AccentScheme } from '../theme/AccentScheme';
import {
  BiliPlayIntentGuard,
  prefetchBiliPlayback,
  buildBiliPartSongs,
  encodeBiliPartRows,
  shouldOpenBiliPartsPicker
} from '../../network/BiliPartSupport';
import { SongRow } from '../components/SongRow';
import { BiliPartsSheetContent } from '../components/BiliPartsSheet';
import { SongListDataSource } from '../components/SongListDataSource';
import { EmptyState, LoadingState } from '../components/Ui';
import { Router } from '../Router';
import { PlaylistHeader, HeaderPill } from '../components/PlaylistHeader';
import { HdsNavDestination } from '@kit.UIDesignKit';
import { subPageTitleBar, SubPageBottomFade, SUB_TITLEBAR_SPACE_VP, SUB_BOTTOM_CLEARANCE_VP } from '../components/HdsSubPage';

/**
 * Bilibili collection (合集, seasons_archives_list) and series (系列,
 * x/series/archives) detail: header + paged video list with play/shuffle.
 * Archives carry no uploader name, so after the first page the owner is
 * resolved via acc/info and written back onto every row (upstream 507c22d7).
 */
@Component
export struct BiliCollectionPage {
  /** MainShell pageMap 传入：JSON { kind: 'collection'|'series', id, mid, title? }。 */
  @Prop collectionParam: string = '';
  @StorageProp('player.coverScheme') coverScheme: AccentScheme = AccentScheme.neutralFallback();
  @StorageProp('ui.bottomLiftVp') bottomLift: number = Theme.bottomBarLift();
  @StorageProp('ui.topInsetVp') topInset: number = 0;
  @Watch('onSongsChanged') @State songs: SongItem[] = [];
  @State totalCount: number = 0;
  @State coverUrl: string = '';
  @State headerTitle: string = '';
  @State loading: boolean = true;
  @State loadingMore: boolean = false;
  @State preparingPlay: boolean = false;
  @State loadError: string = '';
  /** B 站多 P 视频的分 P 选择面板（点击单行视频时按需加载）。 */
  @State partsSheetOpen: boolean = false;
  @State partsTitle: string = '';
  @State partsPagesJson: string = '';
  private partsSongs: SongItem[] = [];
  /** 在途分 P 探测的意图代号（0=无）；与 playIntent 绑定，旧探测作废后锁自动失效。 */
  private sniffingToken: number = 0;
  /** 播放意图代号：所有播放入口（全部播放/随机播放/行点击/选分 P）都会推进，旧探测失效。 */
  private playIntent: BiliPlayIntentGuard = new BiliPlayIntentGuard();
  /** 供 HdsNavDestination.bindToScrollable 绑定的列表控制器。 */
  private scroller: Scroller = new Scroller();
  private songsDs: SongListDataSource = new SongListDataSource();
  /** 原始归档条目：UP 名回填后由此重映射歌曲行，不重复请求。 */
  private items: BiliCollectionArchiveItem[] = [];
  private seenBvids: Set<string> = new Set();
  private page: number = 1;
  private hasMore: boolean = false;
  private uploaderName: string = '';
  private uploaderResolved: boolean = false;
  private lastPageError: string = '';
  /** In-flight next-page fetch shared by manual loadMore and auto ensureAllLoaded. */
  private pageInFlight: Promise<boolean> | null = null;

  onSongsChanged(): void {
    this.songsDs.reset(this.songs);
  }

  private paramField(field: string): string {
    try {
      const raw = JSON.parse(this.collectionParam) as Record<string, Object>;
      return String(raw[field] ?? '');
    } catch (_error) {
      return '';
    }
  }

  private collectionId(): number {
    return Number(this.paramField('id'));
  }

  private ownerMid(): number {
    return Number(this.paramField('mid'));
  }

  private isSeries(): boolean {
    return this.paramField('kind') === 'series';
  }

  private remapSongs(): void {
    this.songs = this.items.map((item: BiliCollectionArchiveItem): SongItem =>
      biliArchiveItemToSongItem(item, this.uploaderName));
  }

  async aboutToAppear(): Promise<void> {
    await this.reload();
  }

  private async reload(): Promise<void> {
    if (this.collectionId() <= 0 || this.ownerMid() <= 0) {
      this.loadError = '无效的合集/系列链接';
      this.loading = false;
      return;
    }
    this.loading = true;
    this.loadError = '';
    this.page = 1;
    this.items = [];
    this.seenBvids = new Set<string>();
    try {
      if (this.isSeries()) {
        const first = await BiliApi.getSeriesArchives(this.ownerMid(), this.collectionId(), 1);
        this.appendArchiveItems(first.items);
        this.totalCount = first.total;
        this.hasMore = first.hasMore;
      } else {
        const first = await BiliApi.getCollectionArchives(this.ownerMid(), this.collectionId(), 1);
        this.appendArchiveItems(first.items);
        this.totalCount = first.meta.total;
        this.coverUrl = first.meta.coverUrl;
        this.headerTitle = first.meta.title;
        this.hasMore = first.hasMore;
      }
      this.remapSongs();
      if (this.items.length === 0 && this.totalCount === 0) {
        this.loadError = this.isSeries() ? '该系列没有视频' : '该合集没有视频';
      }
    } catch (error) {
      const e = error as Error;
      this.loadError = `加载失败：${e.message}`;
    }
    this.loading = false;
    this.resolveUploaderName();
  }

  /**
   * 系列/合集接口不返回 UP 主名，头部与行内艺人统一由 acc/info 补齐
   * （上游 resolveMissingArchiveUploader）：失败静默，行内回退 Bilibili。
   */
  private async resolveUploaderName(): Promise<void> {
    if (this.uploaderResolved) {
      return;
    }
    this.uploaderResolved = true;
    try {
      const profile = await BiliApi.getUploaderProfile(this.ownerMid());
      const name = profile.name.trim();
      if (name.length > 0 && this.items.length > 0) {
        this.uploaderName = name;
        this.remapSongs();
      }
    } catch (_error) {
      // 合集/系列可匿名访问而 acc/info 可能被风控拦下，保持回退名。
    }
  }

  private appendArchiveItems(items: BiliCollectionArchiveItem[]): void {
    for (const item of items) {
      if (item.bvid.length === 0 || this.seenBvids.has(item.bvid)) {
        continue;
      }
      this.seenBvids.add(item.bvid);
      this.items.push(item);
    }
  }

  /**
   * Fetches and merges one next page without writing full-page loadError
   * (a failed page > 1 must not replace the loaded list with an error view).
   */
  private async loadOneMorePage(): Promise<boolean> {
    if (!this.hasMore) {
      return true;
    }
    try {
      if (this.isSeries()) {
        const next = await BiliApi.getSeriesArchives(this.ownerMid(), this.collectionId(), this.page + 1);
        this.page += 1;
        this.hasMore = next.hasMore;
        this.appendArchiveItems(next.items);
      } else {
        const next = await BiliApi.getCollectionArchives(this.ownerMid(), this.collectionId(), this.page + 1);
        this.page += 1;
        this.hasMore = next.hasMore;
        this.appendArchiveItems(next.items);
      }
      this.remapSongs();
      return true;
    } catch (error) {
      this.lastPageError = (error as Error).message;
      return false;
    }
  }

  /**
   * Single-flight next-page fetch: manual loadMore() and auto ensureAllLoaded()
   * share the same in-flight promise so the same page is never requested twice.
   */
  private requestNextPage(): Promise<boolean> {
    if (this.pageInFlight !== null) {
      return this.pageInFlight;
    }
    if (!this.hasMore) {
      return Promise.resolve(true);
    }
    const task: Promise<boolean> = this.loadOneMorePage().then((ok: boolean): boolean => {
      this.pageInFlight = null;
      return ok;
    });
    this.pageInFlight = task;
    return task;
  }

  private async loadMore(): Promise<void> {
    if (!this.hasMore || this.loadingMore || this.loading || this.preparingPlay) {
      return;
    }
    this.loadingMore = true;
    try {
      const ok = await this.requestNextPage();
      if (!ok && !this.preparingPlay) {
        promptAction.openToast({ message: `加载更多失败：${this.lastPageError}` });
      }
    } finally {
      this.loadingMore = false;
    }
  }

  /** Pre-play pagination completion bound to the play intent token. */
  private async ensureAllLoaded(intent: number): Promise<void> {
    this.preparingPlay = true;
    try {
      const complete = await prefetchBiliPlayback(this.playIntent, intent,
        () => this.hasMore, () => this.songs.length, () => this.requestNextPage());
      if (!complete && this.playIntent.isCurrent(intent)) {
        promptAction.openToast({ message: $r('app.string.bili_play_partial', this.songs.length) });
      }
    } finally {
      // A cancelled request can finish after the next intent has acquired the lock.
      if (this.playIntent.isCurrent(intent)) {
        this.preparingPlay = false;
      }
    }
  }

  private nextPlayIntent(): number {
    this.preparingPlay = false;
    return this.playIntent.next();
  }

  private async playAll(shuffle: boolean): Promise<void> {
    if (this.preparingPlay) {
      return;
    }
    if (this.songs.length === 0) {
      return;
    }
    // 新的播放意图：尚未返回的行点击分 P 探测立即失效（旧探测不弹面板/不覆盖播放）。
    const intent = this.nextPlayIntent();
    await this.ensureAllLoaded(intent);
    if (!this.playIntent.isCurrent(intent)) {
      return;
    }
    const songs = this.songs;
    const startIndex = PlayerManager.resolveShuffleStartIndex(songs, shuffle);
    PlayerManager.setShuffle(shuffle);
    PlayerManager.playPlaylist(songs, startIndex);
    Router.push(Router.NOW_PLAYING);
  }

  /** 点击视频：B 站整视频先查分 P（>1 弹分 P 面板，队列=该视频全部分 P）；否则原路径。 */
  /** 是否已有仍有效（未被新播放意图作废）的分 P 探测在途。 */
  private probingParts(): boolean {
    return this.sniffingToken !== 0 && this.playIntent.isCurrent(this.sniffingToken);
  }

  private async playSongAt(index: number): Promise<void> {
    const song = this.songs[index];
    if (song === undefined) {
      return;
    }
    if (this.probingParts()) {
      return;
    }
    // 领取当前播放意图代号：探测等待期间若用户点「全部播放/随机播放」或选分 P，
    // 代号推进，本次探测返回后直接丢弃，不再开面板或回退播放覆盖新操作。
    const intent = this.nextPlayIntent();
    const songs = this.songs;
    if (!shouldOpenBiliPartsPicker(song)) {
      PlayerManager.playPlaylist(songs, index);
      Router.push(Router.NOW_PLAYING);
      return;
    }
    this.sniffingToken = intent;
    try {
      const info = await BiliApi.getVideoInfo(song.audioId);
      if (!this.playIntent.isCurrent(intent)) {
        return;
      }
      if (info.pages.length > 1) {
        const partSongs = buildBiliPartSongs(info, song.effectiveCoverUrl);
        if (partSongs.length > 1) {
          this.partsTitle = info.title.length > 0 ? info.title : song.displayName;
          this.partsPagesJson = encodeBiliPartRows(info.pages);
          this.partsSongs = partSongs;
          this.partsSheetOpen = true;
          return;
        }
      }
    } catch (_error) {
      // wbi/view 失败（风控/弱网）退回原播放路径，不阻断点歌。
    } finally {
      // 只有仍持有当前探测锁时才释放：旧探测的 finally 不能清掉新探测的锁。
      if (this.sniffingToken === intent) {
        this.sniffingToken = 0;
      }
    }
    if (!this.playIntent.isCurrent(intent)) {
      return;
    }
    if (songs[index] !== undefined) {
      PlayerManager.playPlaylist(songs, index);
      Router.push(Router.NOW_PLAYING);
    }
  }

  private playPickedPart(index: number): void {
    this.partsSheetOpen = false;
    if (index < 0 || index >= this.partsSongs.length) {
      return;
    }
    this.nextPlayIntent();
    PlayerManager.playPlaylist(this.partsSongs, index);
    Router.push(Router.NOW_PLAYING);
  }

  @Builder
  partsSheetBuilder() {
    BiliPartsSheetContent({
      title: this.partsTitle,
      pagesJson: this.partsPagesJson,
      onPick: (index: number): void => {
        this.playPickedPart(index);
      }
    })
  }
  private title(): string {
    if (this.headerTitle.length > 0) {
      return this.headerTitle;
    }
    const fromParam = this.paramField('title');
    if (fromParam.length > 0) {
      return fromParam;
    }
    return this.isSeries() ? 'B 站系列' : 'B 站合集';
  }

  private schemeBg(dark: boolean): string {
    return Theme.background(dark);
  }

  build() {
    // 结构同 BiliFavPage：头部（PlaylistHeader 复用合集封面）与视频列表并入
    // 同一个 List，滚动穿到标题栏下方被渐变模糊覆盖。
    HdsNavDestination() {
      Stack() {
        if (this.loading) {
          Column() {
            LoadingState()
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .backgroundColor(this.schemeBg(Theme.isDark()))
        } else if (this.loadError.length > 0) {
          Column() {
            EmptyState({ icon: '⚠', title: '加载失败', subtitle: this.loadError })
            Button('重试')
              .height(40)
              .fontSize(13)
              .backgroundColor(Theme.primary(Theme.isDark()))
              .onClick(() => this.reload())
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .backgroundColor(this.schemeBg(Theme.isDark()))
        } else {
          List({ scroller: this.scroller, space: 1 }) {
            ListItem() {
              Column().height(this.topInset + SUB_TITLEBAR_SPACE_VP)
            }
            ListItem() {
              Column() {
                PlaylistHeader({
                  coverUrl: this.coverUrl,
                  title: this.title(),
                  subtitle: `${this.isSeries() ? '系列' : '合集'} · ${this.totalCount > 0 ? this.totalCount : this.songs.length} 条`
                }) {
                  HeaderPill({
                    label: this.preparingPlay ? '正在加载全部歌曲…' : '全部播放',
                    filled: true,
                    onTap: (): void => { void this.playAll(false); }
                  })
                  HeaderPill({
                    label: this.preparingPlay ? '正在加载全部歌曲…' : '随机播放',
                    onTap: (): void => { void this.playAll(true); }
                  })
                }
              }
              .padding({ bottom: 10 })
            }

            if (this.songs.length === 0) {
              ListItem() {
                EmptyState({
                  icon: '📺',
                  title: this.isSeries() ? '系列为空' : '合集为空',
                  subtitle: '没有可播放的视频'
                })
              }
            } else {
              LazyForEach(this.songsDs, (song: SongItem, index: number) => {
                ListItem() {
                  SongRow({
                    songJson: song.toJson(),
                    index: index,
                    onPlay: () => {
                      this.playSongAt(index);
                    }
                  })
                }
              }, (song: SongItem, index: number) => `${index}_${song.platform}_${song.audioId}`)
              if (this.hasMore) {
                ListItem() {
                  Column({ space: 6 }) {
                    if (this.loadingMore) {
                      LoadingState()
                    } else {
                      Button('加载更多')
                        .height(40)
                        .fontSize(13)
                        .backgroundColor(Theme.surfaceVariant(Theme.isDark()))
                        .fontColor(Theme.textPrimary(Theme.isDark()))
                        .onClick(() => this.loadMore())
                    }
                  }
                  .width('100%')
                  .padding(14)
                  .alignItems(HorizontalAlign.Center)
                }
              }
              ListItem() {
                Column().height(this.bottomLift + SUB_BOTTOM_CLEARANCE_VP)
              }
            }
          }
          .layoutWeight(1)
          .scrollBar(BarState.Off)
          .width('100%')
          .padding({ left: 14, right: 14 })
          .onReachEnd(() => this.loadMore())
          .cachedCount(3, true)
          .clip(false)
          .backgroundColor(this.schemeBg(Theme.isDark()))
        }

        SubPageBottomFade()
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.schemeBg(Theme.isDark()))
      .bindSheet($$this.partsSheetOpen, this.partsSheetBuilder(), {
        detents: [SheetSize.MEDIUM, SheetSize.LARGE],
        dragBar: true,
        showClose: false,
        onDisappear: () => {
          this.partsSheetOpen = false;
        }
      })
    }
    .titleBar(subPageTitleBar(this.title()))
    .bindToScrollable([this.scroller])
    .backgroundColor(Color.Transparent)
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .onWillHide(() => {
      this.nextPlayIntent();
    })
    .onWillDisappear(() => {
      // 离开页面即作废未返回的分 P 探测：旧请求返回后不得再弹面板或覆盖当前播放。
      this.nextPlayIntent();
      Router.notifyReturned();
    })
  }
}
