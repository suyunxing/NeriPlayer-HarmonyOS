// SPDX-License-Identifier: GPL-3.0

import { AnnualReport } from '../../data/annual/AnnualReport';
import { PlaybackStatsRepository } from '../../data/PlaybackStatsRepository';
import { PlaybackConstants } from '../../player/PlaybackConstants';
import { AnnualSoundtrackSession } from '../../player/annual/AnnualSoundtrackSession';
import { accessibility } from '@kit.AccessibilityKit';
import { annualCursor, pageOffset } from '../annual/AnnualMotion';
import { AnnualPalette, paletteFor, coverPalette, transitionPalette } from '../annual/AnnualPalette';
import { annualCoverUrl, chapterAlbums, colourSubject } from '../annual/AnnualArtwork';
import { AnnualChapter, AnnualChapterFrame } from '../annual/AnnualChapter';
import { AnnualPoster } from '../annual/AnnualPoster';
import { AnnualEdition } from '../annual/AnnualEdition';
import { annualAccent, annualChapters, chapterSongs, chapterTrack, featuredSeason, replaySongs } from '../annual/AnnualStory';
import { annualCoverSeed } from '../annual/AnnualCoverSeed';
import { CoverColorCacheCore } from '../theme/CoverColorCacheCore';
import { Router } from '../Router';

@Component
export struct AnnualReportPage {
  @StorageProp('ui.topInsetVp') topInset: number = 0;
  @StorageProp('ui.bottomLiftVp') bottomInset: number = 0;
  @StorageProp(PlaybackConstants.CAST_PHASE) castPhase: string = 'local';
  @StorageProp('annual.generation') @Watch('invalidate') generation: number = 0;
  @StorageProp('app_foreground') @Watch('visibilityChanged') foreground: boolean = true;
  @State private report: AnnualReport = new AnnualReport();
  @State private years: number[] = [];
  @State private chapters: string[] = [];
  @State private mapped: string[] = [];
  @State private page: number = 0;
  @State private cursor: number = 0;
  @State private motion: boolean = false;
  private tones: AnnualPalette[] = [];
  private frames: AnnualChapterFrame[] = [];
  private tintStep: number = -1;
  private colours: CoverColorCacheCore = new CoverColorCacheCore(annualCoverSeed, 32);
  private subjects: string[] = [];
  private listening: boolean = false;
  private readonly reduceChanged = (reduced: boolean): void => {
    if (!this.disposed) {
      this.motion = !reduced;
      this.settle(this.page);
    }
  };
  @State private palette: AnnualPalette = paletteFor('cover', 0);
  @State private season: number = 0;
  @State private month: number = 0;
  @State private covers: string[] = [];
  @State private loading: boolean = true;
  @State private failed: boolean = false;
  @State private opened: boolean = false;
  @State private sound: boolean = true;
  @State private status: string = '';
  @State private accent: string = '#B1EADA';
  @State private archived: boolean = false;
  @State private replaying: boolean = false;
  loadEdition: (year: number, cancelled: () => boolean) => Promise<AnnualEdition> = AnnualEdition.load;
  private edition: AnnualEdition = new AnnualEdition();
  private swiper: SwiperController = new SwiperController();
  private session: AnnualSoundtrackSession | null = null;
  private revision: number = 0;
  private disposed: boolean = false;

  aboutToAppear(): void {
    this.disposed = false;
    try {
      this.motion = !accessibility.isAnimationReduceEnabledSync();
      accessibility.onAnimationReduceStateChange(this.reduceChanged);
      this.listening = true;
    } catch {
      this.motion = false;
    }
    this.load(0);
  }

  private async release(resume: boolean): Promise<void> {
    const current = this.session;
    this.session = null;
    if (current) {
      await current.close(resume && this.foreground);
    }
  }

  private leave(): void {
    if (this.disposed) {
      return;
    }
    this.disposed = true;
    this.revision++;
    if (this.listening) {
      this.listening = false;
      try {
        accessibility.offAnimationReduceStateChange(this.reduceChanged);
      } catch {
        // The ability can already be detached during teardown.
      }
    }
    this.release(!this.replaying);
    Router.notifyReturned();
  }

  aboutToDisappear(): void {
    this.leave();
  }

  private invalidate(): void {
    if (!this.disposed) {
      this.load(0);
    }
  }

  private async load(year: number): Promise<void> {
    const rev = ++this.revision;
    this.loading = true;
    this.failed = false;
    this.opened = false;
    this.status = '';
    this.page = 0;
    this.cursor = 0;
    this.subjects = [];
    this.tones = [];
    this.frames = [];
    this.tintStep = -1;
    this.colours = new CoverColorCacheCore(annualCoverSeed, 32);
    this.chapters = [];
    this.palette = paletteFor('cover', 0);
    this.covers = [];
    this.years = [];
    this.mapped = [];
    this.edition = new AnnualEdition();
    this.report = new AnnualReport();
    try {
      await this.release(true);
      const edition = await this.loadEdition(year, (): boolean => rev !== this.revision);
      if (rev !== this.revision) {
        return;
      }
      this.edition = edition;
      this.years = edition.years;
      this.report = edition.report;
      this.archived = edition.archived;
      this.mapped = Array.from(edition.songs.keys());
      if (this.report.metrics.activeDays) {
        this.season = featuredSeason(edition.report);
        const months = edition.report.months;
        let selected = 0;
        for (let i = 1; i < months.length; i++) {
          if (months[i].listenMs > months[selected].listenMs) {
            selected = i;
          }
        }
        this.month = selected;
        this.covers = edition.report.topTracks.map(row => annualCoverUrl(edition.covers.get(row.id) ?? ''));
        this.chapters = annualChapters(edition.report);
      }
      this.prepareColours();
    } catch (_error) {
      if (rev === this.revision) {
        this.failed = true;
      }
    } finally {
      if (rev === this.revision) {
        this.loading = false;
      }
    }
  }

  private prepareColours(): void {
    const season = this.season;
    const kinds = this.chapters;
    this.tones = kinds.map((kind: string): AnnualPalette => paletteFor(kind, season));
    const enabled = this.motion && this.foreground;
    this.frames = this.tones.map((tone: AnnualPalette, i: number): AnnualChapterFrame =>
      new AnnualChapterFrame(tone, pageOffset(i, 0, enabled)));
    this.palette = this.tones[0] ?? paletteFor('cover', 0);
    this.refreshColours();
  }

  private refreshColours(): void {
    if (!this.foreground || this.disposed || this.chapters.length === 0) {
      return;
    }
    // Only the visible chapter and its direct neighbours. Images are never requested on a scroll frame.
    for (const i of [this.page, this.page + 1, this.page - 1]) {
      if (i >= 0 && i < this.chapters.length) {
        this.loadColour(i);
      }
    }
  }

  private loadColour(index: number): void {
    const kind = this.chapters[index];
    const season = this.season;
    const month = this.month;
    const key = `${kind}:${kind === 'seasons' ? season : kind === 'months' ? month : 0}`;
    if (this.subjects[index] === key) {
      return;
    }
    this.subjects[index] = key;
    const url = colourSubject(this.edition.report, this.edition.covers, kind, season, month);
    const rev = this.revision;
    const apply = (seed: string | null): void => {
      if (rev !== this.revision || this.disposed || this.subjects[index] !== key) {
        return;
      }
      const next = coverPalette(kind, season, seed);
      const update = (): void => {
        this.tones[index] = next;
        if (kind === 'track') {
          this.accent = annualAccent(this.report.year, seed);
        }
        this.tintStep = -1;
        if (this.cursor === index) {
          this.palette = next;
          this.frames[index].palette = next;
        } else if (Math.abs(this.cursor - index) >= 1) {
          this.frames[index].palette = next;
        }
      };
      if (this.cursor === index && this.motion && this.foreground && !this.loading) {
        this.getUIContext().animateTo({ duration: 260, curve: Curve.EaseOut }, update);
      } else {
        update();
      }
    };
    if (!url) {
      apply(null);
      return;
    }
    const cached = this.colours.peek(url);
    if (cached !== undefined) {
      apply(cached);
      return;
    }
    if (kind === 'seasons' || kind === 'months') {
      apply(null);
    }
    this.colours.getOrLoad(url).then(apply);
  }

  private follow(index: number, position: number): void {
    if (!this.motion || !this.foreground || !this.opened || this.loading || this.disposed) {
      return;
    }
    const value = annualCursor(index, position, this.chapters.length, this.cursor);
    if (value === this.cursor) {
      return;
    }
    this.cursor = value;
    const from = Math.floor(value);
    const to = Math.ceil(value);
    // Keep the geometry continuous; only quantize the expensive palette interpolation.
    const step = Math.round(value * 64);
    if (step !== this.tintStep) {
      this.tintStep = step;
      this.palette = transitionPalette(this.tones[from], this.tones[to], step / 64 - from);
    }
    this.paint(from, value);
    if (to !== from) {
      this.paint(to, value);
    }
  }

  private paint(index: number, value: number): void {
    const frame = this.frames[index];
    frame.position = pageOffset(index, value, true);
    if (frame.palette !== this.palette) {
      frame.palette = this.palette;
    }
  }

  private settle(index: number): void {
    if (this.disposed || this.loading || index < 0 || index >= this.chapters.length) {
      return;
    }
    this.cursor = index;
    this.tintStep = -1;
    this.palette = this.tones[index];
    const enabled = this.motion && this.foreground;
    for (let i = 0; i < this.frames.length; i++) {
      const frame = this.frames[i];
      frame.position = pageOffset(i, index, enabled);
      frame.palette = this.tones[i];
    }
  }

  private visibilityChanged(): void {
    this.settle(this.page);
    if (this.foreground) {
      this.refreshColours();
    }
  }

  private coverFor(kind: string): string {
    const row = chapterTrack(this.report, kind);
    return row ? annualCoverUrl(this.edition.covers.get(row.id) ?? '') : '';
  }

  private selectPeriod(kind: string, index: number): void {
    if (kind !== this.chapters[this.page] || !this.opened || this.disposed) {
      return;
    }
    if (kind === 'seasons') {
      this.season = index;
    } else if (kind === 'months') {
      this.month = index;
    }
    this.loadColour(this.page);
    this.cue();
  }

  private cue(): void {
    if (!this.opened || !this.sound || this.disposed || !this.foreground || this.replaying) {
      return;
    }
    if (!AnnualSoundtrackSession.canReplay()) {
      this.status = 'interrupted';
      this.sound = false;
      return;
    }
    if (!this.session) {
      const rev = this.revision;
      this.session = new AnnualSoundtrackSession((status: string): void => {
        if (rev === this.revision && this.session !== null) {
          this.status = status;
          if (status === 'interrupted') {
            this.sound = false;
            this.session = null;
          }
        }
      });
    }
    const kind = this.chapters[this.page];
    const selection = kind === 'seasons' ? this.season : (kind === 'months' ? this.month : -1);
    this.session.show(chapterSongs(this.report, kind, this.edition.songs, selection));
  }

  private soundText(): string {
    if (!this.sound) {
      return this.status === 'interrupted' ? '重新开启配乐' : '配乐已关';
    }
    if (this.status === 'silent') {
      return '暂无可用配乐';
    }
    return this.status === 'preparing' ? '准备配乐…' : '配乐已开';
  }

  private async replay(): Promise<void> {
    const songs = replaySongs(this.report, this.edition.songs);
    if (!songs.length || this.replaying || !AnnualSoundtrackSession.canReplay()) {
      return;
    }
    this.replaying = true;
    const rev = this.revision;
    try {
      const started = await AnnualSoundtrackSession.replayAfterRelease(songs, () => this.release(false),
        (): boolean => rev === this.revision && this.foreground, () => {
          this.getUIContext().getPromptAction().showToast({ message: '无法播放年度歌曲' });
        });
      if (rev !== this.revision) {
        return;
      }
      if (started) {
        Router.pop();
      } else {
        this.sound = false;
        this.status = 'interrupted';
      }
    } finally {
      this.replaying = false;
    }
  }

  @Builder
  header() {
    Row({ space: 8 }) {
      Button('退出').id('annual.exit').height(40).fontSize(14).backgroundColor(this.palette.tint)
        .fontColor(this.palette.ink).onClick(() => Router.pop())
      Blank()
      if (this.chapters.length > 0) {
        Text(`${this.page + 1} / ${this.chapters.length}`).fontColor(this.palette.soft).fontSize(13).fontWeight(FontWeight.Medium)
        Blank()
        Button(this.castPhase === 'local' ? this.soundText() : '投播中 · 仅浏览')
          .id('annual.sound').height(40).fontSize(13).enabled(this.castPhase === 'local')
          .fontColor(this.palette.ink).backgroundColor(this.palette.tint)
          .onClick(() => {
            this.sound = !this.sound;
            if (this.sound) {
              this.cue();
            } else {
              this.session?.mute();
            }
          })
      }
    }.width('100%')
    if (this.chapters.length > 0) {
      Row({ space: 4 }) {
        ForEach(this.chapters, (name: string, i: number) => {
          Stack({ alignContent: Alignment.Start }) {
            Column().width('100%').height(3)
              .scale({ x: Math.min(1, Math.max(0, this.cursor + 1 - i)), centerX: '0%' })
              .backgroundColor(this.palette.mark)
          }.height(3).borderRadius(2).layoutWeight(1).clip(true).backgroundColor(this.palette.tint)
        }, (name: string): string => name)
      }.width('100%').accessibilityLevel('no-hide-descendants')
    }
    if (!this.loading && this.page === 0) {
      Row({ space: 8 }) {
        Scroll() {
          Row({ space: 6 }) {
            ForEach(this.years, (year: number) => {
              Button(`${year}`).fontSize(15).height(36).id(`annual.year.${year}`)
                .fontColor(this.report.year === year ? this.palette.paper : this.palette.ink)
                .backgroundColor(this.report.year === year ? this.palette.ink : this.palette.tint)
                .onClick(() => this.load(year))
            }, (year: number): string => `${year}`)
          }
        }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).layoutWeight(1)
        Button('刷新').height(36).fontSize(13).fontColor(this.palette.soft).backgroundColor(this.palette.tint)
          .onClick(() => this.load(this.report.year))
      }.width('100%')
    }
  }

  @Builder
  controls() {
    Text(`${this.report.coverage.firstDay} 至 ${this.report.coverage.lastDay} · 基于现存记录` +
      (this.report.coverage.partial ? ' · 部分记录' : ''))
      .fontSize(11).fontColor(this.palette.soft).textAlign(TextAlign.Center).maxFontScale(1.35)
    if (this.archived) {
      Text(`本机定稿 · ${PlaybackStatsRepository.dayKey(this.report.generatedAt)}`)
        .fontSize(12).fontColor(this.palette.ink)
    } else if (this.report.year < new Date().getFullYear()) {
      Text('本次预览 · 尚未定稿').fontSize(12).fontColor(this.palette.ink)
    }
    if (this.page === 0) {
      Button('开启报告').id('annual.open').height(46).width('100%').fontColor(this.palette.paper)
        .backgroundColor(this.palette.ink).onClick(() => {
          this.opened = true;
          this.cue();
          this.swiper.showNext();
        })
    } else {
      Row({ space: 10 }) {
        Button('上一页').id('annual.prev').fontSize(14).height(42).backgroundColor(this.palette.tint)
          .fontColor(this.palette.ink).onClick(() => this.swiper.showPrevious())
        if (this.page < this.chapters.length - 1) {
          Button('下一页').id('annual.next').height(42).layoutWeight(1).fontColor(this.palette.paper)
            .backgroundColor(this.palette.ink).onClick(() => this.swiper.showNext())
        } else {
          Blank()
          AnnualPoster({ report: this.report })
        }
      }.width('100%')
      if (this.page === this.chapters.length - 1) {
        Button(this.castPhase === 'local' && AnnualSoundtrackSession.canReplay() ?
          '重听年度歌曲 · 将替换当前队列' : '当前播放状态仅可浏览')
          .id('annual.replay').height(44).width('100%').fontSize(14).fontColor(this.palette.paper)
          .enabled(!this.replaying && this.castPhase === 'local' && AnnualSoundtrackSession.canReplay() &&
            replaySongs(this.report, this.edition.songs).length > 0)
          .backgroundColor(this.palette.ink).onClick(() => this.replay())
      }
    }
  }

  build() {
    NavDestination() {
      Column({ space: 8 }) {
        Column({ space: 5 }) {
          this.header()
        }.width('100%').padding({ left: 17, right: 17 })
        if (this.loading) {
          Blank()
          LoadingProgress().width(40).height(40).color(this.palette.ink)
          Blank()
        } else if (this.chapters.length === 0) {
          Blank()
          Text(this.failed ? '暂时无法读取报告' : `${this.report.year} 年还没有听歌记录`)
            .fontSize(23).fontWeight(FontWeight.Bold).fontColor(this.palette.ink)
          Text(this.failed ? '请稍后刷新重试' : '年度报告只使用仍保留的每日统计，无法从累计次数还原。')
            .fontSize(15).fontColor(this.palette.soft).textAlign(TextAlign.Center)
          Blank()
          Button('返回').width('100%').fontColor(this.palette.paper).backgroundColor(this.palette.ink).onClick(() => Router.pop())
        } else {
          Swiper(this.swiper) {
            ForEach(this.chapters, (kind: string, i: number) => {
              AnnualChapter({ report: this.report, kind: kind, accent: this.accent,
                cover: this.coverFor(kind), covers: this.covers, season: this.season, month: this.month,
                albums: chapterAlbums(this.report, this.edition.covers, kind, this.season, this.month),
                frame: this.frames[i], select: (n: number) => this.selectPeriod(kind, n),
                playableIds: this.mapped })
            }, (kind: string): string => `${this.revision}-${kind}`)
          }.vertical(true).loop(false).autoPlay(false).indicator(false).disableSwipe(!this.opened)
            .id('annual.swiper').layoutWeight(1).width('100%')
            .duration(this.motion ? 460 : 0).curve(Curve.EaseOut)
            .onContentDidScroll((_selected: number, index: number, position: number, _length: number) => {
              this.follow(index, position);
            })
            .onAnimationEnd((index: number) => this.settle(index))
            .onChange((index: number) => {
              if (index >= 0 && index < this.chapters.length && this.opened && this.page !== index) {
                this.page = index;
                if (!this.motion) {
                  this.settle(index);
                }
                this.refreshColours();
                this.cue();
              }
            })
          Column({ space: 5 }) {
            this.controls()
          }.padding({ left: 18, right: 18 }).width('100%')
        }
      }
      .id('annual.report').backgroundColor(this.palette.paper)
      .constraintSize({ maxWidth: 680 }).width('100%').height('100%')
      .padding({ top: this.topInset + 6, bottom: this.bottomInset + 10 })
    }
    .backgroundColor(this.palette.paper)
    .hideTitleBar(true)
    .systemBarStyle({ statusBarContentColor: this.palette.ink })
    .onShown(() => AppStorage.setOrCreate('ui.annualVisible', true))
    .onHidden(() => {
      if (this.foreground) {
        this.release(true);
      } else {
        AnnualSoundtrackSession.interrupt();
      }
    })
    .onWillDisappear(() => this.leave())
  }
}
