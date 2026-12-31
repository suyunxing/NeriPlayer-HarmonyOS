// SPDX-License-Identifier: GPL-3.0

import { AnnualReport } from '../../data/annual/AnnualReport';
import { PlaybackStatsRepository } from '../../data/PlaybackStatsRepository';
import { PlayerManager } from '../../player/PlayerManager';
import { AnnualSoundtrackSession } from '../../player/annual/AnnualSoundtrackSession';
import { AnnualPalette, paletteFor } from '../annual/AnnualPalette';
import { chapterAlbums } from '../annual/AnnualArtwork';
import { AnnualChapter } from '../annual/AnnualChapter';
import { AnnualPoster } from '../annual/AnnualPoster';
import { AnnualEdition } from '../annual/AnnualEdition';
import { annualAccent, annualChapters, chapterSongs, chapterTrack, featuredSeason, replaySongs } from '../annual/AnnualStory';
import { CoverArtColorCache } from '../theme/CoverArtColorCache';
import { Router } from '../Router';

@Component
export struct AnnualReportPage {
  @StorageProp('ui.topInsetVp') topInset: number = 0;
  @StorageProp('ui.bottomLiftVp') bottomInset: number = 0;
  @StorageProp('annual.generation') @Watch('invalidate') generation: number = 0;
  @StorageProp('app_foreground') foreground: boolean = true;
  @State private report: AnnualReport = new AnnualReport();
  @State private years: number[] = [];
  @State private chapters: string[] = [];
  @State private mapped: string[] = [];
  @State private page: number = 0;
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
        this.covers = edition.report.topTracks.map(row => edition.covers.get(row.id) ?? '');
        this.chapters = annualChapters(edition.report);
      }
      const cover = this.coverFor('cover');
      this.accent = annualAccent(this.report.year, CoverArtColorCache.peek(cover) ?? null);
      if (cover) {
        CoverArtColorCache.getOrLoad(cover).then((hex: string | null) => {
          if (rev === this.revision) {
            this.accent = annualAccent(edition.report.year, hex);
          }
        }).catch(() => {});
      }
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

  private coverFor(kind: string): string {
    const row = chapterTrack(this.report, kind);
    return row ? this.edition.covers.get(row.id) ?? '' : '';
  }

  private selectPeriod(kind: string, index: number): void {
    if (kind !== this.chapters[this.page] || !this.opened || this.disposed) {
      return;
    }
    if (kind === 'seasons') {
      this.season = index;
      this.palette = paletteFor(kind, index);
    } else if (kind === 'months') {
      this.month = index;
    }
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
      await this.release(false);
      if (rev !== this.revision || !this.foreground || !AnnualSoundtrackSession.canReplay()) {
        return;
      }
      PlayerManager.playPlaylist(songs, 0).catch(() => {
        this.getUIContext().getPromptAction().showToast({ message: '无法播放年度歌曲' });
      });
      Router.pop();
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
        Button(this.soundText()).id('annual.sound').height(40).fontSize(13)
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
          Column().height(3).borderRadius(2).layoutWeight(1)
            .backgroundColor(i <= this.page ? this.palette.mark : this.palette.tint)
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
        Button(AnnualSoundtrackSession.canReplay() ? '重听年度歌曲 · 将替换当前队列' : '当前播放状态仅可浏览')
          .id('annual.replay').height(44).width('100%').fontSize(14).fontColor(this.palette.paper)
          .enabled(!this.replaying && AnnualSoundtrackSession.canReplay() &&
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
                palette: paletteFor(kind, this.season), select: (n: number) => this.selectPeriod(kind, n),
                active: this.page === i && this.foreground, playableIds: this.mapped })
            }, (kind: string): string => `${this.revision}-${kind}`)
          }.vertical(true).loop(false).autoPlay(false).indicator(false).disableSwipe(!this.opened)
            .layoutWeight(1).width('100%').onChange((index: number) => {
              if (index >= 0 && index < this.chapters.length && this.opened) {
                this.page = index;
                this.palette = paletteFor(this.chapters[index], this.season);
                this.cue();
              }
            })
          Column({ space: 5 }) {
            this.controls()
          }.padding({ left: 18, right: 18 }).width('100%')
        }
      }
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
