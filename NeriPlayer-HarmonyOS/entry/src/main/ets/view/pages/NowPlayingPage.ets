// SPDX-License-Identifier: GPL-3.0

import { curves, SymbolGlyphModifier, LengthMetrics, window } from '@kit.ArkUI';
import { AVCastPicker } from '@kit.AVSessionKit';
import { SongItem } from '../../model/SongItem';
import { MusicPlatform } from '../../model/MusicPlatform';
import { BiliApi } from '../../network/BiliApi';
import { stableKeyOf } from '../../model/SongIdentity';
import { LyricLine } from '../../model/LyricLine';
import { QueueState } from '../../model/QueueState';
import { LyricDispatcher } from '../../lyrics/LyricDispatcher';
import { LyricLineTracker } from '../../lyrics/LyricLineTracker';
import { PlayerManager } from '../../player/PlayerManager';
import { PlaybackConstants, PlaybackStatus, RepeatMode } from '../../player/PlaybackConstants';
import { Theme } from '../Theme';
import { DynamicTheme } from '../theme/DynamicTheme';
import { CommentSource } from '../../model/CommentModels';
import { resolveCommentSource } from '../../network/comments/CommentSourceResolver';
import { CommentSourceCodec } from '../components/comment/CommentCodec';
import { CommentSheetContent } from '../components/comment/CommentSheetContent';
import { AccentScheme, SchemeMode } from '../theme/AccentScheme';
import { ColorScience } from '../theme/ColorScience';
import { LyricView } from '../components/LyricView';
import { WaveformSlider } from '../components/WaveformSlider';
import {
  MainControlsLayout,
  playbackControlScale,
  parsePlaybackControlSize,
  scaleButtonSize,
  scaleIconSize,
  resolveMainControlsLayout
} from '../components/PlaybackControlSizing';
import { MarqueeText } from '../components/MarqueeText';
import { LyricShareSheet } from '../components/LyricShareSheet';
import { MatchSongInfoSheet } from '../components/MatchSongInfoSheet';
import { EditSongInfoSheet } from '../components/EditSongInfoSheet';
import { LyricOffsetSheet, LyricFontSizeSheet } from '../components/LyricTweakSheets';
import { LyricSettingsRows } from '../components/LyricSettingsRows';
import { SongShareSheet } from '../components/SongShareSheet';
import { DownloadEngine } from '../../download/DownloadEngine';
import { DownloadStorage } from '../../download/DownloadStorage';
import { AlbumSongs } from '../../util/AlbumSongs';
import { Router } from '../Router';
import { NowPlayingMotion } from '../NowPlayingMotion';
import { ROW_CURVE } from '../NowPlayingCurves';
import { formatDuration } from '../components/Ui';

const SPEED_STEPS: number[] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];
const SLEEP_OPTIONS: [string, number][] = [
  ['关闭', 0],
  ['10 分钟', 10],
  ['30 分钟', 30],
  ['1 小时', 60],
  ['播完当前', -1],
  ['播完列表', -2]
];

/** 背景层的沉浸延伸参数，见 build() 顶部的说明。 */
const IMMERSIVE_TYPES: SafeAreaType[] = [SafeAreaType.SYSTEM, SafeAreaType.CUTOUT];
const IMMERSIVE_EDGES: SafeAreaEdge[] = [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM];

@Component
export struct NowPlayingPage {
  @Prop transitionProgress: number = 1;
  // 收起方向：行错峰次序反转、时长取 COLLAPSE_MS。
  @Prop closing: boolean = false;
  @StorageLink('player.currentSong') @Watch('onSongJsonChanged') currentSongJson: string = '';
  @StorageLink('player.status') @Watch('onSpinStatusChanged') status: number = PlaybackStatus.IDLE;
  @StorageLink('player.positionMs') positionMs: number = 0;
  @StorageLink('player.durationMs') durationMs: number = 0;
  @StorageLink('player.shuffle') shuffle: boolean = false;
  @StorageLink('player.repeatMode') repeatMode: number = RepeatMode.ALL;
  @StorageLink('player.speed') speed: number = 1.0;
  @StorageProp(PlaybackConstants.CAST_AVAILABLE) castAvailable: boolean = false;
  @StorageProp(PlaybackConstants.CAST_PHASE) castPhase: string = 'local';
  @StorageProp(PlaybackConstants.CAST_DEVICE) castDevice: string = '';
  @StorageProp(PlaybackConstants.CAST_PROGRESS) castProgress: number = -1;
  @StorageProp(PlaybackConstants.CAST_CAN_SEEK) castCanSeek: boolean = false;
  @StorageProp(PlaybackConstants.CAST_CAN_SPEED) castCanSpeed: boolean = false;
  @StorageProp('listenTogether.inRoom') inRoom: boolean = false;
  @StorageLink('player.queueJson') queueJson: string = '';
  // Published by PlayerManager rather than read locally, so toggling from the
  // media control center keeps this button in sync (M10.1).
  @StorageLink('player.favorite') favorite: boolean = false;

  @State lyrics: LyricLine[] = [];
  // 当前歌词的来源（LyricSourceTag 值）：'lrclib' 时 LyricView 额外叠加
  // LRCLIB 源基准偏移（F-2，上游 #417）。
  @State lyricSource: string = '';
  // 播放页↔歌词页横向分页：0 = 封面页，1 = 歌词页。默认停在封面页（设计稿
  // 行为，取代旧的 showLyrics=true 一进页面就是歌词）。
  @State pageIndex: number = 0;
  // 控制区形变开关（歌词页折叠成半透明胶囊），由 switchPane 驱动动画。
  @State lyricsMode: boolean = false;
  private paneSwiper: SwiperController = new SwiperController();
  @State showQueue: boolean = false;
  // 「词」按钮拉起的歌词设置半模态面板（原生 bindSheet，与播放列表同规格）。
  @State showLyricSettings: boolean = false;
  // 评论面板（F-3）：入口在封面页顶栏，仅当前歌曲的音源支持评论时显示。
  @State showCommentSheet: boolean = false;
  @State showSleep: boolean = false;
  @State showShare: boolean = false;
  // ⋯ menu action sheets (the queue keeps its dedicated bottom-right button).
  @State showMatchInfo: boolean = false;
  @State showEditInfo: boolean = false;
  @State showLyricOffset: boolean = false;
  @State showLyricFontSize: boolean = false;
  @State showSongShare: boolean = false;
  @State sleepLabel: string = '关闭';
  @StorageLink('player.sleepActive') sleepActive: boolean = false;
  @StorageLink('player.sleepRemainingMin') sleepRemainingMin: number = 0;
  // 上游 #359：一起听听友路由丢失静音时，播放键变「恢复音量」（点击恢复
  // 捕获音量而非暂停，PlayerManager.togglePlayPause 内短路）。
  @StorageProp('player.ltMuteSuppressed') ltMuteSuppressed: boolean = false;
  // 播放页/歌词页控件大小档位（PlaybackControlSize 序数，上游 2644267f）：
  // 顶栏/传输行/底部工具行与歌词页胶囊按档位缩放，触控下限 40vp。
  @StorageProp('np.nowplaying_control_size') nowPlayingControlSizeRaw: number = 1;
  @StorageProp('np.lyric_control_size') lyricControlSizeRaw: number = 1;
  // 传输行可用宽度（onAreaChange 采集），窄窗（分屏/折叠态）下按
  // resolveMainControlsLayout 比例压缩主控组防溢出。
  @State controlRowWidth: number = 0;
  // 封面边长（vp，由封面区 onAreaChange 实测区域算得）：同时受宽 78% 与
  // 可用高度约束，折叠屏展开后不溢出压住标题与控件；0 表示尚未测量。
  @State coverSideVp: number = 0;
  /** 底部控件行的上抬量，由 util/WindowMetrics.ets 按真实避让区发布。 */
  @StorageProp('ui.bottomLiftVp') bottomLift: number = Theme.bottomBarLift();
  /**
   * 状态栏高度（vp），由 WindowMetrics 按 TYPE_SYSTEM.topRect 发布。模态
   * enableSafeArea:false 后页面铺满窗口，头部控件行用它自行避让状态栏。
   */
  @StorageProp('ui.topInsetVp') topInset: number = 0;
  @State previewMs: number = -1;
  // Cover-seed backdrop (Android NowPlayingAccentBackdrop). The raw seed is
  // mirrored into a @State accent computed via @Watch because minimal-update
  // tracking cannot see AppStorage reads inside expressions (M7.4 pitfall).
  @StorageProp('player.coverSeedHex') @Watch('onCoverSeedChanged') coverSeedHex: string = '';
  @StorageProp('np.dynamic_color') @Watch('onCoverSeedChanged') dynamicColor: boolean = true;
  // Bumped by AutoSongMatcher after it applied a match to the current song
  // (same-song publish, so currentSongJson's @Watch deliberately skips it).
  @StorageProp('player.autoMatchTick') @Watch('onAutoMatched') autoMatchTick: number = 0;
  @State accentHex: string = '';
  // 封面全量配色（S1 引擎发布）：背景毛玻璃取色与文字令牌的唯一来源。
  // 组件自己订阅（M7.4：表达式里直读被跟踪成员），换歌即整页重绘。
  @StorageProp('player.coverScheme') @Watch('onCoverSchemeChanged') coverScheme: AccentScheme = AccentScheme.neutralFallback();
  // Blurred-cover backdrop with track-switch crossfade (Android keeps the old
  // artwork blurred while the new cover fades in). Layer B sits on top; once
  // its fade finishes it collapses into layer A without animation. 两层都是
  // 整屏主背景，blur 强度跟随设置项且整体增强（毛玻璃突出控件与歌词）。
  @StorageProp('np.nowplaying_blur_strength') blurStrength: number = 300;
  // 播放器设置（np.nowplaying_bg_style / np.keep_screen_on / np.circular_cover /
  // np.lyric_page_controls）。
  @StorageProp('np.nowplaying_bg_style') bgStyle: string = 'blur';
  @StorageProp('np.keep_screen_on') @Watch('onKeepScreenOnChanged') keepScreenOn: boolean = false;
  @StorageProp('np.circular_cover') @Watch('onCircularCoverChanged') circularCover: boolean = false;
  @StorageProp('np.lyric_page_controls') lyricPageControls: boolean = true;
  // 流光背景的渐变角与圆形封面的旋转角（计时器驱动，见 syncCoverSpinTimer）。
  @State gradientAngle: number = 0;
  @State coverSpinAngle: number = 0;
  private coverSpinTimer: number = -1;
  @State bgUnderUrl: string = '';
  @State bgOverUrl: string = '';
  @State bgOverOpacity: number = 0;
  private crossfadeToken: number = 0;
  /** Identity of the song whose lyrics are loaded (or loading); a different
   * key on a currentSong publish means a track switch, not a metadata update. */
  private lyricsSongKey: string = '';
  /** Drops a slow lyric fetch that finishes after a newer reload started. */
  private lyricsGeneration: number = 0;

  private song(): SongItem {
    return this.currentSongJson.length > 0 ? SongItem.fromJson(this.currentSongJson) : new SongItem();
  }

  private queue(): QueueState {
    return this.queueJson.length > 0 ? QueueState.fromJson(this.queueJson) : new QueueState();
  }

  async aboutToAppear(): Promise<void> {
    this.recomputeAccent();
    this.bgUnderUrl = this.song().effectiveCoverUrl;
    this.bgOverUrl = '';
    this.bgOverOpacity = 0;
    this.startGradientFlow();
    this.syncCoverSpinTimer();
    this.applySystemBarContentColor();
    await this.applyKeepScreenOn();
    await this.reloadSongData();
  }

  aboutToDisappear(): void {
    if (this.coverSpinTimer >= 0) {
      clearInterval(this.coverSpinTimer);
      this.coverSpinTimer = -1;
    }
    this.releaseKeepScreenOn();
  }

  // ---- 播放器设置驱动的行为 ------------------------------------------------

  /** np.keep_screen_on：全屏播放页停留期间保持屏幕常亮。 */
  private async applyKeepScreenOn(): Promise<void> {
    try {
      const context = this.getUIContext().getHostContext();
      if (context === undefined) {
        return;
      }
      const win = await window.getLastWindow(context);
      await win.setWindowKeepScreenOn(this.keepScreenOn);
    } catch (error) {
      const e = error as Error;
      console.warn(`setWindowKeepScreenOn failed: ${e.message}`);
    }
  }

  private onKeepScreenOnChanged(): void {
    void this.applyKeepScreenOn();
  }

  private releaseKeepScreenOn(): void {
    try {
      const context = this.getUIContext().getHostContext();
      if (context === undefined) {
        return;
      }
      window.getLastWindow(context).then((win: window.Window) => {
        win.setWindowKeepScreenOn(false).catch(() => {
        });
      }).catch(() => {
      });
    } catch (_error) {
    }
  }

  /** 流光背景：渐变角 0→360 无限线性循环（角度不支持的设备上退化为静态渐变）。 */
  private startGradientFlow(): void {
    this.getUIContext().animateTo({
      duration: 16000,
      curve: Curve.Linear,
      iterations: -1
    }, () => {
      this.gradientAngle = 360;
    });
  }

  /** 圆形封面：播放中 30fps 匀速旋转（每 tick 0.9°，约 13s 一圈），暂停即停。 */
  private syncCoverSpinTimer(): void {
    const shouldSpin = this.circularCover && this.status === PlaybackStatus.PLAYING;
    if (shouldSpin && this.coverSpinTimer < 0) {
      this.coverSpinTimer = setInterval(() => {
        this.coverSpinAngle = (this.coverSpinAngle + 0.9) % 360;
      }, 33);
    } else if (!shouldSpin && this.coverSpinTimer >= 0) {
      clearInterval(this.coverSpinTimer);
      this.coverSpinTimer = -1;
    }
  }

  private onSpinStatusChanged(): void {
    this.syncCoverSpinTimer();
  }

  private onCircularCoverChanged(): void {
    this.syncCoverSpinTimer();
  }

  private onSongJsonChanged(): void {
    // Track switches while the page is open must reload lyrics here: the
    // auto-match tick only fires when a match lands, so without this the
    // previous song's lines stayed on screen whenever the next song brought
    // no lyrics of its own. Same-song publishes (metadata/favorite updates)
    // keep the loaded lyrics.
    if (stableKeyOf(this.song()) !== this.lyricsSongKey) {
      void this.reloadSongData();
    }
    // 评论面板打开期间切歌：@Watch 绑定的是 currentSongJson 而非来源，需在
    // 此重写 ui.commentSource 让面板换绑到新歌；新歌不支持评论则关闭面板。
    if (this.showCommentSheet) {
      const source = this.commentSource();
      if (source === null) {
        this.showCommentSheet = false;
      } else {
        AppStorage.setOrCreate('ui.commentSource', CommentSourceCodec.toJson(source));
      }
    }
    this.transitionCover(this.song().effectiveCoverUrl);
  }

  /**
   * Crossfades the blurred backdrop to the next cover: layer B fades in over
   * the still-visible old layer, then collapses into layer A. Same-URL and
   * empty-URL switches short-circuit without animation.
   */
  private transitionCover(nextUrl: string): void {
    if (nextUrl === this.bgUnderUrl && this.bgOverUrl.length === 0) {
      return;
    }
    this.crossfadeToken += 1;
    const token = this.crossfadeToken;
    if (nextUrl.length === 0) {
      this.bgUnderUrl = '';
      this.bgOverUrl = '';
      this.bgOverOpacity = 0;
      return;
    }
    this.bgOverUrl = nextUrl;
    this.bgOverOpacity = 0;
    this.getUIContext().animateTo({ duration: 400, curve: Curve.EaseOut }, () => {
      this.bgOverOpacity = 1;
    });
    setTimeout(() => {
      if (token === this.crossfadeToken && this.bgOverUrl === nextUrl) {
        this.bgUnderUrl = nextUrl;
        this.bgOverUrl = '';
        this.bgOverOpacity = 0;
      }
    }, 460);
  }

  private recomputeAccent(): void {
    const seed = this.dynamicColor ? this.coverSeedHex.trim() : '';
    this.accentHex = seed.length > 0 ? DynamicTheme.adjustedAccentColor(seed, Theme.isDark()) : '';
  }

  private onCoverSeedChanged(): void {
    this.recomputeAccent();
    this.applySystemBarContentColor();
  }

  private onCoverSchemeChanged(): void {
    this.applySystemBarContentColor();
  }

  /**
   * 播放页是「背景铺满窗口 + 透明系统栏」的沉浸结构，状态栏/导航条图标直接
   * 叠在封面取色背景上：深底配浅色图标、浅底配深色图标，按背景基本色亮度
   * 判定。恢复回主页配色由 MainShell 的模态 onDisappear 在收起动画结束后
   * 执行（立即恢复会让飞行半程的图标压在错误背景上）。
   */
  private applySystemBarContentColor(): void {
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      return;
    }
    const base = this.accentHex.length > 0 ? this.accentHex : this.im().background;
    const content = ColorScience.relativeLuminance(base) > 0.5 ? '#000000' : '#FFFFFF';
    window.getLastWindow(context).then((win: window.Window) => {
      win.setWindowSystemBarProperties({
        statusBarContentColor: content,
        navigationBarContentColor: content
      }).catch(() => {
      });
    }).catch(() => {
    });
  }

  /** The automatic「匹配歌曲信息」landed on the current song: reload lyrics. */
  private onAutoMatched(): void {
    void this.reloadSongData();
  }

  /** 当前模式的沉浸令牌（深色模式取 dark ramp）。页面级，M7.4 直读成员。 */
  private im(): SchemeMode {
    return Theme.isDark() ? this.coverScheme.dark : this.coverScheme.light;
  }

  private currentLyricIndex(): number {
    let index = -1;
    for (let i = 0; i < this.lyrics.length; i++) {
      if (this.lyrics[i].timeMs <= this.positionMs) {
        index = i;
      } else {
        break;
      }
    }
    return index;
  }

  private async reloadSongData(): Promise<void> {
    const generation = ++this.lyricsGeneration;
    const song = this.song();
    this.lyricsSongKey = stableKeyOf(song);
    // matched* lyrics from「匹配歌曲信息」(manual sheet or the automatic
    // matcher) need no audioId — the dispatcher resolves them before any
    // platform branch, which is how local songs get lyrics at all.
    const canLoadLyrics = song.audioId.length > 0 || song.matchedLyric.trim().length > 0;
    // The remembered entry is keyed by stable key, not by lyric identity: a
    // song whose matched lyric was just cleared keeps its old cache hit, and
    // the resolve below is skipped, so the stale lines would stay forever.
    const remembered = canLoadLyrics ? LyricDispatcher.peekResolvedLyrics(song) : null;
    if (remembered !== null) {
      // Seed the remembered lyric synchronously so a page reopen never
      // flashes an empty view; the async resolve below lands on the same
      // content (audit A-21).
      this.lyrics = remembered.lines;
      this.lyricSource = remembered.source;
      LyricLineTracker.getInstance().setLines(remembered.lines);
    } else {
      this.lyrics = [];
      this.lyricSource = '';
      LyricLineTracker.getInstance().setLines([]);
    }
    if (canLoadLyrics) {
      try {
        const result = await LyricDispatcher.loadLyricsResolved(song);
        if (generation !== this.lyricsGeneration) {
          return;
        }
        this.lyrics = result.lines;
        this.lyricSource = result.source;
        LyricLineTracker.getInstance().setLines(this.lyrics);
      } catch (error) {
        const e = error as Error;
        if (generation === this.lyricsGeneration) {
          this.lyrics = [];
        }
        console.warn(`lyrics load failed: ${e.message}`);
      }
    }
  }

  private async toggleFavorite(): Promise<void> {
    // Goes through PlayerManager so the repository write, the AppStorage flag
    // and the AVSession favorite state stay in one place.
    await PlayerManager.toggleFavoriteForCurrentSong();
  }

  /** 当前组合播放模式的图标：随机 > 单曲循环 > 列表循环 > 顺序播放，与 cyclePlayMode 的档位一致。 */
  private playModeIcon(): Resource {    if (this.shuffle) {
      return $r('app.media.ic_shuffle_24');
    }
    if (this.repeatMode === RepeatMode.ONE) {
      return $r('app.media.ic_repeat_one_24');
    }
    if (this.repeatMode === RepeatMode.ALL) {
      return $r('app.media.ic_repeat_24');
    }
    return $r('app.media.ic_play_order_24');
  }

  /** Announces the current play mode; the icon alone carries no label. */
  private playModeLabel(): string {
    if (this.shuffle) {
      return '随机播放，点击切换';
    }
    if (this.repeatMode === RepeatMode.ONE) {
      return '单曲循环，点击切换';
    }
    return this.repeatMode === RepeatMode.ALL ? '列表循环，点击切换' : '顺序播放，点击切换';
  }

  @Builder
  castPickerIcon() {
    Stack() {
      Image($r('app.media.ic_cast_24'))
        .width(this.controlIconSize(20))
        .height(this.controlIconSize(20))
        .fillColor(this.castPhase === 'remote' ? this.im().primary : this.im().textPrimary)
    }
    .width(this.controlButtonSize(40))
    .height(this.controlButtonSize(40))
    .borderRadius(this.controlButtonSize(40) / 2)
    .backgroundColor(Theme.tagBg(Theme.isDark()))
  }

  private castTitle(phase: string, device: string, progress: number): ResourceStr {
    switch (phase) {
      case 'connecting':
        return $r('app.string.cast_connecting');
      case 'preparing':
        return progress >= 0 ? $r('app.string.cast_preparing_progress', `${Math.round(progress)}%`) :
          $r('app.string.cast_preparing');
      case 'remote':
        return device.length > 0 ? $r('app.string.cast_remote_device', device) : $r('app.string.cast_remote');
      case 'returning':
        return $r('app.string.cast_returning');
      case 'failed':
        return $r('app.string.cast_failed');
      default:
        return '正在播放';
    }
  }

  private seekFromPage(timeMs: number): void {
    if (this.castPhase === 'remote' && !this.castCanSeek) {
      this.getUIContext().getPromptAction().showToast({ message: $r('app.string.cast_seek_unsupported') });
      return;
    }
    void PlayerManager.seekTo(timeMs);
  }

  /** 倍速是六档单选：锚定菜单替代原来的循环点击（UX 规范）。 */
  @Builder
  speedMenuBuilder() {
    Menu() {
      if (this.castPhase === 'remote' && !this.castCanSpeed) {
        MenuItem({ content: $r('app.string.cast_speed_unsupported') }).enabled(false)
      } else {
        ForEach(SPEED_STEPS, (speedValue: number) => {
          MenuItem({ content: speedValue === 1.0 ? '1.0x' : `${speedValue}x` })
            .selected(this.speed === speedValue)
            .selectIcon(true)
            .onClick(() => PlayerManager.setSpeed(speedValue))
        }, (speedValue: number) => `${speedValue}`)
      }
    }
  }

  private sleepButtonText(): string {
    if (!this.sleepActive) {
      return '定时';
    }
    if (this.sleepRemainingMin > 0) {
      return `${this.sleepRemainingMin} 分钟`;
    }
    return this.sleepLabel === '关闭' ? '定时' : this.sleepLabel;
  }

  /** Swiper index change: records the page and morphs the control area. */
  private switchPane(index: number): void {
    this.pageIndex = index;
    this.getUIContext().animateTo({ duration: 280, curve: Curve.Friction }, () => {
      this.lyricsMode = index === 1;
    });
  }

  // ---- 播放控件大小档位（上游 2644267f，np.nowplaying_control_size）----

  /** 播放页控件缩放系数（小 0.9 / 中 1.0 / 大 1.2）。 */
  private controlScale(): number {
    return playbackControlScale(parsePlaybackControlSize(this.nowPlayingControlSizeRaw));
  }

  /** 歌词页胶囊缩放系数（np.lyric_control_size）。 */
  private lyricControlScale(): number {
    return playbackControlScale(parsePlaybackControlSize(this.lyricControlSizeRaw));
  }

  /**
   * 传输行（上一首/播放/下一首）布局：基准 58/30 次键 + 64/34 主键按档位
   * 缩放（触控下限 40），可用宽度不足时整体同比压缩（间距仍交给
   * SpaceEvenly 分配，preferredSpacing 传 0）。
   */
  private transportLayout(): MainControlsLayout {
    const scale = this.controlScale();
    return resolveMainControlsLayout(this.controlRowWidth,
      scaleButtonSize(58, scale), scaleButtonSize(64, scale), 2, 0);
  }

  /** 传输行图标：跟随按钮压缩比，下限 18vp。 */
  private transportIconSize(baseVp: number, layout: MainControlsLayout): number {
    return Math.max(18, Math.round(scaleIconSize(baseVp, this.controlScale()) * layout.buttonScale));
  }

  /** 底部工具行/顶栏按钮热区：44/40 基准按档位缩放，下限 40。 */
  private controlButtonSize(baseVp: number): number {
    return scaleButtonSize(baseVp, this.controlScale());
  }

  /** 底部工具行/顶栏图标：24/22 基准按档位缩放，下限 18。 */
  private controlIconSize(baseVp: number): number {
    return scaleIconSize(baseVp, this.controlScale());
  }

  /** 歌词页胶囊按钮热区（44 基准）。 */
  private lyricButtonSize(baseVp: number): number {
    return scaleButtonSize(baseVp, this.lyricControlScale());
  }

  /** 歌词页胶囊图标（25/32/22 基准）。 */
  private lyricIconSize(baseVp: number): number {
    return scaleIconSize(baseVp, this.lyricControlScale());
  }


  private setSleep(option: [string, number]): void {    this.sleepLabel = option[0];
    this.showSleep = false;
    if (option[1] > 0) {
      PlayerManager.setSleepCountdown(option[1]);
    } else if (option[1] === -1) {
      PlayerManager.setSleepFinishCurrent();
    } else if (option[1] === -2) {
      PlayerManager.setSleepFinishPlaylist();
    } else {
      PlayerManager.cancelSleepTimer();
    }
  }

  private async downloadCurrentSong(): Promise<void> {
    const song = this.song();
    const entry = await DownloadStorage.findCatalogEntry(song);
    if (entry !== null) {
      this.getUIContext().getPromptAction().showToast({ message: '已下载到本地', duration: 2000 });
      return;
    }
    DownloadEngine.enqueue([song]);
    this.getUIContext().getPromptAction().showToast({ message: '已加入下载队列', duration: 2000 });
  }

  private openAlbum(): void {
    const song = this.song();
    if (song.albumId > 0 || AlbumSongs.hasAlbumData(song)) {
      Router.push(Router.ALBUM, JSON.stringify({ album: song.album, albumId: song.albumId }));
      return;
    }
    this.getUIContext().getPromptAction().showToast({ message: '暂无专辑信息', duration: 2000 });
  }

  private openArtist(): void {
    const song = this.song();
    if (song.platform === MusicPlatform.NETEASE && song.artistId > 0) {
      Router.push(Router.ARTIST, JSON.stringify({ artist: song.displayArtist, artistId: song.artistId }));
      return;
    }
    // B 站歌曲的「艺人」是 UP 主：audioId 即 bvid，ownerMid 从视频摘要反查
    // 后进 UP 主空间页（上游 e95b2ef9 的 artist 导航）。
    if (song.platform === MusicPlatform.BILIBILI && song.audioId.length > 0) {
      this.openBiliUploaderSpace(song.audioId);
      return;
    }
    this.getUIContext().getPromptAction().showToast({ message: '暂无艺人信息', duration: 2000 });
  }

  private async openBiliUploaderSpace(bvid: string): Promise<void> {
    try {
      const info = await BiliApi.getVideoInfo(bvid);
      if (info.ownerMid > 0) {
        Router.push(Router.BILI_UPLOADER, JSON.stringify({ mid: info.ownerMid, name: info.ownerName }));
        return;
      }
    } catch (_error) {
      // 网络失败落到通用提示。
    }
    this.getUIContext().getPromptAction().showToast({ message: '暂无艺人信息', duration: 2000 });
  }

  @Builder
  songMenuBuilder() {
    Menu() {
      if (this.castPhase === 'remote' || this.castPhase === 'connecting' || this.castPhase === 'preparing' ||
        (this.castPhase === 'failed' && PlayerManager.isCasting())) {
        MenuItem({
          content: this.castPhase === 'connecting' || this.castPhase === 'preparing' ?
            $r('app.string.cast_cancel_prepare') : $r('app.string.cast_return_local')
        }).onClick(() => {
          const connecting = this.castPhase === 'connecting' && !PlayerManager.isCasting();
          const stop = this.castPhase === 'preparing' ? PlayerManager.cancelCast() : PlayerManager.returnFromCast();
          stop.then((disconnected: boolean): void => {
            if (connecting && !disconnected) {
              this.getUIContext().getPromptAction().showToast({ message: $r('app.string.cast_cancel_pending') });
            }
          }).catch(() => {
            this.getUIContext().getPromptAction().showToast({ message: $r('app.string.cast_error') });
          });
        })
      }
      MenuItem({
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.magnifyingglass')).fontSize(22),
        content: '匹配歌曲信息'
      }).onClick(() => {
        this.showMatchInfo = true;
      })
      MenuItem({
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.square_and_pencil')).fontSize(22),
        content: '编辑歌曲信息'
      }).onClick(() => {
        this.showEditInfo = true;
      })
      MenuItem({
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.download')).fontSize(22),
        content: '下载到本地'
      }).onClick(() => {
        this.downloadCurrentSong();
      })
      MenuItem({
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.timer')).fontSize(22),
        content: '调整歌词偏移'
      }).onClick(() => {
        this.showLyricOffset = true;
      })
      MenuItem({
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.textformat_size_square')).fontSize(22),
        content: '歌词字体大小'
      }).onClick(() => {
        this.showLyricFontSize = true;
      })
      MenuItem({
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.opticaldisc')).fontSize(22),
        content: '查看专辑'
      }).onClick(() => {
        this.openAlbum();
      })
      MenuItem({
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.music_note_list')).fontSize(22),
        content: '查看艺人'
      }).onClick(() => {
        this.openArtist();
      })
      MenuItem({
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.share')).fontSize(22),
        content: '分享'
      }).onClick(() => {
        this.showSongShare = true;
      })
    }
  }

  private rowDelay(row: number): number {
    // 收起时行要在面板明显缩小前清空文字（否则行文字会从收缩窗口边缘
    // 露出），错峰压缩到 10ms 步进、总时长 100ms；展开保持 18ms 错峰。
    return (this.closing ? 5 - row : row) * (this.closing ? 10 : 18);
  }

  private rowDuration(): number {
    return this.closing ? 100 : NowPlayingMotion.EXPAND_MS;
  }

  build() {
    Stack() {
      // 背景层全部用 expandSafeArea 铺进状态栏、导航条与挖孔区：这些是纯展示
      // 元素，延伸后系统栏显示的就是封面与遮罩本身，不会在页面底部和导航条之间
      // 留下色块切割（浅色模式下尤其明显：页面是深色遮罩，导航条却是浅色底）。
      // 下面的内容层不延伸，仍由 ArkUI 的安全区自动避让保护。
      //
      // 背景先铺封面取色，再以半透明模糊封面补充明暗纹理。浅色模式使用白色
      // wash 保持通透，深色模式再适度压暗；双层封面的交叉淡化仍由
      // transitionCover 维护。
      Stack() {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(this.accentHex.length > 0 ? this.accentHex : this.im().background)
          .expandSafeArea(IMMERSIVE_TYPES, IMMERSIVE_EDGES)
        // 流光（np.nowplaying_bg_style = 'gradient'）：封面取色 scheme 的三段渐变
        // 随 gradientAngle 缓慢旋转；不支持角度动画的设备上退化为静态渐变。
        if (this.bgStyle === 'gradient') {
          Column()
            .width('100%')
            .height('100%')
            .linearGradient({
              angle: this.gradientAngle,
              colors: [
                [this.im().primary, 0],
                [this.im().secondary, 0.5],
                [this.im().background, 1]
              ]
            })
            .expandSafeArea(IMMERSIVE_TYPES, IMMERSIVE_EDGES)
        }
        // 封面模糊（默认）：双层封面交叉淡化 + 取强度可调的高斯模糊。
        Stack() {
          if (this.bgUnderUrl.length > 0 && this.bgStyle === 'blur') {
            Image(this.bgUnderUrl)
              .width('100%')
              .height('100%')
              .objectFit(ImageFit.Cover)
              .blur(this.blurStrength * 120 / 500)
              .scale({ x: 1.35, y: 1.35 })
              .expandSafeArea(IMMERSIVE_TYPES, IMMERSIVE_EDGES)
          }
          if (this.bgOverUrl.length > 0 && this.bgStyle === 'blur') {
            Image(this.bgOverUrl)
              .width('100%')
              .height('100%')
              .objectFit(ImageFit.Cover)
              .blur(this.blurStrength * 120 / 500)
              .scale({ x: 1.35, y: 1.35 })
              .opacity(this.bgOverOpacity)
              .expandSafeArea(IMMERSIVE_TYPES, IMMERSIVE_EDGES)
          }
        }
        .width('100%')
        .height('100%')
        .opacity(this.bgStyle === 'blur' ? (Theme.isDark() ? 0.82 : 0.44) : 0)
        .expandSafeArea(IMMERSIVE_TYPES, IMMERSIVE_EDGES)
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(Theme.isDark() ? '#52000000' : '#28FFFFFF')
          .expandSafeArea(IMMERSIVE_TYPES, IMMERSIVE_EDGES)
      }
      .width('100%')
      .height('100%')
      .clip(true)
      // Blur the cover itself, never sample the home page behind this panel.
      .backgroundColor(this.im().background)
      .expandSafeArea(IMMERSIVE_TYPES, IMMERSIVE_EDGES)

      Column() {
        Row() {
          Button() {
            if (this.lyricsMode) {
              SymbolGlyph($r('sys.symbol.chevron_down'))
                .fontSize(22)
                .fontColor([this.im().textPrimary])
            } else {
              Image($r('app.media.ic_arrow_back_24'))
                .width(this.controlIconSize(22))
                .height(this.controlIconSize(22))
                .fillColor(this.im().textPrimary)
            }
          }
          .width(this.controlButtonSize(40))
          .height(this.controlButtonSize(40))
          .type(ButtonType.Circle)
          .backgroundColor(Theme.tagBg(Theme.isDark()))
          .accessibilityText(this.lyricsMode ? '收起歌词' : '返回')
          .onClick(() => {
            // 歌词页的返回先滑回封面页；系统返回键/侧滑才收起播放页模态。
            if (this.lyricsMode) {
              this.paneSwiper.showPrevious();
            } else {
              Router.pop();
            }
          })
          if (this.lyricsMode && this.castPhase === 'local') {
            Blank().layoutWeight(1)
          } else {
            Text(this.castTitle(this.castPhase, this.castDevice, this.castProgress))
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.im().textPrimary)
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .textAlign(TextAlign.Center)
          }
          // 系统面板的宿主必须独立于 Swiper 及歌词/封面分支。房内由 AVSession 过滤远端协议。
          if (this.castAvailable && canIUse('SystemCapability.Multimedia.AVSession.AVCast')) {
            AVCastPicker({
              sessionType: 'audio',
              customPicker: () => this.castPickerIcon()
            })
              .width(this.controlButtonSize(40))
              .height(this.controlButtonSize(40))
              .accessibilityText(this.inRoom ? $r('app.string.cast_output_only') : $r('app.string.cast_picker'))
          }
          if (!this.lyricsMode) {
            Button() {
              Image($r('app.media.ic_group_24'))
                .width(this.controlIconSize(20))
                .height(this.controlIconSize(20))
                .fillColor(this.im().textPrimary)
            }
            .width(this.controlButtonSize(40))
            .height(this.controlButtonSize(40))
            .type(ButtonType.Circle)
            .backgroundColor(Theme.tagBg(Theme.isDark()))
            .accessibilityText('一起听')
            .onClick(() => Router.push(Router.LISTEN_TOGETHER))
          }
          // 评论入口（F-3）：仅封面模式且当前音源支持评论时出现（上游
          // NowPlayingCoverTopBar 的评论按钮等价位）。
          if (!this.lyricsMode && this.commentSource() !== null) {
            Button() {
              SymbolGlyph($r('sys.symbol.text_bubble_left_2'))
                .fontSize(this.controlIconSize(20))
                .fontColor([this.im().textPrimary])
            }
            .width(this.controlButtonSize(40))
            .height(this.controlButtonSize(40))
            .type(ButtonType.Circle)
            .backgroundColor(Theme.tagBg(Theme.isDark()))
            .accessibilityText('查看评论')
            .onClick(() => this.openCommentSheet())
          }
          Button('⋯')
            .width(40)
            .height(40)
            .type(ButtonType.Circle)
            .backgroundColor(Theme.tagBg(Theme.isDark()))
            .fontColor(this.im().textPrimary)
            .fontSize(18)
            // '⋯' on its own is read out as punctuation, or skipped entirely.
            .accessibilityText('更多操作')
            .bindMenu(this.songMenuBuilder)
        }
        .width('100%')
        .padding({ left: 10, right: 10, top: 8 })
        .translate({ y: NowPlayingMotion.rowOffset(this.transitionProgress, 0) })
        .animation({ duration: this.rowDuration(), curve: ROW_CURVE, delay: this.rowDelay(0) })
        .opacity(NowPlayingMotion.rowOpacity(this.transitionProgress, 0))
        .animation({ duration: 130, curve: Curve.EaseOut, delay: this.rowDelay(0) })

        // 播放页↔歌词页横向分页。LyricView 的根节点是 layoutWeight(1) 的
        // Scroll，在 Swiper item 里必须包一层定高 Column，否则高度塌 0。
        Swiper(this.paneSwiper) {
          Column() {
            Stack() {
              if (this.song().effectiveCoverUrl.length > 0) {
                Image(this.song().effectiveCoverUrl)
                  .width(this.coverSideVp > 0 ? this.coverSideVp : '78%')
                  .aspectRatio(1)
                  // 圆形封面（np.circular_cover）：大圆角 + 播放时匀速旋转。
                  .borderRadius(this.circularCover ? 999 : 22)
                  .clip(true)
                  .rotate({ angle: this.coverSpinAngle })
                  .objectFit(ImageFit.Cover)
                  .shadow({ radius: 24, color: '#66000000', offsetY: 8 })
              } else {
                Image($r('app.media.ic_music_note_24'))
                  .width(this.coverSideVp > 0 ? this.coverSideVp : '78%')
                  .aspectRatio(1)
                  .objectFit(ImageFit.Contain)
                  .padding({ left: 32, right: 32, top: 32, bottom: 32 })
                  .fillColor(Theme.primary(Theme.isDark()))
                  .backgroundColor(Theme.tagBg(Theme.isDark()))
                  .borderRadius(22)
              }
            }
            .width('100%')
            .layoutWeight(1)
            .onAreaChange((_oldArea: Area, newArea: Area) => {
              const side = NowPlayingMotion.coverSide(Number(newArea.width), Number(newArea.height));
              if (side > 0 && side !== this.coverSideVp) {
                this.coverSideVp = side;
              }
            })

            Column({ space: 8 }) {
              Row({ space: 8 }) {
                // 长歌名跑马灯滚动展示，未超宽时静止，不再省略号截断。
                MarqueeText({
                  text: this.song().displayName,
                  fontSize: 22,
                  fontWeight: FontWeight.Bold,
                  fontColor: this.im().textPrimary
                })
                .layoutWeight(1)
                Column() {
                  Image(this.favorite
                    ? $r('app.media.ic_baseline_favorite_24')
                    : $r('app.media.ic_outline_favorite_24'))
                    .width(this.controlIconSize(24))
                    .height(this.controlIconSize(24))
                    .fillColor(this.favorite ? Theme.danger(false) : this.im().textSecondary)
                }
                .width(this.controlButtonSize(44))
                .height(this.controlButtonSize(44))
                .justifyContent(FlexAlign.Center)
                .accessibilityText(this.favorite ? '取消收藏' : '收藏')
                .onClick(() => this.toggleFavorite())
              }
              .alignItems(VerticalAlign.Center)
              .width('100%')

              Text(this.song().displayArtist)
                .fontSize(14)
                .fontColor(this.im().textSecondary)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
            }
            .width('100%')
            .padding({ left: 24, right: 24 })
            .translate({ y: NowPlayingMotion.rowOffset(this.transitionProgress, 2) })
            .animation({ duration: this.rowDuration(), curve: ROW_CURVE, delay: this.rowDelay(2) })
            .opacity(NowPlayingMotion.rowOpacity(this.transitionProgress, 2))
            .animation({ duration: 130, curve: Curve.EaseOut, delay: this.rowDelay(2) })
          }
          .width('100%')
          .height('100%')

          Column() {
            // The lyric view has its own empty state ("暂无歌词"); entering it
            // must not depend on lyrics being available (Bilibili/LOCAL songs
            // often have no remote lyric source, Android shows an empty state).
            LyricView({
              lyrics: this.lyrics,
              lyricPlatform: this.song().platform,
              lyricSource: this.lyricSource,
              onSeek: (timeMs: number) => this.seekFromPage(timeMs),
              // Lyric scrubbing previews the centered line's time in the shared
              // label channel (same previewMs the waveform drag uses); playback
              // itself is untouched until a line is tapped.
              onScrubLine: (timeMs: number) => {
                this.previewMs = timeMs;
              }
            })
          }
          .width('100%')
          .height('100%')
        }
        .index(this.pageIndex)
        .loop(false)
        .indicator(false)
        .duration(320)
        // 与 LyricView 自动跟随的 springMotion 同族手感。
        .curve(curves.interpolatingSpring(0, 1, 328, 34))
        .layoutWeight(1)
        .width('100%')
        .onChange((index: number) => this.switchPane(index))
        .translate({ y: NowPlayingMotion.rowOffset(this.transitionProgress, 1) })
        .animation({ duration: this.rowDuration(), curve: ROW_CURVE, delay: this.rowDelay(1) })
        .opacity(NowPlayingMotion.rowOpacity(this.transitionProgress, 1))
        .animation({ duration: 130, curve: Curve.EaseOut, delay: this.rowDelay(1) })

        // 控制区只有一个（在 Swiper 外），歌词页通过 lyricsMode 收拢成
        // 无底控件行：传输键不重复实现，单一数据源。控件直接叠在毛玻璃
        // 背景上，不再有底部色带。
        Column() {
          if (!this.lyricsMode) {
            Column() {
              WaveformSlider({
                positionMs: this.positionMs,
                durationMs: this.durationMs,
                playing: this.status === PlaybackStatus.PLAYING,
                loading: this.status === PlaybackStatus.LOADING,
                // 进度预测外推用的实际播放速率（含一起听同步率）。
                playbackSpeed: this.speed,
                // 未播放段用取色 scheme 的主色系（secondary），已播放段用
                // 强调色（primary，与主页 FAB 同源）——M7.4：在页面表达式里
                // 直读被跟踪的 coverScheme，取色变化即时重染。
                unplayedColor: this.im().secondary,
                playedColor: this.im().primary,
                onSeek: (ms: number) => this.seekFromPage(ms),
                onPreview: (fraction: number) => {
                  this.previewMs = fraction >= 0 ? Math.round(fraction * Math.max(1, this.durationMs)) : -1;
                }
              })
              .translate({ y: NowPlayingMotion.rowOffset(this.transitionProgress, 3) })
              .animation({ duration: this.rowDuration(), curve: ROW_CURVE, delay: this.rowDelay(3) })
              .opacity(NowPlayingMotion.rowOpacity(this.transitionProgress, 3))
              .animation({ duration: 130, curve: Curve.EaseOut, delay: this.rowDelay(3) })

              Row() {
                Text(formatDuration(this.previewMs >= 0 ? this.previewMs : this.positionMs))
                  .fontSize(12)
                  .fontColor(this.im().textSecondary)
                Blank()
                Text(formatDuration(this.durationMs))
                  .fontSize(12)
                  .fontColor(this.im().textSecondary)
              }
              .width('100%')
              .translate({ y: NowPlayingMotion.rowOffset(this.transitionProgress, 3) })
              .animation({ duration: this.rowDuration(), curve: ROW_CURVE, delay: this.rowDelay(3) })
              .opacity(NowPlayingMotion.rowOpacity(this.transitionProgress, 3))
              .animation({ duration: 130, curve: Curve.EaseOut, delay: this.rowDelay(3) })

              // 传输行只保留上一曲/播放暂停/下一曲；播放模式收进下方控件行。
              // 上一曲/下一曲放大到 58/30，与 64/34 的主播放键形成尺寸梯度；
              // 三钮随控件大小档位缩放（上游 2644267f），宽度不足时同比压缩。
              Row() {
                PlayerControlButton({
                  icon: $r('app.media.round_skip_previous_24'),
                  tintOn: this.im().textPrimary,
                  tintOff: this.im().textSecondary,
                  buttonSize: this.transportLayout().secondaryButtonSize,
                  iconSize: this.transportIconSize(30, this.transportLayout()),
                  label: '上一首',
                  onTap: () => PlayerManager.previous()
                })
                PlayerControlButton({
                  icon: this.ltMuteSuppressed
                    ? $r('app.media.round_volume_up_24')
                    : (this.status === PlaybackStatus.PLAYING
                      ? $r('app.media.round_pause_24')
                      : $r('app.media.round_play_arrow_24')),
                  tintOn: this.im().onPrimary,
                  active: true,
                  buttonSize: this.transportLayout().primaryButtonSize,
                  iconSize: this.transportIconSize(34, this.transportLayout()),
                  label: this.ltMuteSuppressed
                    ? '恢复音量'
                    : (this.status === PlaybackStatus.PLAYING ? '暂停' : '播放'),
                  onTap: () => PlayerManager.togglePlayPause()
                })
                PlayerControlButton({
                  icon: $r('app.media.round_skip_next_24'),
                  tintOn: this.im().textPrimary,
                  tintOff: this.im().textSecondary,
                  buttonSize: this.transportLayout().secondaryButtonSize,
                  iconSize: this.transportIconSize(30, this.transportLayout()),
                  label: '下一首',
                  onTap: () => PlayerManager.next(false)
                })
              }
              .width('100%')
              .padding({ top: 6 })
              .justifyContent(FlexAlign.SpaceEvenly)
              .onAreaChange((_oldArea: Area, newArea: Area) => {
                this.controlRowWidth = Number(newArea.width);
              })
              .translate({ y: NowPlayingMotion.rowOffset(this.transitionProgress, 4) })
              .animation({ duration: this.rowDuration(), curve: ROW_CURVE, delay: this.rowDelay(4) })
              .opacity(NowPlayingMotion.rowOpacity(this.transitionProgress, 4))
              .animation({ duration: 130, curve: Curve.EaseOut, delay: this.rowDelay(4) })

              // 无背景裸图标行（鸿蒙标准符号）；去背景后状态靠颜色区分，
              // 文字信息（1.0x、剩余分钟）由无障碍文案补偿。
              Row() {
                // 播放模式单键：顺序播放 -> 列表循环 -> 单曲循环 -> 随机播放
                // 四档循环，图标随档位切换（PlayerManager.cyclePlayMode）。
                // 与整行裸图标保持同一灰阶，档位信息由无障碍文案补偿。
                Column() {
                  Image(this.playModeIcon())
                    .width(this.controlIconSize(24))
                    .height(this.controlIconSize(24))
                    .fillColor(this.im().textSecondary)
                }
                .width(this.controlButtonSize(44))
                .height(this.controlButtonSize(44))
                .justifyContent(FlexAlign.Center)
                .accessibilityText(this.playModeLabel())
                .onClick(() => PlayerManager.cyclePlayMode())

                Column() {
                  SymbolGlyph($r('sys.symbol.speed_multiple'))
                    .fontSize(this.controlIconSize(24))
                    .fontColor([this.speed !== 1.0 ? this.im().textPrimary : this.im().textSecondary])
                }
                .width(this.controlButtonSize(44))
                .height(this.controlButtonSize(44))
                .justifyContent(FlexAlign.Center)
                .accessibilityText(this.castPhase === 'remote' && !this.castCanSpeed ?
                  $r('app.string.cast_speed_unsupported') : $r('app.string.cast_speed_label', `${this.speed}`))
                .bindMenu(this.speedMenuBuilder)

                Column() {
                  SymbolGlyph($r('sys.symbol.timer'))
                    .fontSize(this.controlIconSize(24))
                    .fontColor([this.sleepActive ? this.im().textPrimary : this.im().textSecondary])
                }
                .width(this.controlButtonSize(44))
                .height(this.controlButtonSize(44))
                .justifyContent(FlexAlign.Center)
                .accessibilityText(this.sleepButtonText())
                .onClick(() => {
                  this.showSleep = true;
                })

                Column() {
                  SymbolGlyph($r('sys.symbol.share'))
                    .fontSize(this.controlIconSize(24))
                    .fontColor([this.im().textSecondary])
                }
                .width(this.controlButtonSize(44))
                .height(this.controlButtonSize(44))
                .justifyContent(FlexAlign.Center)
                .accessibilityText('分享歌词')
                .onClick(() => {
                  this.showShare = true;
                })

                Column() {
                  SymbolGlyph($r('sys.symbol.music_note_list'))
                    .fontSize(this.controlIconSize(24))
                    .fontColor([this.im().textSecondary])
                }
                .width(this.controlButtonSize(44))
                .height(this.controlButtonSize(44))
                .justifyContent(FlexAlign.Center)
                .accessibilityText('播放列表')
                .onClick(() => {
                  this.showQueue = true;
                })
              }
              .width('100%')
              .justifyContent(FlexAlign.SpaceEvenly)
              // 页面最底部的固定控件行：相对系统导航指示器上抬，抬升量取自真实
              // 避让区（见 util/WindowMetrics.ets），无指示器的形态为 0。
              .padding({ top: 12, bottom: this.bottomLift })
              .translate({ y: NowPlayingMotion.rowOffset(this.transitionProgress, 5) })
              .animation({ duration: this.rowDuration(), curve: ROW_CURVE, delay: this.rowDelay(5) })
              .opacity(NowPlayingMotion.rowOpacity(this.transitionProgress, 5))
              .animation({ duration: 130, curve: Curve.EaseOut, delay: this.rowDelay(5) })
            }
            .width('100%')
          } else if (this.lyricPageControls) {
            // 歌词页控件行（np.lyric_page_controls 关闭时整行隐藏）：歌词 / 上一首 /
            // 播放暂停 / 下一首 / 收藏。The reference uses one outlined, translucent
            // capsule instead of five unrelated floating buttons.
            Row() {
              Button() {
                Image($r('app.media.ic_lyricon'))
                  .width(this.lyricIconSize(25))
                  .height(this.lyricIconSize(25))
                  .fillColor(this.im().textSecondary)
              }
              .width(this.lyricButtonSize(44))
              .height(this.lyricButtonSize(44))
              .type(ButtonType.Circle)
              .backgroundColor(Color.Transparent)
              .accessibilityText('歌词设置')
              // 「词」面板绑定在按钮自身：外层 Stack 已挂播放列表 bindSheet，
              // 同节点二次绑定会被覆盖。
              .bindSheet($$this.showLyricSettings, this.lyricSettingsSheetBuilder(), {
                detents: [SheetSize.MEDIUM, SheetSize.LARGE],
                dragBar: true,
                showClose: false,
                // API 24 上半模态的官方材质入口（since 12）。COMPONENT 系列
                // 跟随组件圆角取景，即「沉浸光感」玻璃观感；设备材质能力
                // 不足时用不透明 surface 兜底（HdsLight 探针在模拟器恒为
                // 空，故不做运行时材质探测）。
                blurStyle: BlurStyle.COMPONENT_ULTRA_THICK,
                backgroundColor: Theme.surfaceGlass(Theme.isDark()),
                onDisappear: () => {
                  this.showLyricSettings = false;
                }
              })
              .onClick(() => {
                this.showLyricSettings = true;
              })

              PlayerControlButton({
                icon: $r('app.media.round_skip_previous_24'),
                tintOn: this.im().textPrimary,
                tintOff: this.im().textSecondary,
                buttonSize: this.lyricButtonSize(48),
                iconSize: this.lyricIconSize(24),
                label: '上一首',
                onTap: () => PlayerManager.previous()
              })
              Button() {
                Image(this.ltMuteSuppressed
                  ? $r('app.media.round_volume_up_24')
                  : (this.status === PlaybackStatus.PLAYING
                    ? $r('app.media.round_pause_24')
                    : $r('app.media.round_play_arrow_24')))
                  .width(this.lyricIconSize(32))
                  .height(this.lyricIconSize(32))
                  .fillColor(this.im().textSecondary)
              }
              .width(this.lyricButtonSize(44))
              .height(this.lyricButtonSize(44))
              .type(ButtonType.Circle)
              .backgroundColor(Color.Transparent)
              .accessibilityText(this.ltMuteSuppressed
                ? '恢复音量'
                : (this.status === PlaybackStatus.PLAYING ? '暂停' : '播放'))
              .onClick(() => PlayerManager.togglePlayPause())
              PlayerControlButton({
                icon: $r('app.media.round_skip_next_24'),
                tintOn: this.im().textPrimary,
                tintOff: this.im().textSecondary,
                buttonSize: this.lyricButtonSize(48),
                iconSize: this.lyricIconSize(24),
                label: '下一首',
                onTap: () => PlayerManager.next(false)
              })

              Button() {
                Image(this.favorite
                  ? $r('app.media.ic_baseline_favorite_24')
                  : $r('app.media.ic_outline_favorite_24'))
                  .width(this.lyricIconSize(22))
                  .height(this.lyricIconSize(22))
                  .fillColor(this.favorite ? Theme.danger(false) : this.im().textSecondary)
              }
              .width(this.lyricButtonSize(44))
              .height(this.lyricButtonSize(44))
              .type(ButtonType.Circle)
              .backgroundColor(Color.Transparent)
              .accessibilityText(this.favorite ? '取消收藏' : '收藏')
              .onClick(() => this.toggleFavorite())
            }
            .width('82%')
            .height(60)
            .padding({ left: 14, right: 14 })
            .justifyContent(FlexAlign.SpaceEvenly)
            .alignSelf(ItemAlign.Center)
            .backgroundColor('#14FFFFFF')
            .backgroundBlurStyle(BlurStyle.COMPONENT_THIN)
            .border({ width: 1, color: '#52FFFFFF', radius: 32 })
            .borderRadius(32)
            .margin({ bottom: 8 })
            .translate({ y: NowPlayingMotion.rowOffset(this.transitionProgress, 4) })
            .animation({ duration: this.rowDuration(), curve: ROW_CURVE, delay: this.rowDelay(4) })
            .opacity(NowPlayingMotion.rowOpacity(this.transitionProgress, 4))
            .animation({ duration: 130, curve: Curve.EaseOut, delay: this.rowDelay(4) })
          }
        }
        .width('100%')
        .padding({ left: 20, right: 20, bottom: 0 })
      }
      .width('100%')
      .height('100%')
      // 模态全屏铺满窗口（enableSafeArea:false），头部控件行以真实状态栏
      // 高度避让；底部由控件行自身的 bottomLift 处理。
      .padding({ top: this.topInset })


      if (this.showShare) {
        LyricShareSheet({
          lyrics: this.lyrics,
          songName: this.song().displayName,
          artistName: this.song().displayArtist,
          coverSeedHex: this.coverSeedHex,
          initialSelection: this.currentLyricIndex(),
          onClose: () => {
            this.showShare = false;
          }
        })
      }

      if (this.showMatchInfo) {
        MatchSongInfoSheet({
          songJson: this.currentSongJson,
          onApplied: () => {
            // 匹配写入的是 matched*/custom* 字段，歌曲身份不变，currentSongJson
            // 的 @Watch 视作同歌更新不重载，歌词要在这里主动重载。
            void this.reloadSongData();
          },
          onClose: () => {
            this.showMatchInfo = false;
          }
        })
      }

      if (this.showEditInfo) {
        EditSongInfoSheet({
          songJson: this.currentSongJson,
          onClose: () => {
            this.showEditInfo = false;
          }
        })
      }

      if (this.showLyricOffset) {
        LyricOffsetSheet({
          onClose: () => {
            this.showLyricOffset = false;
          }
        })
      }

      if (this.showLyricFontSize) {
        LyricFontSizeSheet({
          onClose: () => {
            this.showLyricFontSize = false;
          }
        })
      }

      if (this.showSongShare) {
        SongShareSheet({
          songJson: this.currentSongJson,
          onClose: () => {
            this.showSongShare = false;
          },
          onOpenLyricCard: () => {
            this.showShare = true;
          }
        })
      }

      if (this.showSleep) {
        Column() {
          Column({ space: 4 }) {
            Text('睡眠定时')
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor(Theme.textPrimary(Theme.isDark()))
              .margin({ bottom: 8 })
            ForEach(SLEEP_OPTIONS, (option: [string, number]) => {
              Text(option[0])
                .fontSize(15)
                .fontColor(this.sleepLabel === option[0] ? Theme.primary(Theme.isDark()) : Theme.textPrimary(Theme.isDark()))
                .width('100%')
                .textAlign(TextAlign.Center)
                .padding(10)
                .onClick(() => this.setSleep(option))
            }, (option: [string, number]) => `${option[0]}_${option[1]}`)
          }
          .width('80%')
          .padding(16)
          .backgroundColor(Theme.surface(Theme.isDark()))
          .borderRadius(18)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor(Theme.scrim(Theme.isDark()))
        .onClick(() => {
          this.showSleep = false;
        })
      }
    }
    .width('100%')
    .height('100%')
    // Keep the subtree alive on the same timeline as its shared geometry.
    // S4: 播放列表走原生半模态（官方手势关闭与档位吸附），替代手工覆盖层。
    .bindSheet($$this.showQueue, this.queueSheetBuilder(), {
      detents: [SheetSize.MEDIUM, SheetSize.LARGE],
      dragBar: true,
      // 面板自带关闭键会压在标题行右侧的更多按钮上（计数右移前压的是
      // 计数文字），关闭交给下滑手势，与「词」面板同规格。
      showClose: false,
      onDisappear: () => {
        this.showQueue = false;
      }
    })
    // 评论面板与播放列表同规格；来源 JSON 先行写入 AppStorage，面板组件
    // aboutToAppear 即读（打开期间切歌经 @Watch 换绑）。
    .bindSheet($$this.showCommentSheet, this.commentSheetBuilder(), {
      detents: [SheetSize.MEDIUM, SheetSize.LARGE],
      dragBar: true,
      showClose: false,
      onDisappear: () => {
        this.showCommentSheet = false;
      }
    })
  }

  private commentSource(): CommentSource | null {
    return resolveCommentSource(this.song());
  }

  private openCommentSheet(): void {
    const source = this.commentSource();
    if (source === null) {
      return;
    }
    AppStorage.setOrCreate('ui.commentSource', CommentSourceCodec.toJson(source));
    this.showCommentSheet = true;
  }

  @Builder
  commentSheetBuilder() {
    CommentSheetContent()
  }

  @Builder
  queueSheetBuilder() {
    QueueSheetContent({
      queueJson: this.queueJson,
      onPlay: (orderIndex: number) => {
        PlayerManager.playAt(orderIndex);
      }
    })
  }

  @Builder
  lyricSettingsSheetBuilder() {
    LyricSettingsSheetContent()
  }
}

@Component
struct PlayerControlButton {
  // @Prop so icon/active/buttonSize refresh when the parent's bound state
  // changes (the play/pause icon switches on player.status; plain members
  // never re-render the child).
  @Prop icon: Resource = $r('app.media.round_play_arrow_24');
  @Prop active: boolean = false;
  @Prop buttonSize: number = 48;
  // Explicit glyph size: the enlarged transport prev/next buttons need a
  // mid-tier icon (30vp) between the default 24 and the play button's 34.
  @Prop iconSize: number = 24;
  // Solid primary disc independent of size: the lyrics-page capsule shrinks
  // the play button below the 60vp threshold but keeps it filled.
  @Prop filled: boolean = false;
  // Transport buttons carry no text, so the label has to be supplied here or a
  // screen reader announces an anonymous button (device audit 2026-08-24).
  @Prop label: string = '';
  // S2: icon tint comes from the immersive scheme (parent passes im() tokens).
  @Prop tintOn: string = '#FFFFFF';
  @Prop tintOff: string = '#B3FFFFFF';
  onTap: () => void = () => {};

  build() {
    Button() {
      Image(this.icon)
        .width(this.iconSize)
        .height(this.iconSize)
        .fillColor(this.active ? this.tintOn : this.tintOff)
    }
    .width(this.buttonSize)
    .height(this.buttonSize)
    .type(ButtonType.Circle)
    .backgroundColor(this.filled || this.buttonSize >= 60 ? Theme.primary(false) : Color.Transparent)
    .accessibilityText(this.label)
    .onClick(() => this.onTap())
  }
}

/**
 * S4: 播放列表内容（宿主用原生 bindSheet 承载：detents 双档位 + dragBar +
 * 下滑关闭，替代旧的手工 scrim+position('38%') 覆盖层——百分比 .position
 * 是布局守则明令禁止的写法，且旧实现没有进出场动画与手势关闭）。
 */@Component
struct QueueSheetContent {
  @Prop queueJson: string = '';
  onPlay: (orderIndex: number) => void = () => {};
  private scroller: Scroller = new Scroller();

  private queue(): QueueState {
    return this.queueJson.length > 0 ? QueueState.fromJson(this.queueJson) : new QueueState();
  }

  // 直读引擎而非一次性入参：弹窗在每次 queueJson 发布时重建，高亮与
  // 「定位」跟随真正的当前曲目，弹窗打开期间切歌也不会漂移。
  private orderIndex(): number {
    return PlayerManager.getCurrentQueueIndex();
  }

  private locateCurrent(): void {
    const index = this.orderIndex();
    if (index < 0 || index >= this.queue().songs.length) {
      return;
    }
    this.scroller.scrollToIndex(index, true, ScrollAlign.CENTER);
  }

  /** 标题行 2x2 点按钮的队列操作菜单：倒序播放 / 清空列表。 */
  @Builder
  queueMenuBuilder() {
    Menu() {
      MenuItem({
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.sort')).fontSize(22),
        content: '倒序播放'
      }).onClick(() => {
        PlayerManager.reverseQueue();
      })
      MenuItem({
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.trash')).fontSize(22),
        content: '清空列表'
      }).onClick(() => {
        PlayerManager.clearQueue();
      })
    }
  }

  build() {
    Column() {
      Row({ space: 8 }) {
        Text('播放列表')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.textPrimary(Theme.isDark()))
        Text(`${this.queue().songs.length} 首`)
          .fontSize(13)
          .fontColor(Theme.textSecondary(Theme.isDark()))
        Blank()

        Button() {
          Image($r('app.media.ic_my_location_24'))
            .width(22)
            .height(22)
            .fillColor(Theme.textSecondary(Theme.isDark()))
        }
        .width(40)
        .height(40)
        .type(ButtonType.Circle)
        .backgroundColor(Color.Transparent)
        .accessibilityText('定位当前播放歌曲')
        .onClick(() => this.locateCurrent())

        Button() {
          Image($r('app.media.ic_grid_dots_24'))
            .width(22)
            .height(22)
            .fillColor(Theme.textSecondary(Theme.isDark()))
        }
        .width(40)
        .height(40)
        .type(ButtonType.Circle)
        .backgroundColor(Color.Transparent)
        .accessibilityText('更多操作')
        .bindMenu(this.queueMenuBuilder)
      }
      .width('100%')
      .padding({ bottom: 10 })

      // bindSheet 的滚动内容要显式声明嵌套滚动方向，才能先滚内容再拉档位。
      List({ scroller: this.scroller }) {
        ForEach(this.queue().songs, (song: SongItem, index: number) => {
          ListItem() {
            Row({ space: 10 }) {
              Text(`${index + 1}`)
                .fontSize(13)
                .fontColor(index === this.orderIndex() ? Theme.primary(Theme.isDark()) : Theme.textDisabled(Theme.isDark()))
                .width(24)
              Column({ space: 2 }) {
                Text(song.displayName)
                  .fontSize(14)
                  .fontColor(index === this.orderIndex() ? Theme.primary(Theme.isDark()) : Theme.textPrimary(Theme.isDark()))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(song.displayArtist)
                  .fontSize(11)
                  .fontColor(Theme.textSecondary(Theme.isDark()))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              Text(formatDuration(song.durationMs))
                .fontSize(11)
                .fontColor(Theme.textDisabled(Theme.isDark()))
              // F-1：行尾 ⋮ 拉起单曲操作（下一首播放/加入队列末尾/移除），
              // 数组式 bindMenu 逐行捕获 song/index，无需子组件转参。
              Image($r('app.media.ic_more_horiz_24'))
                .width(36)
                .height(36)
                .fillColor(Theme.textSecondary(Theme.isDark()))
                .padding(9)
                .accessibilityText(`更多操作：${song.displayName}`)
                .bindMenu([
                  {
                    value: '下一首播放',
                    symbolIcon: new SymbolGlyphModifier($r('sys.symbol.play_fill')).fontSize(22),
                    action: () => {
                      void PlayerManager.insertNext(song);
                    }
                  },
                  {
                    value: '加入队列末尾',
                    symbolIcon: new SymbolGlyphModifier($r('sys.symbol.music_note_list')).fontSize(22),
                    action: () => {
                      void PlayerManager.addToQueueEnd(song);
                    }
                  },
                  {
                    value: '移除',
                    symbolIcon: new SymbolGlyphModifier($r('sys.symbol.trash')).fontSize(22),
                    action: () => {
                      void PlayerManager.removeQueueItem(index);
                    }
                  }
                ])
            }
            .width('100%')
            .padding(8)
            .onClick(() => this.onPlay(index))
          }
        }, (song: SongItem, index: number) => `${song.platform}_${song.audioId}_${song.id}_${index}`)
          // F-1：原生长按拖拽排序（List 内 ForEach 使能 onMove，框架负责长按、
          // 让位与边缘自动滚动）；key 带序号，移动后强制行重建对齐新位置。
          .onMove((from: number, to: number) => {
            PlayerManager.moveQueueItem(from, to);
          })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .width('100%')
      .nestedScroll({ scrollForward: NestedScrollMode.PARENT_FIRST, scrollBackward: NestedScrollMode.SELF_FIRST })
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16, top: 8, bottom: this.safeBottom() })
  }

  private safeBottom(): number {
    return 16;
  }
}

/**
 * 「词」按钮拉起的歌词设置面板内容：与设置页「歌词设置」分区共用
 * LyricSettingsRows，保证两处展示与生效的配置一致。材质背景由宿主的
 * bindSheet blurStyle 提供，这里只负责标题与滚动内容。
 */
@Component
struct LyricSettingsSheetContent {
  build() {
    Column() {
      Text('歌词设置')
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor(Theme.textPrimary(Theme.isDark()))
        .width('100%')
        .padding({ bottom: 10 })

      Scroll() {
        LyricSettingsRows({ transparentBg: true })
      }
      .scrollBar(BarState.Off)
      .width('100%')
      .layoutWeight(1)
      .align(Alignment.Top)
      .nestedScroll({ scrollForward: NestedScrollMode.PARENT_FIRST, scrollBackward: NestedScrollMode.SELF_FIRST })
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16, top: 8, bottom: 16 })
  }
}
