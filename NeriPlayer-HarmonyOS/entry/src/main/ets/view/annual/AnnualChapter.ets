// SPDX-License-Identifier: GPL-3.0

import { pageOpacity, pageScale, sleeveShift } from './AnnualMotion';
import { AnnualArtist, annualDuration, AnnualMonth, AnnualReport, AnnualTotals, AnnualTrack } from '../../data/annual/AnnualReport';
import { AnnualSeason, annualKeyword, annualReason, annualSeasons } from './AnnualInsights';
import { AlbumPrint, arrangeAlbums, SleeveSlot } from './AnnualCoverWall';
import { AnnualPalette, seasonArt } from './AnnualPalette';

function shortDate(day: string): string {
  return `${Number(day.slice(5, 7))} 月 ${Number(day.slice(8))} 日`;
}

function totals(row: AnnualTotals): string {
  if (!row.listenMs) {
    return `播放 ${row.playCount} 次`;
  }
  return row.playCount ? `${row.playCount} 次 · ${annualDuration(row.listenMs)}` : annualDuration(row.listenMs);
}

function recordName(track: AnnualTrack): string {
  return track.title ? `《${track.title}》` : '一首未命名的歌';
}

const INK = '#142A45';
const PAPER = '#FFF7E4';
const GROOVES: number[] = [98, 94, 90, 86, 82, 75, 71, 67, 63, 59, 54];

// Only the two visible pages need to observe the current drag. Avoid copying an entire
// report and all of its album artwork into every cached Swiper child on each frame.
@Observed
export class AnnualChapterFrame {
  position: number = 0;
  palette: AnnualPalette;

  constructor(palette: AnnualPalette, position: number) {
    this.palette = palette;
    this.position = position;
  }
}

@Component
export struct AnnualChapter {
  @Prop report: AnnualReport = new AnnualReport();
  @Prop kind: string = 'cover';
  @Prop accent: string = '#FFD59A';
  @Prop cover: string = '';
  @Prop covers: string[] = [];
  @Prop albums: string[] = [];
  @ObjectLink frame: AnnualChapterFrame;
  @Prop playableIds: string[] = [];
  @Prop season: number = 0;
  @Prop month: number = 0;
  select: (index: number) => void = () => {};
  @State private artReady: boolean = false;
  private seasons: AnnualSeason[] = [];
  private longest: number = 1;
  private peakMonth: number = 0;

  aboutToAppear(): void {
    this.seasons = annualSeasons(this.report);
    for (const row of this.report.months) {
      if (row.listenMs >= this.longest && (!this.peakMonth || row.listenMs > this.longest)) {
        this.peakMonth = row.month;
        this.longest = row.listenMs;
      }
    }
  }

  @Builder
  private label(text: string) {
    Row({ space: 9 }) {
      Circle().width(8).height(8).fill(this.frame.palette.mark)
      Text(text).fontSize(13).fontColor(this.frame.palette.mark).letterSpacing(1.5).fontWeight(FontWeight.Bold)
      Blank()
      Text(`${this.report.year}`).fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.frame.palette.soft)
    }.width('100%')
  }

  @Builder
  private title(text: string, size: number = 34) {
    Text(text).fontSize(size).fontWeight(FontWeight.Bolder).fontColor(this.frame.palette.ink)
      .width('100%').wordBreak(WordBreak.BREAK_WORD).maxFontScale(1.4)
  }

  @Builder
  private note(text: string) {
    Text(text).fontSize(15).fontColor(this.frame.palette.soft).width('100%').wordBreak(WordBreak.BREAK_WORD)
  }

  @Builder
  private coverWall() {
    Stack() {
      ForEach(arrangeAlbums(this.kind, this.albums.length), (slot: SleeveSlot) => {
        if (slot.index < this.albums.length) {
          Column() {
            AlbumPrint({ url: this.albums[slot.index], hero: slot.index === 0 })
          }.width(`${slot.size}%`).aspectRatio(1)
            .rotate({ angle: slot.turn + this.frame.position * (slot.index % 2 === 0 ? 9 : -7) })
            .position({ x: `${50 + slot.x}%`, y: `${50 + slot.y}%` })
            .markAnchor({ x: '50%', y: '50%' })
            .translate({ y: sleeveShift(this.frame.position, slot.index), x: slot.x * Math.abs(this.frame.position) * 0.27 })
            .scale({ x: 1 - Math.abs(this.frame.position) * 0.15, y: 1 - Math.abs(this.frame.position) * 0.15 })
        }
      }, (slot: SleeveSlot): string => `${this.kind}-${this.kind === 'months' ? this.month : this.season}-${slot.index}`)
    }.width('100%').height('100%').clip(true).hitTestBehavior(HitTestMode.None)
      .accessibilityLevel('no-hide-descendants')
  }

  @Builder
  private scene(art: Resource, ratio: number = 1.4) {
    Stack() {
      Image(this.kind === 'seasons' ? seasonArt(this.season) :
        (this.kind === 'months' ? seasonArt(Math.floor(((this.month + 10) % 12) / 3)) : art))
        .width('100%').height('100%').objectFit(ImageFit.Cover)
        .id(this.artReady ? `annual.art.${this.kind}` : '')
        .onError(() => { this.artReady = false; })
        .onComplete((e) => { this.artReady = (e?.width ?? 0) > 0 && (e?.height ?? 0) > 0; })
        .scale({ x: 1 + Math.abs(this.frame.position) * 0.19, y: 1 + Math.abs(this.frame.position) * 0.19 })
        .translate({ y: `${-8 * this.frame.position}%` })
      if (this.albums.length > 0) {
        this.coverWall()
      }
    }.width('100%').constraintSize({ maxWidth: 440 }).aspectRatio(ratio).clip(true).accessibilityLevel('no')
  }

  @Builder
  private sleeve(url: string, art: Resource, size: number) {
    Stack() {
      Image(art).width('100%').height('100%').objectFit(ImageFit.Cover)
      if (url) {
        Image(url).width('100%').height('100%').objectFit(ImageFit.Cover).alt(art)
          .sourceSize({ width: size * 4, height: size * 4 })
      }
    }.width(size).height(size).clip(true).accessibilityLevel('no-hide-descendants')
  }

  @Builder
  private coverStory() {
    Column({ space: 2 }) {
      Row({ space: 8 }) {
        Text('NERIPLAYER').letterSpacing(2).fontColor(this.frame.palette.mark).fontSize(13).fontWeight(FontWeight.Bold)
        Divider().layoutWeight(1).color(this.frame.palette.mark)
        Text('年度听歌报告').fontColor(this.frame.palette.mark).fontSize(13).fontWeight(FontWeight.Bold)
      }.width('100%')
      Text(`${this.report.year}`).fontSize(86).letterSpacing(-3).fontWeight(FontWeight.Bolder)
        .fontColor(this.frame.palette.ink).maxFontScale(1.15)
      this.title('这一年，听见你', 34)
    }.width('100%').alignItems(HorizontalAlign.Start).padding({ left: 23, right: 23 })
    this.scene($rawfile('annual/coast.webp'), 1.34)
  }

  @Builder
  private photo(index: number, turn: number, dy: number, art: Resource) {
    Column({ space: 6 }) {
      this.sleeve(this.covers[index] ?? '', art, 110)
      Row() {
        Text(`0${index + 1}`).fontColor(INK).fontSize(11).fontWeight(FontWeight.Bold)
        Blank()
        Circle().width(7).height(7).fill('#DC583C')
      }.width(106)
    }.padding(7).backgroundColor(PAPER).shadow({ radius: 9, color: '#30172848', offsetY: 4 })
      .rotate({ angle: turn * (1 + Math.abs(this.frame.position) * 0.7) + this.frame.position * 5 })
      .translate({ x: (index - 1) * (this.report.topTracks.length === 1 ? 0 : 80),
        y: dy + sleeveShift(this.frame.position, index === 1 ? 0 : 2) })
  }

  @Builder
  private totalStory() {
    Column({ space: 12 }) {
      this.label('听歌时光')
      this.title('这一年，音乐响了')
      Text(this.report.metrics.listenMs ? annualDuration(this.report.metrics.listenMs) : `${this.report.metrics.playCount} 次`)
        .fontSize(38).fontWeight(FontWeight.Bolder).fontColor(this.frame.palette.mark).maxFontScale(1.35)
      Stack() {
        if (this.report.topTracks.length > 1) {
          this.photo(0, -13, 8, $rawfile('annual/autumn.webp'))
        }
        if (this.report.topTracks.length > 2) {
          this.photo(2, 13, 6, $rawfile('annual/summer.webp'))
        }
        if (this.report.topTracks.length > 1) {
          this.photo(1, 3, -9, $rawfile('annual/flight.webp'))
        } else {
          this.photo(0, -6, 0, $rawfile('annual/flight.webp'))
        }
      }.height(198).width('100%')
      this.title(`${this.report.metrics.trackCount} 首歌，${this.report.metrics.activeDays} 天`, 26)
      this.note(this.report.metrics.playCount ? `从 ${shortDate(this.report.coverage.firstDay)} 到 ${shortDate(this.report.coverage.lastDay)}，共播放 ${this.report.metrics.playCount} 次。` : '这些记录只留下了时长。')
    }.alignItems(HorizontalAlign.Start).padding({ left: 23, right: 23 }).width('100%')
  }

  @Builder
  private streakStory() {
    Column({ space: 12 }) {
      this.label('最长连续收听')
      this.title(`连续 ${this.report.highlights.streakDays} 天`, 44)
      this.note('一天接着一天，音乐没有缺席。')
    }.width('100%').padding({ left: 23, right: 23 })
    this.scene($rawfile('annual/train.webp'))
    Row() {
      Text(shortDate(this.report.highlights.streakStart)).fontColor(this.frame.palette.ink).margin({ right: 8 })
      Circle().width(7).height(7).fill(this.frame.palette.mark)
      Divider().layoutWeight(1).color(this.frame.palette.mark)
      Circle().width(7).height(7).fill(this.frame.palette.mark)
      Text(shortDate(this.report.highlights.streakEnd)).fontColor(this.frame.palette.ink).margin({ left: 8 })
    }.width('100%').padding({ left: 23, right: 23 }).foregroundColor(this.frame.palette.ink)
  }

  @Builder
  private seasonStory() {
    Column({ space: 10 }) {
      this.label(this.report.metrics.listenMs ? '四季 · 收听时长占比' : '四季 · 播放次数占比')
      Text(`${this.seasons[this.season].name}天 · ${this.seasons[this.season].listenMs ? annualDuration(this.seasons[this.season].listenMs) : totals(this.seasons[this.season])}`)
        .fontSize(27).fontWeight(FontWeight.Bolder).fontColor(this.frame.palette.ink).width('100%')
    }.width('100%').padding({ left: 23, right: 23 })
    this.scene(seasonArt(this.season), 1.65)
    Column({ space: 12 }) {
      Row({ space: 6 }) {
        ForEach(this.seasons, (item: AnnualSeason, i: number) => {
          Column({ space: 3 }) {
            Text(item.name).fontSize(14).fontColor(this.season === i ? this.frame.palette.paper : this.frame.palette.ink)
            Text(`${item.percent}%`).fontSize(17).fontWeight(FontWeight.Bold)
              .fontColor(this.season === i ? this.frame.palette.paper : this.frame.palette.ink).maxFontScale(1.32)
          }.id(`annual.season.${i}`).padding(8).layoutWeight(1).borderRadius(12)
            .backgroundColor(this.season === i ? this.frame.palette.ink : this.frame.palette.tint)
            .enabled(item.month > 0).opacity(item.month > 0 ? 1 : 0.55).onClick(() => this.select(i))
        }, (item: AnnualSeason): string => item.name)
      }.width('100%')
      Text(this.seasonLine(this.seasons[this.season])).fontSize(15).fontColor(this.frame.palette.soft).width('100%')
    }.width('100%').padding({ left: 20, right: 20 })
  }

  private seasonLine(item: AnnualSeason): string {
    const track = item.track;
    if (!track) {
      return `这个季节，${item.month} 月的播放次数最多。`;
    }
    return `${item.month} 月听得最久的歌，是${recordName(track)}。`;
  }

  @Builder
  private monthStory() {
    Column({ space: 14 }) {
      this.label('十二个月的声音')
      this.title(`${this.peakMonth} 月，听得最久`, 31)
      this.note('点亮一个月份，看看当时听过的歌。')
      Row({ space: 2 }) {
        ForEach(this.report.months, (row: AnnualMonth, i: number) => {
          Column({ space: 8 }) {
            Blank()
            Column().width('65%').borderRadius(8)
              .height(row.listenMs ? 12 + 117 * row.listenMs / this.longest : 4)
              .backgroundColor(i === this.month ? this.frame.palette.mark : (row.listenMs ? this.frame.palette.soft : this.frame.palette.tint))
              .scale({ y: 1 - Math.abs(this.frame.position) * (0.36 + i * 0.04), centerY: '100%' })
            Text(`${row.month}`).fontSize(12).fontWeight(FontWeight.Bold).maxFontScale(1.25)
              .fontColor(i === this.month ? this.frame.palette.mark : this.frame.palette.ink)
          }.id(`annual.month.${row.month}`).height(164).layoutWeight(1)
            .enabled(row.listenMs > 0).onClick(() => this.select(i))
        }, (row: AnnualMonth): string => `${row.month}`)
      }.width('100%')
      Divider().color('#679FA9')
      Text(`${this.month + 1} 月 · ${annualDuration(this.report.months[this.month].listenMs)}`)
        .fontSize(23).fontWeight(FontWeight.Bold).fontColor(this.frame.palette.ink).width('100%')
      if (this.report.months[this.month].track) {
        Text(`听得最久：${recordName(this.report.months[this.month].track!)}`)
          .fontSize(15).fontColor(this.frame.palette.soft).width('100%')
      }
    }.width('100%').padding({ left: 21, right: 21 })
    this.scene($rawfile('annual/summer.webp'), 2.55)
  }

  @Builder
  private peakStory() {
    this.scene($rawfile('annual/night.webp'), 1.45)
    Column({ space: 12 }) {
      this.label('听得最久的一天')
      this.title(shortDate(this.report.highlights.peakDay), 44)
      this.title(`那天，你听了${annualDuration(this.report.highlights.peakMs)}。`, 22)
      if (this.report.highlights.track) {
        this.note(`陪你最久的是${recordName(this.report.highlights.track)}。`)
      }
    }.width('100%').padding({ left: 23, right: 23 })
  }

  @Builder
  private recordStory() {
    Column({ space: 14 }) {
      this.label(this.report.metrics.playCount > 0 ? '年度单曲 · 播放次数第一' : '年度单曲 · 收听时长第一')
      Stack() {
        Stack() {
          Circle().width('100%').height('100%').fill('#121728')
          ForEach(GROOVES, (v: number) => {
            Circle().width(`${v}%`).aspectRatio(1).fill(Color.Transparent).stroke('#394156').strokeWidth(1)
          }, (v: number): string => `${v}`)
          Circle().width('45%').aspectRatio(1).fill(this.accent)
          Circle().width(12).height(12).fill(INK)
        }.width(178).height(178).translate({ x: 51 - 78 * Math.abs(this.frame.position), y: -12 * this.frame.position })
          .rotate({ angle: this.frame.position * 95 })
        Column() {
          this.sleeve(this.cover, $rawfile('annual/flight.webp'), 166)
        }.padding(7).backgroundColor(PAPER).rotate({ angle: -7 + this.frame.position * 12 })
          .translate({ x: -38, y: 22 * this.frame.position })
          .shadow({ radius: 15, color: '#55000000', offsetY: 8 })
      }.width('100%').height(228)
      this.title(this.report.topTracks[0].title || '未命名歌曲', 33)
      this.note(this.report.topTracks[0].artist || '未知歌手')
      this.title(totals(this.report.topTracks[0]), 22)
    }.padding({ left: 23, right: 23 }).width('100%')
  }

  @Builder
  private artistStory() {
    Column({ space: 11 }) {
      this.label('年度歌手')
      this.note('在可识别的歌手中，你听得最多的是')
      this.title(this.report.topArtists[0].name, 33)
      if (this.albums.length > 0) {
        this.scene($rawfile('annual/spring.webp'), 1.85)
      }
      Row({ space: 16 }) {
        if (!this.albums.length) {
          this.sleeve(this.cover, $rawfile('annual/spring.webp'), 90)
        }
        Column({ space: 6 }) {
          this.title(totals(this.report.topArtists[0]), 19)
          this.note(recordName(this.report.topArtists[0].track))
        }.layoutWeight(1)
      }.width('100%').margin({ top: 10, bottom: 12 })
      ForEach(this.report.topArtists, (item: AnnualArtist, i: number) => {
        Divider().color(this.frame.palette.tint)
        Row({ space: 12 }) {
          Text(`0${i + 1}`).fontSize(14).fontColor(this.frame.palette.mark)
          Text(item.name).fontSize(16).fontColor(this.frame.palette.ink).layoutWeight(1).wordBreak(WordBreak.BREAK_WORD)
          Text(item.listenMs ? annualDuration(item.listenMs) : `${item.playCount} 次`)
            .fontSize(13).fontColor(this.frame.palette.soft).constraintSize({ maxWidth: '44%' })
        }.width('100%')
      }, (item: AnnualArtist, i: number): string => `${i}`)
    }.padding({ left: 23, right: 23 }).width('100%')
  }

  @Builder
  private keywordStory() {
    Text(`${this.report.year}  /  你的听歌关键词`).fontSize(15).fontColor(this.frame.palette.mark).letterSpacing(3)
    Text(annualKeyword(this.report)).fontSize(64).maxFontScale(1.15).letterSpacing(5)
      .fontWeight(FontWeight.Bolder).fontColor(this.frame.palette.ink)
    this.scene($rawfile('annual/orbit.webp'), 1.52)
    Text(annualReason(this.report)).fontSize(17).fontColor(this.frame.palette.ink).textAlign(TextAlign.Center)
      .width('100%').padding({ left: 26, right: 26 })
  }

  @Builder
  private ticketStory() {
    Column({ space: 12 }) {
      this.label('年度听歌票根')
      this.title('这一年的歌单', 30)
      this.note(`${this.report.metrics.trackCount} 首歌 · ${this.report.metrics.activeDays} 个听歌日`)
      ForEach(this.report.topTracks, (row: AnnualTrack, i: number) => {
        Divider().color(this.frame.palette.tint)
        Row({ space: 12 }) {
          Text(`${i + 1}`.padStart(2, '0')).fontColor(this.frame.palette.mark).fontSize(17).fontWeight(FontWeight.Bold)
          this.sleeve(this.covers[i] ?? '', seasonArt(i % 4), 41)
          Column({ space: 3 }) {
            this.title(row.title || '未命名歌曲', 16)
            this.note(`${row.artist || '未知歌手'} · ${totals(row)}`)
          }.layoutWeight(1)
        }.width('100%').opacity(this.playableIds.includes(row.id) ? 1 : 0.68)
          .accessibilityDescription(this.playableIds.includes(row.id) ? '' : '暂不可重听')
      }, (row: AnnualTrack): string => row.id)
      this.note('灰色曲目暂不可重听。')
    }.padding({ left: 22, right: 22 }).width('100%')
  }

  build() {
    Scroll() {
      Column({ space: 18 }) {
        if (this.kind === 'cover') {
          this.coverStory()
        } else if (this.kind === 'total') {
          this.totalStory()
        } else if (this.kind === 'streak') {
          this.streakStory()
        } else if (this.kind === 'seasons') {
          this.seasonStory()
        } else if (this.kind === 'months') {
          this.monthStory()
        } else if (this.kind === 'peak') {
          this.peakStory()
        } else if (this.kind === 'track') {
          this.recordStory()
        } else if (this.kind === 'artist') {
          this.artistStory()
        } else if (this.kind === 'keyword') {
          this.keywordStory()
        } else if (this.kind === 'ticket') {
          this.ticketStory()
        }
      }.width('100%').padding({ top: 12, bottom: 12 })
        .scale({ x: pageScale(this.frame.position), y: pageScale(this.frame.position) })
        .opacity(pageOpacity(this.frame.position))
    }.width('100%').height('100%').backgroundColor(Color.Transparent)
    .nestedScroll({ scrollForward: NestedScrollMode.SELF_FIRST, scrollBackward: NestedScrollMode.SELF_FIRST })
    .edgeEffect(EdgeEffect.None).scrollBar(BarState.Auto)
  }
}
