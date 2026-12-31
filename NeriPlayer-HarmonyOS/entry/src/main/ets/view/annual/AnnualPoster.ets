// SPDX-License-Identifier: GPL-3.0

import { common } from '@kit.AbilityKit';
import { LengthMetricsUnit } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { image } from '@kit.ImageKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { Logger } from '../../app/Logger';
import { AnnualArtist, annualDuration, AnnualReport, AnnualTrack } from '../../data/annual/AnnualReport';
import { annualKeyword, annualSeasons, AnnualSeason } from './AnnualInsights';
import { drawHarbour, drawVoyage, INK, PAPER, RED } from './AnnualPosterArt';

const WIDTH = 1080;
const HEIGHT = 1920;
const MUTED = '#4A606A';

// Measure using the same font that will be painted. Never split a surrogate pair.
function line(ctx: OffscreenCanvasRenderingContext2D, value: string, x: number, y: number, width: number,
  size: number, color: string, bold: boolean = false): void {
  ctx.font = `${bold ? 'bold' : 'normal'} ${size}px sans-serif`;
  ctx.fillStyle = color;
  let text = value.replace(/[\r\n\t]/g, ' ');
  if (ctx.measureText(text).width > width) {
    let low = 0;
    let high = text.length;
    while (low + 1 < high) {
      const mid = Math.floor((low + high) / 2);
      if (ctx.measureText(text.slice(0, mid) + '…').width <= width) {
        low = mid;
      } else {
        high = mid;
      }
    }
    text = text.slice(0, low).replace(/[\uD800-\uDBFF]$/, '') + '…';
  }
  ctx.fillText(text, x, y);
}

function seasonOf(report: AnnualReport): string {
  const seasons = annualSeasons(report);
  const byTime = seasons.some((item: AnnualSeason): boolean => item.listenMs > 0);
  let peak = 0;
  let name = '';
  for (const item of seasons) {
    const value = byTime ? item.listenMs : item.playCount;
    if (value > peak) {
      peak = value;
      name = item.name;
    }
  }
  return name;
}

function masthead(ctx: OffscreenCanvasRenderingContext2D, report: AnnualReport): void {
  ctx.fillStyle = RED;
  const bars = [14, 28, 45, 22, 36, 18];
  for (let i = 0; i < bars.length; i++) {
    ctx.fillRect(70 + 10 * i, 59 - bars[i] / 2, 6, bars[i]);
  }
  line(ctx, 'NeriPlayer', 143, 71, 205, 36, INK, true);
  line(ctx, `${report.year}   /   年度听歌报告`, 367, 70, 370, 29, INK, true);
  line(ctx, 'SOUND VOYAGE', 786, 70, 230, 27, RED, true);
  line(ctx, '这一年，听见你', 64, 188, 620, 86, INK, true);
  line(ctx, '声音旅行', 70, 252, 210, 46, RED, true);
  if (report.metrics.activeDays > 0) {
    ctx.fillStyle = RED;
    ctx.fillRect(278, 235, 47, 4);
    line(ctx, `年度关键词 · ${annualKeyword(report)}`, 349, 248, 257, 31, INK, true);
  }
}

function metric(ctx: OffscreenCanvasRenderingContext2D, x: number, width: number, label: string,
  value: string, color: string): void {
  line(ctx, label, x, 629, width, 30, MUTED);
  ctx.fillStyle = color;
  ctx.font = 'bold 80px sans-serif';
  ctx.fillText(value, x - 3, 719, width);
}

function metrics(ctx: OffscreenCanvasRenderingContext2D, report: AnnualReport): void {
  const totals = report.metrics;
  if (totals.listenMs > 0) {
    const minutes = Math.floor(totals.listenMs / 60000);
    metric(ctx, 70, 365, '收听时长  /  分钟', minutes ? `${minutes}` : '< 1', RED);
  } else {
    metric(ctx, 70, 365, '播放次数  /  次', `${totals.playCount}`, RED);
  }
  metric(ctx, 485, 260, '听过歌曲  /  首', `${totals.trackCount}`, INK);
  metric(ctx, 797, 218, '活跃日  /  天', `${totals.activeDays}`, INK);
}

function right(ctx: OffscreenCanvasRenderingContext2D, text: string, y: number, width: number,
  size: number, color: string): void {
  ctx.textAlign = 'right';
  ctx.fillStyle = color;
  ctx.font = `normal ${size}px sans-serif`;
  ctx.fillText(text, 1010, y, width);
  ctx.textAlign = 'left';
}

function heading(ctx: OffscreenCanvasRenderingContext2D, y: number, title: string, order: string): void {
  ctx.fillStyle = INK;
  ctx.beginPath();
  ctx.arc(94, y - 16, 24, 0, Math.PI * 2);
  ctx.fill();
  ctx.fillStyle = RED;
  ctx.beginPath();
  ctx.arc(94, y - 16, 12, 0, Math.PI * 2);
  ctx.fill();
  ctx.fillStyle = PAPER;
  ctx.beginPath();
  ctx.arc(94, y - 16, 4, 0, Math.PI * 2);
  ctx.fill();
  line(ctx, title, 146, y, 570, 43, INK, true);
  right(ctx, order, y - 2, 275, 29, MUTED);
  ctx.fillStyle = INK;
  ctx.fillRect(70, y + 21, 940, 3);
}

function rank(ctx: OffscreenCanvasRenderingContext2D, i: number, y: number): void {
  line(ctx, `${i + 1}`.padStart(2, '0'), 72, y, 65, 31, i < 3 ? RED : MUTED, true);
}

function songs(ctx: OffscreenCanvasRenderingContext2D, tracks: AnnualTrack[], step: number): void {
  const byCount = tracks.some((track: AnnualTrack): boolean => track.playCount > 0);
  heading(ctx, 819, '歌曲榜   /   TRACKS', tracks.length ? (byCount ? '播放次数优先' : '收听时长优先') : '');
  if (!tracks.length) {
    line(ctx, '暂无歌曲记录', 148, 905, 600, 34, MUTED);
  }
  const labels = tracks.map((track: AnnualTrack): string =>
    track.playCount > 0 ? `${track.playCount} 次` : annualDuration(track.listenMs));
  // Reserve one aligned value column, including time-only rows in a mixed ranking.
  ctx.font = 'normal 29px sans-serif';
  let width = 122;
  for (const value of labels) {
    width = Math.min(262, Math.max(width, Math.ceil(ctx.measureText(value).width) + 4));
  }
  for (let i = 0; i < tracks.length; i++) {
    const track = tracks[i];
    const y = 905 + i * step;
    rank(ctx, i, y);
    line(ctx, track.title || '未命名歌曲', 148, y, 446, 36, INK, i === 0);
    line(ctx, track.artist || '未知歌手', 616, y, 374 - width, 30, MUTED);
    right(ctx, labels[i], y, width, 29, INK);
  }
}

function artists(ctx: OffscreenCanvasRenderingContext2D, rows: AnnualArtist[], top: number, step: number): void {
  const byTime = rows.some((row: AnnualArtist): boolean => row.listenMs > 0);
  heading(ctx, top, '歌手榜   /   ARTISTS', rows.length ? (byTime ? '收听时长优先' : '播放次数优先') : '');
  if (!rows.length) {
    line(ctx, '记录中没有歌手信息', 148, top + 77, 800, 34, MUTED);
  }
  for (let i = 0; i < rows.length; i++) {
    const artist = rows[i];
    const y = top + 77 + i * step;
    rank(ctx, i, y);
    line(ctx, artist.name || '未知歌手', 148, y, 520, 35, INK, i === 0);
    right(ctx, artist.listenMs > 0 ? annualDuration(artist.listenMs) : `${artist.playCount} 次`, y, 325, 30, INK);
  }
}

function drawPoster(ctx: OffscreenCanvasRenderingContext2D, report: AnnualReport): void {
  ctx.fillStyle = PAPER;
  ctx.fillRect(0, 0, WIDTH, HEIGHT);
  const season = seasonOf(report);
  drawVoyage(ctx, season);
  masthead(ctx, report);
  metrics(ctx, report);

  const tracks = report.topTracks.slice(0, 10);
  const singers = report.topArtists.slice(0, 5);
  const trackSteps = Math.max(0, tracks.length - 1);
  const artistSteps = Math.max(0, singers.length - 1);
  // Keep the first title anchored. Expand sparse lists without inventing missing ranks.
  const steps = Math.max(1, trackSteps + artistSteps);
  const step = steps <= 7 ? Math.min(85, Math.floor(555 / steps)) : Math.floor(715 / steps);
  const artistTop = 905 + trackSteps * step + 96;
  songs(ctx, tracks, step);
  artists(ctx, singers, artistTop, step);
  drawHarbour(ctx, season, 1820 - (artistTop + 77 + artistSteps * step));

  const range = report.coverage;
  ctx.fillStyle = INK;
  ctx.fillRect(70, 1820, 940, 3);
  if (range.firstDay && range.lastDay) {
    line(ctx, `${range.firstDay}  —  ${range.lastDay}`, 70, 1880, 507, 30, INK, true);
  }
  right(ctx, `基于现存记录${range.partial ? ' · 部分记录' : ''}`, 1880, 415, 29, MUTED);
}

/** Device tests can decode this PNG directly; requires an ArkUI context, not a mounted Canvas or a cover. */
export async function renderAnnualPoster(report: AnnualReport): Promise<ArrayBuffer> {
  const ctx = new OffscreenCanvasRenderingContext2D(WIDTH, HEIGHT, new RenderingContextSettings(true),
    LengthMetricsUnit.PX);
  drawPoster(ctx, report);
  const pixels = ctx.getPixelMap(0, 0, WIDTH, HEIGHT);
  try {
    const packer = image.createImagePacker();
    try {
      return await packer.packToData(pixels, { format: 'image/png', quality: 100 });
    } finally {
      await packer.release();
    }
  } finally {
    await pixels.release();
  }
}

async function verifyPoster(png: ArrayBuffer): Promise<void> {
  const source = image.createImageSource(png);
  try {
    const info = await source.getImageInfo();
    if (info.size.width !== WIDTH || info.size.height !== HEIGHT || info.mimeType !== 'image/png') {
      throw new Error('Invalid annual poster format');
    }
  } finally {
    await source.release();
  }
}

@Component
export struct AnnualPoster {
  @Prop @Watch('prepare') report: AnnualReport = new AnnualReport();
  @State private message: string = '';
  @State private ready: boolean = false;
  private prepared: Promise<ArrayBuffer | null> | null = null;
  private revision: number = 0;
  private saving: boolean = false;
  private saved: boolean = false;

  aboutToAppear(): void {
    this.prepare();
  }

  aboutToDisappear(): void {
    this.revision++;
    this.prepared = null;
  }

  private prepare(): void {
    const revision = ++this.revision;
    this.saved = false;
    this.saving = false;
    this.message = '';
    this.ready = false;
    this.prepared = this.render(revision);
  }

  private async render(revision: number): Promise<ArrayBuffer | null> {
    try {
      const png = await renderAnnualPoster(this.report);
      await verifyPoster(png);
      if (revision === this.revision) {
        this.ready = true;
      }
      return png;
    } catch (error) {
      Logger.warn(`annual poster render failed: ${(error as BusinessError).code}`);
      if (revision === this.revision) {
        this.prepared = null;
        this.message = '海报生成失败';
      }
      return null;
    }
  }

  private async save(result: SaveButtonOnClickResult): Promise<void> {
    if (this.saving || this.saved) {
      return;
    }
    if (result !== SaveButtonOnClickResult.SUCCESS) {
      this.message = '未授权，点保存重试';
      return;
    }
    const revision = this.revision;
    const pending: Promise<ArrayBuffer | null> = this.prepared ?? this.render(revision);
    this.saving = true;
    this.message = '正在保存…';
    try {
      const png = await pending;
      if (!png || revision !== this.revision) {
        return;
      }
      const context = AppStorage.get<common.UIAbilityContext>('abilityContext');
      if (!context) {
        this.message = '页面未就绪，请重试';
        return;
      }
      const helper = photoAccessHelper.getPhotoAccessHelper(context);
      try {
        const request = photoAccessHelper.MediaAssetChangeRequest.createAssetRequest(
          context, photoAccessHelper.PhotoType.IMAGE, 'png');
        request.addResource(photoAccessHelper.ResourceType.IMAGE_RESOURCE, png);
        await helper.applyChanges(request);
        if (revision !== this.revision) {
          return;
        }
        // SaveButton grants a write, not permission to reopen the gallery asset.
        this.saved = true;
        const verified = request.getAsset().uri.length > 0;
        if (revision === this.revision) {
          this.message = verified ? '已保存到图库' : '已写入，请在图库核对';
        }
      } finally {
        await helper.release().catch((error: BusinessError) => {
          Logger.warn(`annual poster helper release failed: ${error.code}`);
        });
      }
    } catch (error) {
      if (revision === this.revision) {
        Logger.warn(`annual poster ${this.saved ? 'readback' : 'save'} failed: ${(error as BusinessError).code}`);
        this.message = this.saved ? '已写入，请在图库核对' : '保存失败，点保存重试';
      }
    } finally {
      if (revision === this.revision) {
        this.saving = false;
      }
    }
  }

  build() {
    Column({ space: 4 }) {
      if (this.ready) {
        SaveButton({ icon: SaveIconStyle.FULL_FILLED, text: SaveDescription.SAVE_IMAGE, buttonType: ButtonType.Capsule })
          .id('annual.save')
          .userCancelEvent(true)
          .onClick((_event: ClickEvent, result: SaveButtonOnClickResult) => {
            this.save(result);
          })
      } else if (this.message) {
        Button('重新生成').onClick(() => this.prepare())
      } else {
        Text('正在生成海报…').fontColor(INK)
      }
      if (this.message) {
        Text(this.message)
          .fontColor(INK)
          .fontSize(12)
          .textAlign(TextAlign.Center)
      }
    }
  }
}
