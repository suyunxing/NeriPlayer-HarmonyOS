// SPDX-License-Identifier: GPL-3.0

import { AbilityConstant, UIAbility, Want, Configuration, ConfigurationConstant } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { SettingsRepository } from '../data/SettingsRepository';
import { PlayerManager } from '../player/PlayerManager';
import { AnnualCoordinator } from '../data/annual/AnnualCoordinator';
import { AnnualSoundtrackSession } from '../player/annual/AnnualSoundtrackSession';
import { AVSessionManager } from '../player/AVSessionManager';
import { DownloadEngine } from '../download/DownloadEngine';
import { NeteaseCookieRepository } from '../data/auth/NeteaseCookieRepository';
import { BiliCookieRepository } from '../data/auth/BiliCookieRepository';
import { GitHubConfigRepository } from '../sync/github/GitHubConfigRepository';
import { WebDavConfigRepository } from '../sync/webdav/WebDavConfigRepository';
import { SystemBars } from '../util/SystemBars';
import { AppColorMode } from '../util/AppColorMode';
import { WindowMetrics } from '../util/WindowMetrics';
import { ListenTogetherSessionManager } from '../listentogether/ListenTogetherSessionManager';
import { CrashEventWatcher } from '../app/diagnostics/CrashEventWatcher';
import { StableKeyMigration } from '../data/StableKeyMigration';
import { LocalDirectoryScanner } from '../data/LocalDirectoryScanner';
import { AutoSyncScheduler } from '../sync/AutoSyncScheduler';
import { SyncService } from '../sync/SyncService';
import { SyncReport } from '../sync/SyncReport';
import { SourceSyncCoordinator } from '../sourcesync/SourceSyncCoordinator';
import { installSearchPinyinResolver } from '../util/search/SongPinyinSource';
import { PlaybackCardBridge } from '../player/PlaybackCardBridge';
import { rpc } from '@kit.IPCKit';

const TAG: string = 'EntryAbility';
const DOMAIN: number = 0x4E50;

export default class EntryAbility extends UIAbility {
  private annualYear: number = 0;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, 'Ability onCreate');
    SettingsRepository.initialize(this.context);
    // F-9：注入歌单/搜索拼音匹配能力（pinyin-pro，纯离线）。
    installSearchPinyinResolver();
    // F-12：播放控制桌面卡片——应用侧推送桥 + call 事件接收（卡片按钮把
    // UIAbility 拉到后台执行，不弹界面；应用被杀时冷启动后队列已在
    // PlayerManager.initialize 内恢复）。
    PlaybackCardBridge.start(this.context);
    this.registerPlaybackCardCallee();
    // Start the diagnostics loop before Index resolves the startup phase:
    // init() pulls this app's fault history, arms the SafeMode flag when a
    // fault falls inside the window since the previous launch (the crash or
    // freeze that killed the last session), then subscribes for live fault
    // events. Index @Watch-es the flag so a late arm still switches.
    CrashEventWatcher.init(this.context);
    AppStorage.setOrCreate('abilityContext', this.context);
    // Seed the system dark flag from the ability configuration. Hardcoding
    // false made a cold start under system dark mode paint the light palette:
    // onConfigurationUpdate only fires when the system theme actually changes,
    // so the wrong value survived the whole session.
    AppStorage.setOrCreate('systemDark',
      this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    // 系统字体缩放（MiniPlayer 字号封顶用，上游 #357）：onCreate 播种一次，
    // 后续变更走 onConfigurationUpdate。默认值 1 兜底旧配置缺字段。
    AppStorage.setOrCreate('systemFontScale', this.context.config.fontSizeScale ?? 1);
    // 冷启动即把已保存的深色模式选择交给系统，让首帧、系统弹窗与 sys.color.*
    // 资源都落在同一档配色上（'auto' 对应 COLOR_MODE_NOT_SET，即交还系统）。
    AppColorMode.apply(this.context,
      SettingsRepository.getString(SettingsRepository.KEY_DARK_MODE, 'auto'));
    PlayerManager.initialize(this.context);
    ListenTogetherSessionManager.getInstance().start();
    DownloadEngine.init(this.context);
    // Local music library scan root: re-activate the persisted read grant so
    // a cold-start library refresh can enumerate without a new pick.
    LocalDirectoryScanner.activatePersistedPermission(
      SettingsRepository.getString(SettingsRepository.KEY_LOCAL_SCAN_DIRECTORY_URI, ''));
    NeteaseCookieRepository.init();
    BiliCookieRepository.init();
    GitHubConfigRepository.init();
    WebDavConfigRepository.init();
  }

  private registerPlaybackCardCallee(): void {
    // call 事件（卡片 postCardAction）把本 singleton UIAbility 拉到后台并
    // 调用该方法；params = {formId, action: toggle|prev|next}。
    this.callee.on('playbackCardControl', (data: rpc.MessageSequence): rpc.Parcelable => {
      PlaybackCardBridge.handleControlCall(data.readString());
      return new PlaybackCardAck();
    });
  }

  onDestroy(): void {
    AnnualSoundtrackSession.interrupt();
    PlayerManager.flushPlaybackStatsAsync();
    PlayerManager.persistNow();
    PlayerManager.shutdown().catch(() => hilog.warn(DOMAIN, TAG, 'Playback shutdown failed'));
    ListenTogetherSessionManager.getInstance().destroy().catch((error: Object): void => {
      hilog.warn(DOMAIN, TAG, 'Listen Together destroy failed: %{public}s', (error as Error).message);
    });
    hilog.info(DOMAIN, TAG, 'Ability onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(DOMAIN, TAG, 'Ability onWindowStageCreate');
    const dark = this.isDark();
    this.applyEdgeToEdge(windowStage, dark);
    SystemBars.apply(this.context, dark);
    // 必须在 loadContent 之前：首帧就要拿到断点与真实避让区，否则大屏设备会先
    // 按窄屏画一帧底部 Tab 栏再跳成侧边栏，而跨断点重建会白丢一次页面状态。
    WindowMetrics.start(windowStage);
    // 同样在 loadContent 之前等待登录凭据恢复：每个页面的 aboutToAppear 都在
    // loadContent 之后执行，凭据先就位才能保证首屏请求带上 MUSIC_U（否则
    // 冷启动首个 weapi 请求以匿名会话发出，杀进程重启后表现为掉登录）。
    // onCreate 里的 init() 调用已让恢复在本阶段并行推进，这里通常只等余下尾延。
    // 稳定键 SHA-256 迁移必须最先完成：页面与播放器恢复一旦以新算法读写
    // 歌单/统计/下载编目，而存量键还是旧 FNV 算法，就会造成一次性孤儿数据。
    StableKeyMigration.runIfNeeded()
      .then(() => NeteaseCookieRepository.init())
      .then(() => BiliCookieRepository.init())
      .then(() => {
        this.annualYear = new Date().getFullYear();
        AnnualCoordinator.start();
        windowStage.loadContent('pages/Index', (error) => {
          if (error.code) {
            hilog.error(DOMAIN, TAG, 'Failed to load content: %{public}s', JSON.stringify(error));
            return;
          }
          hilog.info(DOMAIN, TAG, 'Content loaded');
          // 自动静默同步（清单 §1.5）：runner 注入避免仓库层反向依赖 SyncService，
          // 启动节流、变更防抖与后台延迟任务注册都收敛在 AutoSyncScheduler。
          AutoSyncScheduler.setRunner((): Promise<SyncReport | null> => SyncService.syncConfigured());
          AutoSyncScheduler.setBundleName(this.context.abilityInfo.bundleName);
          AutoSyncScheduler.scheduleStartupSync();
          AutoSyncScheduler.updateDelayedWorkRegistration();
          // 第三方歌单镜像同步：每次冷启动节流执行一次（默认 30 分钟窗口，延迟
          // 15s 让启动网络任务先行），无镜像来源时为纯内存检查零成本跳过。
          SourceSyncCoordinator.scheduleStartupSync();
        });
      });
  }

  onWindowStageDestroy(): void {
    AnnualSoundtrackSession.interrupt();
    WindowMetrics.stop();
    PlayerManager.flushPlaybackStatsAsync();
  }

  onForeground(): void {
    AVSessionManager.refreshCast();
    AppStorage.setOrCreate('app_foreground', true);
    const year = new Date().getFullYear();
    if (this.annualYear > 0 && this.annualYear !== year) {
      this.annualYear = year;
      AnnualCoordinator.refresh().catch(() => hilog.warn(DOMAIN, TAG, 'Annual refresh deferred'));
    }
    // 上游 #359：回前台恢复一起听会话——断线/卡死 CONNECTING 重连，或在连
    // 状态经 ping 探测 + 状态刷新复核（5s 无响应强制重建）。
    ListenTogetherSessionManager.getInstance().onApplicationForegrounded();
  }

  onBackground(): void {
    AppStorage.setOrCreate('app_foreground', false);
    AnnualSoundtrackSession.interrupt();
    PlayerManager.flushPlaybackStatsAsync();
    PlayerManager.persistNow();
    ListenTogetherSessionManager.getInstance().onApplicationBackgrounded();
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    const dark = newConfig.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    AppStorage.setOrCreate('systemDark', dark);
    AppStorage.setOrCreate('systemFontScale', newConfig.fontSizeScale ?? 1);
    SystemBars.apply(this.context, dark);
  }

  private isDark(): boolean {
    const mode = SettingsRepository.getString(SettingsRepository.KEY_DARK_MODE, 'auto');
    if (mode === 'dark') {
      return true;
    }
    if (mode === 'light') {
      return false;
    }
    const systemDark = AppStorage.get<boolean>('systemDark');
    return systemDark === true;
  }

  private applyEdgeToEdge(windowStage: window.WindowStage, dark: boolean): void {
    try {
      const mainWindow = windowStage.getMainWindowSync();
      // Non-fullscreen on purpose: ArkUI then keeps every page's content inside
      // the safe area by itself. A previous immersive attempt with
      // setWindowLayoutFullScreen(true) placed page headers under the status
      // bar on API 24 phone emulators. Immersion instead comes from transparent
      // system bars plus expandSafeArea background layers (Index/MainShell), so
      // the bars show the app background rather than a separate colour block.
      mainWindow.setWindowLayoutFullScreen(false);
      mainWindow.setWindowSystemBarEnable(['status', 'navigation']);
      mainWindow.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        // Follow the resolved theme from the very first frame. The hardcoded
        // white this replaces left status bar text near-invisible on the light
        // palette until SystemBars.apply resolved its async window handle.
        statusBarContentColor: dark ? '#FFFFFF' : '#000000',
        navigationBarColor: '#00000000',
        navigationBarContentColor: dark ? '#FFFFFF' : '#000000'
      });
    } catch (error) {
      const e = error as Error;
      hilog.warn(DOMAIN, TAG, 'applyEdgeToEdge failed: %{public}s', e.message);
    }
  }
}


/** call 事件应答占位（callee 回调必须返回 Parcelable）。 */
class PlaybackCardAck implements rpc.Parcelable {
  marshalling(_data: rpc.MessageSequence): boolean {
    return true;
  }

  unmarshalling(_data: rpc.MessageSequence): boolean {
    return true;
  }
}
