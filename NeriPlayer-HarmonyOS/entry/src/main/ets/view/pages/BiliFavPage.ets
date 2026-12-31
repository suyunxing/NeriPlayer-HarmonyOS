// SPDX-License-Identifier: GPL-3.0

import { promptAction } from '@kit.ArkUI';
import { SongItem } from '../../model/SongItem';
import { MusicPlatform } from '../../model/MusicPlatform';
import { PlaylistSyncSource, SOURCE_SYNC_MODE_APPEND } from '../../sourcesync/SourceSyncModels';
import { PlaylistImportDialog } from '../components/PlaylistImportDialog';
import { importPlaylistSelection } from '../components/PlaylistImportActions';

import { BiliApi } from '../../network/BiliApi';
import { BiliFavFolderSummary, BiliFavMedia, biliFavMediaToSongItem } from '../../network/BiliFavParser';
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
 * Bilibili favorite-folder detail: header + paged video list (loads more on
 * reach-end), play/shuffle, and one-shot full import into a local playlist.
 */
@Component
export struct BiliFavPage {
  /**
   * S5: 订阅封面配色。Theme.*() 读 AppStorage 是无跟踪调用（M7.4），换歌后
   * 坐在本页的组件不会重建；有了这个成员并在 build 里经 schemeBg() 直读，
   * scheme 一发布本页就随新配色重染。
   */
  @StorageProp('player.coverScheme') coverScheme: AccentScheme = AccentScheme.neutralFallback();
  /** 由 MainShell 的 navDestination builder 从路由参数传入。 */
  @Prop favParam: string = '';
  @StorageProp('ui.bottomLiftVp') bottomLift: number = Theme.bottomBarLift();
  /** 状态栏避让（util/WindowMetrics.ets 发布）；内容根从 y=0 起，让位 = topInset + 56。 */
  @StorageProp('ui.topInsetVp') topInset: number = 0;
  @State info: BiliFavFolderSummary | null = null;
  @Watch('onSongsChanged') @State songs: SongItem[] = [];
  @State totalCount: number = 0;
  @State loading: boolean = true;
  @State loadingMore: boolean = false;
  @State preparingPlay: boolean = false;
  @State loadError: string = '';
  @State importing: boolean = false;
  @State showImportDialog: boolean = false;
  @State importName: string = '';
  /** B 站多 P 视频的分 P 选择面板（点击单行视频时按需加载）。 */
  @State partsSheetOpen: boolean = false;
  @State partsTitle: string = '';
  @State partsPagesJson: string = '';
  private partsSongs: SongItem[] = [];
  /** 在途分 P 探测的意图代号（0=无）；与 playIntent 绑定，旧探测作废后锁自动失效。 */
  private sniffingToken: number = 0;
  /** 播放意图代号：所有播放入口（全部播放/随机播放/行点击/选分 P）都会推进，旧探测失效。 */
  private playIntent: BiliPlayIntentGuard = new BiliPlayIntentGuard();
  /** 供 HdsNavDestination.bindToScrollable 绑定的收藏夹列表控制器。 */
  private scroller: Scroller = new Scroller();

  /**
   * 列表走 LazyForEach 按需建行（收藏夹可上千条，进场不再一次性建满全部行）。
   * @State songs 整体重赋值时由 @Watch 同步进数据源（首页加载与 loadMore 追加
   * 都走 appendItems 的整体重赋值）。
   */
  private songsDs: SongListDataSource = new SongListDataSource();

  onSongsChanged(): void {
    this.songsDs.reset(this.songs);
  }

  private page: number = 1;
  private hasMore: boolean = false;
  private seenBvids: Set<string> = new Set();
  private lastPageError: string = '';
  /** In-flight next-page fetch shared by manual loadMore and auto ensureAllLoaded. */
  private pageInFlight: Promise<boolean> | null = null;

  private mediaId(): number {
    const id = Number(this.favParam);
    return Number.isFinite(id) && id > 0 ? Math.floor(id) : 0;
  }

  async aboutToAppear(): Promise<void> {
    await this.reload();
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
  private async reload(): Promise<void> {
    if (this.mediaId() <= 0) {
      this.loadError = '无效的收藏夹链接';
      this.loading = false;
      return;
    }
    this.loading = true;
    this.loadError = '';
    try {
      const first = await BiliApi.getFavFolderPage(this.mediaId(), 1);
      this.info = first.info;
      this.totalCount = first.totalCount;
      this.hasMore = first.hasMore;
      this.page = 1;
      this.seenBvids = new Set<string>();
      this.appendItems(first.items.map((media) => biliFavMediaToSongItem(media)));
      if (first.totalCount === 0 && first.items.length === 0 && first.info === null) {
        this.loadError = '收藏夹为空或未登录（Cookie 可能已失效）';
      }
    } catch (error) {
      const e = error as Error;
      this.loadError = `收藏夹加载失败：${e.message}`;
    }
    this.loading = false;
  }

  private appendItems(items: SongItem[]): void {
    const next: SongItem[] = this.songs.slice(0, this.songs.length);
    for (const song of items) {
      const sub = song.subAudioId.trim();
      const baseKey = song.audioId.length > 0 ? song.audioId : song.name;
      const key = sub.length > 0 ? `${baseKey}_${sub}` : baseKey;
      if (this.seenBvids.has(key)) {
        continue;
      }
      this.seenBvids.add(key);
      next.push(song);
    }
    this.songs = next;
  }

  /**
   * Fetches and merges one next page. Caller owns loadingMore/preparingPlay
   * serialization; failure is reported via return value + lastPageError and
   * never flips the page into the full-screen loadError state.
   */
  private async loadOneMorePage(): Promise<boolean> {
    if (!this.hasMore) {
      return true;
    }
    try {
      const next = await BiliApi.getFavFolderPage(this.mediaId(), this.page + 1);
      this.page += 1;
      this.hasMore = next.hasMore;
      this.appendItems(next.items.map((media) => biliFavMediaToSongItem(media)));
      return true;
    } catch (error) {
      this.lastPageError = (error as Error).message;
      return false;
    }
  }

  /**
   * Single-flight next-page fetch: manual loadMore() and auto ensureAllLoaded()
   * share the same in-flight promise so the same page is never requested twice
   * (overlapping requests would double-increment page and skip a page).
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

  /**
   * Pre-play pagination completion: avoids starting shuffle over only the
   * first loaded page while later pages stay missing. Reuses any in-flight
   * manual page request instead of polling and starting an overlapping fetch;
   * bound to playIntent so leaving the page or another action cancels it.
   */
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
      promptAction.openToast({ message: '收藏夹为空' });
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
  }

  private openImportDialog(): void {
    if (this.importing || this.mediaId() <= 0) {
      return;
    }
    const info = this.info;
    this.importName = info !== null && info.title.length > 0 ? info.title : 'B 站收藏夹';
    this.showImportDialog = true;
  }

  private async confirmImport(targetId: string, name: string, bind: boolean): Promise<void> {
    if (this.importing) {
      return;
    }
    const trimmed = name.trim();
    if (targetId.length === 0 && trimmed.length === 0) {
      this.getUIContext().getPromptAction().openToast({ message: '请输入歌单名称' });
      return;
    }
    this.importing = true;
    try {
      const collection = await BiliApi.getAllFavFolderItemsResult(this.mediaId());
      if (!collection.isComplete()) {
        // 412 中止或分页失败时绝不静默导入不完整快照。
        if (collection.riskControl) {
          throw new Error('B 站风控限制（HTTP 412），请稍后再试或切换网络');
        }
        throw new Error(`收藏夹有 ${collection.missingPages} 页未拉取成功，请稍后重试`);
      }
      const mediaItems = collection.items;
      const songs: SongItem[] = mediaItems.map((media: BiliFavMedia): SongItem => biliFavMediaToSongItem(media));
      const source = new PlaylistSyncSource(MusicPlatform.BILIBILI, String(this.mediaId()),
        this.info?.title ?? this.importName, SOURCE_SYNC_MODE_APPEND);
      const result = await importPlaylistSelection(targetId, trimmed, bind, source, songs);
      this.getUIContext().getPromptAction().openToast({ message: bind ?
        $r('app.string.playlist_import_bound_done', result.playlistName, result.addedCount) :
        $r('app.string.playlist_import_done', result.playlistName, result.addedCount) });
      this.showImportDialog = false;
      Router.notifyReturned();
    } catch (error) {
      this.getUIContext().getPromptAction().openToast({
        message: $r('app.string.playlist_import_failed', (error as Error).message)
      });
    } finally {
      this.importing = false;
    }
  }


  /** build 里直读被跟踪成员注册依赖；颜色本身仍由 Theme 统一决策。 */
  private schemeBg(dark: boolean): string {
    const hasScheme = this.coverScheme.light.background.length > 0;
    return hasScheme ? Theme.background(dark) : Theme.background(dark);
  }

  build() {
    // 标题栏（返回 + 收藏夹名）由 HdsNavDestination 承载；收藏夹头图、视频列
    // 表与「加载更多」并入同一个 List，滚动时整页内容穿到标题栏下方被
    // GRADIENT_BLUR 渐变模糊覆盖（同首页外壳）。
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
          // 顶部让位标题栏：让位量随内容滚走（同首页 Tab 页 padding top 56）。
          ListItem() {
            Column().height(this.topInset + SUB_TITLEBAR_SPACE_VP)
          }
            ListItem() {
              Column() {
                PlaylistHeader({
                  coverUrl: this.info !== null ? this.info.coverUrl : '',
                  title: this.info !== null && this.info.title.length > 0 ? this.info.title : 'B 站收藏夹',
                  subtitle: this.totalCount > 0
                    ? `Bilibili · ${this.totalCount} 条`
                    : `Bilibili · ${this.songs.length} 条`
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
                  HeaderPill({
                    label: '导入',
                    onTap: (): void => this.openImportDialog()
                  })
                }
              }
              .padding({ bottom: 10 })
            }

            if (this.songs.length === 0) {
              ListItem() {
                EmptyState({ icon: '📺', title: '收藏夹为空', subtitle: '该收藏夹没有可播放的视频' })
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
              // key 含 index：追加/重排后行内缓存的 index（序号徽标、onPlay 定位）
              // 会过期，靠 key 变化强制重建受影响行。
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
              // 尾部让位：列表延伸进底部手势条区后，末条视频滚过渐变遮罩仍可停稳。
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
          // 官方开发实例：穿透到标题栏下方的列表项预加载，避免滚入区域闪空。
          .cachedCount(3, true)
          .clip(false)
          .backgroundColor(this.schemeBg(Theme.isDark()))
        }

        SubPageBottomFade()

        if (this.showImportDialog) {
          PlaylistImportDialog({
            suggestedName: this.importName,
            itemCount: this.totalCount,
            importing: this.importing,
            onCancel: (): void => { this.showImportDialog = false; },
            onConfirm: (targetId: string, name: string, bind: boolean): void => {
              void this.confirmImport(targetId, name, bind);
            }
          })
        }
    }
    .width('100%')
    .height('100%')
    // NavDestination 透明时短内容区会透视栈底 Tab 页，实色底由内容根补齐。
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
    .titleBar(subPageTitleBar(
      this.info !== null && this.info.title.length > 0 ? this.info.title : 'B 站收藏夹'))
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
