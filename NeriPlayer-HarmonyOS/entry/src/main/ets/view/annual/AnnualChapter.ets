// SPDX-License-Identifier: GPL-3.0

import { accessibility } from '@kit.AccessibilityKit';
import { Logger } from '../../app/Logger';
import { annualDuration, AnnualMonth, AnnualReport, AnnualTotals, AnnualTrack } from '../../data/annual/AnnualReport';

const INK = '#11131F';
const PAPER = '#FAF8F4';
const MUTED = '#BCC1D5';
const GROOVES: number[] = [47, 51, 55, 59, 63, 67, 71, 75, 79, 83, 87, 91];

function dayLabel(day: string): string {
  return day ? `${Number(day.slice(5, 7))} 月 ${Number(day.slice(8))} 日` : '';
}

function totalsLabel(row: AnnualTotals): string {
  if (row.listenMs === 0) {
    return `播放 ${row.playCount} 次`;
  }
  return row.playCount ? `播放 ${row.playCount} 次 · ${annualDuration(row.listenMs)}` : annualDuration(row.listenMs);
}

function busiestMonth(report: AnnualReport): AnnualMonth {
  let best = new AnnualMonth();
  for (const month of report.months) {
    if (month.listenMs > best.listenMs) {
      best = month;
    }
  }
  return best;
}

@Component
export struct AnnualChapter {
  @Prop report: AnnualReport = new AnnualReport();
  @Prop kind: string = 'cover';
  @Prop accent: string = '#FFD59A';
  @Prop cover: string = '';
  @Prop @Watch('updateMotion') active: boolean = false;
  @Prop playableIds: string[] = [];
  @State private moving: boolean = false;

  aboutToAppear(): void {
    this.updateMotion();
  }

  // One short highlight sweep on entry. No clock, playback dependency or off-screen loop.
  private updateMotion(): void {
    try {
      this.moving = this.active && !accessibility.isAnimationReduceEnabledSync();
    } catch {
      this.moving = false;
      Logger.warn('annual chapter: reduce motion setting unavailable');
    }
  }

  @Builder
  private eyebrow(label: string) {
    Text(`${this.report.year}   /   ${label}`)
      .fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.accent).letterSpacing(2)
      .textAlign(TextAlign.Center)
  }

  @Builder
  private headline(label: string, size: number) {
    Text(label)
      .fontColor(PAPER).fontSize(size).fontWeight(FontWeight.Bold)
      .textAlign(TextAlign.Center).wordBreak(WordBreak.BREAK_WORD).width('100%')
  }

  @Builder
  private caption(label: string) {
    Text(label).fontSize(16).fontColor(MUTED).textAlign(TextAlign.Center).wordBreak(WordBreak.BREAK_WORD)
  }

  @Builder
  private record(size: number, artwork: boolean) {
    Stack() {
      Column()
        .width('95%').aspectRatio(1).borderRadius('50%')
        .sweepGradient({
          center: ['50%', '50%'],
          colors: [['#181B2A', 0], ['#34374C', 0.12], ['#191D2D', 0.26],
            [this.accent, 0.36], ['#30354B', 0.41], ['#151725', 0.53],
            ['#393B53', 0.69], [this.accent, 0.85], ['#262A42', 0.9], ['#181B2A', 1]]
        })
        .rotate({ angle: this.moving ? 0 : -32 })
        .animation({ duration: this.moving ? 820 : 0, curve: Curve.EaseOut })
      ForEach(GROOVES, (diameter: number, i: number) => {
        Circle().width(`${diameter}%`).aspectRatio(1).fill(Color.Transparent)
          .stroke(i % 3 === 0 ? '#50FFFFFF' : '#80070813').strokeWidth(1)
      }, (diameter: number): string => `${diameter}`)
      Circle().width('99%').aspectRatio(1).fill(Color.Transparent).stroke(this.accent).strokeWidth(1).opacity(0.45)
      Circle().width('43%').aspectRatio(1).fill(this.accent)
      Text(`${this.report.year}`)
        .fontSize(26).fontWeight(FontWeight.Bold).fontColor(INK).maxFontScale(1.1)
        .width('39%').maxLines(1).minFontSize(10).maxFontSize(26).textAlign(TextAlign.Center)
      if (artwork && this.cover) {
        Image(this.cover).width('40%').aspectRatio(1).borderRadius('50%').objectFit(ImageFit.Cover)
          .autoResize(true).draggable(false)
      }
    }
    .width('82%').constraintSize({ maxWidth: size }).aspectRatio(1)
    .accessibilityLevel('no-hide-descendants')
  }

  @Builder
  private coverStory() {
    this.eyebrow('年度听歌报告')
    this.record(284, true)
    this.headline('这一年，听见你', 34)
    this.caption(`${this.report.metrics.activeDays} 个听歌的日子，${this.report.metrics.trackCount} 首歌`)
  }

  @Builder
  private totalStory() {
    this.eyebrow('听歌时光')
    this.record(198, false)
    this.caption(`有 ${this.report.metrics.activeDays} 天，留下了听歌记录`)
    this.headline(this.report.metrics.listenMs > 0 ? annualDuration(this.report.metrics.listenMs) :
      `播放 ${this.report.metrics.playCount} 次`, 38)
    this.caption(`共听过 ${this.report.metrics.trackCount} 首歌` +
      (this.report.metrics.listenMs && this.report.metrics.playCount ? `，播放 ${this.report.metrics.playCount} 次` : ''))
  }

  @Builder
  private streakStory() {
    this.eyebrow('最长连续收听')
    this.headline(`连续 ${this.report.highlights.streakDays} 天`, 44)
    Row({ space: 6 }) {
      ForEach(GROOVES, (diameter: number) => {
        Circle().fill(this.accent).layoutWeight(1).aspectRatio(1).opacity(diameter / 100)
      }, (diameter: number): string => `${diameter}`)
    }.width('76%').constraintSize({ maxWidth: 300 }).margin({ top: 20, bottom: 20 }).accessibilityLevel('no')
    this.caption(`从 ${dayLabel(this.report.highlights.streakStart)} 到 ${dayLabel(this.report.highlights.streakEnd)}`)
    this.headline('每天都有歌作伴', 26)
  }

  @Builder
  private wave(peak: AnnualMonth) {
    Row() {
      ForEach(this.report.months, (month: AnnualMonth) => {
        Column({ space: 8 }) {
          Row({ space: 2 }) {
            ForEach([0.46, 1, 0.68], (scale: number) => {
              Column().width('14%').borderRadius(6)
                .height(4 + 116 * scale * month.listenMs / Math.max(1, peak.listenMs))
                .backgroundColor(month.listenMs > 0 ? this.accent : '#54586E')
                .opacity(month.month === peak.month ? 1 : 0.62)
            }, (scale: number): string => `${scale}`)
          }.width('100%').height(120).justifyContent(FlexAlign.Center)
          Text(`${month.month}`).fontColor(month.month === peak.month ? this.accent : MUTED)
            .fontSize(11).maxFontScale(1.15)
        }.layoutWeight(1)
      }, (month: AnnualMonth): string => `${month.month}`)
    }.width('100%').accessibilityLevel('no-hide-descendants')
  }

  @Builder
  private monthsStory(peak: AnnualMonth) {
    this.eyebrow('月度声纹')
    this.headline(`${peak.month} 月，听得最久`, 29)
    this.caption(annualDuration(peak.listenMs))
    this.wave(peak)
    ForEach(this.report.months, (month: AnnualMonth) => {
      if (month.listenMs > 0 || month.playCount > 0) {
        Row({ space: 12 }) {
          Text(`${month.month} 月`).fontSize(15).fontColor(this.accent)
          Column({ space: 4 }) {
            Text(totalsLabel(month)).fontSize(15).fontColor(PAPER)
            if (month.track) {
              Text(`听得最久：${month.track.title || '未命名歌曲'}`)
                .fontSize(14).fontColor(MUTED).wordBreak(WordBreak.BREAK_WORD)
            }
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        }.width('100%').padding({ left: 12, right: 12 })
      }
    }, (month: AnnualMonth): string => `${month.month}`)
  }

  @Builder
  private peakStory() {
    this.eyebrow('单日收听之最')
    this.headline(dayLabel(this.report.highlights.peakDay), 36)
    this.caption(`那天，音乐响了 ${annualDuration(this.report.highlights.peakMs)}`)
    this.record(186, true)
    if (this.report.highlights.track) {
      this.caption('当天听得最久的一首')
      this.headline(this.report.highlights.track.title || '未命名歌曲', 24)
      this.caption(this.report.highlights.track.artist || '未知歌手')
    }
  }

  @Builder
  private trackStory() {
    this.eyebrow('年度歌曲  ·  01')
    this.record(234, true)
    if (this.report.topTracks.length) {
      this.headline(this.report.topTracks[0].title || '未命名歌曲', 30)
      this.caption(this.report.topTracks[0].artist || '未知歌手')
      this.headline(totalsLabel(this.report.topTracks[0]), 21)
    }
  }

  @Builder
  private artistStory() {
    this.eyebrow('年度歌手  ·  01')
    this.record(204, true)
    if (this.report.topArtists.length) {
      this.caption('在可识别的歌手中，排名第一的是')
      this.headline(this.report.topArtists[0].name || '未知歌手', 32)
      this.caption(totalsLabel(this.report.topArtists[0]))
      this.caption(`其中一首，${this.report.topArtists[0].track.title || '未命名歌曲'}`)
    }
  }

  @Builder
  private ticketRow(track: AnnualTrack, rank: number, playable: boolean) {
    Row({ space: 12 }) {
      Text(`${rank}`.padStart(2, '0')).fontSize(18).fontWeight(FontWeight.Medium)
        .fontColor(playable ? this.accent : '#9194A5')
      Column({ space: 4 }) {
        Text(track.title || '未命名歌曲').fontSize(17).fontWeight(FontWeight.Medium)
          .fontColor(playable ? PAPER : '#A4A6B4').wordBreak(WordBreak.BREAK_WORD)
        Text(`${track.artist || '未知歌手'} · ${totalsLabel(track)}${playable ? '' : ' · 暂不可重听'}`)
          .fontSize(13).fontColor(playable ? MUTED : '#9396A8').wordBreak(WordBreak.BREAK_WORD)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
    }.width('100%').padding({ left: 18, right: 18 })
  }

  @Builder
  private ticketStory() {
    Column({ space: 16 }) {
      this.eyebrow('年度听歌票根')
      this.headline('这一年的歌单', 28)
      this.caption(`${this.report.metrics.trackCount} 首歌 · ${this.report.metrics.activeDays} 个听歌日`)
      Row({ space: 10 }) {
        Circle().width(20).height(20).fill(INK).margin({ left: -10 })
        ForEach(GROOVES, (diameter: number) => {
          Column().height(1).layoutWeight(1).backgroundColor('#666A81')
        }, (diameter: number): string => `${diameter}`)
        Circle().width(20).height(20).fill(INK).margin({ right: -10 })
      }.width('100%').accessibilityLevel('no')
      ForEach(this.report.topTracks.slice(0, 10), (track: AnnualTrack, i: number) => {
        this.ticketRow(track, i + 1, this.playableIds.includes(track.id))
      }, (track: AnnualTrack, i: number): string => `${i}-${track.id}`)
      Text('NeriPlayer').fontSize(14).fontColor(this.accent).letterSpacing(3).margin({ top: 6 })
    }
    .padding({ top: 24, bottom: 24 }).width('100%').borderRadius(22).clip(true)
    .linearGradient({ angle: 156, colors: [['#30314A', 0], ['#1B1F30', 0.45], ['#222439', 1]] })
  }

  build() {
    Scroll() {
      Column({ space: 17 }) {
        if (this.kind === 'cover') {
          this.coverStory()
        } else if (this.kind === 'total') {
          this.totalStory()
        } else if (this.kind === 'streak') {
          this.streakStory()
        } else if (this.kind === 'months') {
          this.monthsStory(busiestMonth(this.report))
        } else if (this.kind === 'peak') {
          this.peakStory()
        } else if (this.kind === 'track') {
          this.trackStory()
        } else if (this.kind === 'artist') {
          this.artistStory()
        } else if (this.kind === 'ticket') {
          this.ticketStory()
        }
      }.width('100%').padding({ top: 14, bottom: 14 })
    }
    .width('100%').height('100%')
    .nestedScroll({ scrollForward: NestedScrollMode.SELF_FIRST, scrollBackward: NestedScrollMode.SELF_FIRST })
    .edgeEffect(EdgeEffect.None).scrollBar(BarState.Auto)
    .onAppear(() => this.updateMotion())
  }
}
