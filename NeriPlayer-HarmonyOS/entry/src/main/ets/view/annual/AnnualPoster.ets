// SPDX-License-Identifier: GPL-3.0

import { common } from '@kit.AbilityKit';
import { LengthMetricsUnit } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { image } from '@kit.ImageKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { Logger } from '../../app/Logger';
import { AnnualArtist, annualDuration, AnnualReport, AnnualTrack } from '../../data/annual/AnnualReport';
import { annualAccent } from './AnnualStory';

const WIDTH = 1080;
const HEIGHT = 1920;
const PAPER = '#F7F4EF';
const MUTED = '#BCC1D6';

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

function drawPoster(ctx: OffscreenCanvasRenderingContext2D, report: AnnualReport): void {
  const accent = annualAccent(report.year, null);
  const gradient = ctx.createLinearGradient(0, 0, WIDTH, HEIGHT);
  gradient.addColorStop(0, '#343150');
  gradient.addColorStop(0.46, '#171B2C');
  gradient.addColorStop(1, '#10121F');
  ctx.fillStyle = gradient;
  ctx.fillRect(0, 0, WIDTH, HEIGHT);
  for (let i = 0; i < 25; i++) {
    ctx.beginPath();
    ctx.arc(875, 144, 51 + i * 10, 0, Math.PI * 2);
    ctx.strokeStyle = i % 6 === 0 ? accent : '#575775';
    ctx.lineWidth = i % 6 === 0 ? 3 : 1;
    ctx.stroke();
  }
  ctx.fillStyle = accent;
  ctx.beginPath();
  ctx.arc(875, 144, 39, 0, Math.PI * 2);
  ctx.fill();
  line(ctx, 'NeriPlayer   /   年度听歌票根', 72, 98, 500, 34, accent, true);
  line(ctx, `${report.year}`, 66, 275, 520, 166, PAPER, true);
  line(ctx, '这一年，听见你', 72, 376, 610, 72, PAPER, true);
  const range = report.coverage;
  const dates = range.firstDay && range.lastDay ? `${range.firstDay} — ${range.lastDay}   /   ` : '';
  line(ctx, `${dates}基于现存记录${range.partial ? ' · 部分记录' : ''}`, 74, 457, 930, 32, MUTED);

  const m = report.metrics;
  let max = 1;
  let months = 0;
  for (const month of report.months) {
    const value = m.listenMs > 0 ? month.listenMs : month.playCount;
    max = Math.max(max, value);
    if (value > 0) {
      months++;
    }
  }
  if (months >= 2) {
    for (const month of report.months) {
      const level = (m.listenMs > 0 ? month.listenMs : month.playCount) / max;
      for (let i = -2; i <= 2; i++) {
        const height = 4 + 104 * level * (1 - Math.abs(i) * 0.28);
        ctx.fillStyle = level > 0 ? accent : '#555872';
        ctx.fillRect(104 + 78 * (month.month - 1) + 14 * i, 550 - height / 2, 8, height);
      }
    }
  } else {
    line(ctx, `听过 ${m.trackCount} 首歌`, 72, 576, 930, 48, PAPER, true);
  }
  line(ctx, m.listenMs > 0 ? annualDuration(m.listenMs) : `播放 ${m.playCount} 次`, 72, 683, 610, 50, accent, true);
  line(ctx, `活跃 ${m.activeDays} 天`, 713, 683, 300, 46, PAPER, true);
  ctx.fillStyle = '#525369';
  for (let x = 0; x < WIDTH; x += 28) {
    ctx.fillRect(x, 746, 15, 2);
  }
  line(ctx, '01   /   歌曲榜', 72, 832, 655, 44, accent, true);
  const byCount = report.topTracks.some((track: AnnualTrack): boolean => track.playCount > 0);
  line(ctx, byCount ? '播放次数优先' : '收听时长优先', 794, 829, 230, 32, MUTED);
  for (let i = 0; i < Math.min(10, report.topTracks.length); i++) {
    const track = report.topTracks[i];
    const y = 905 + i * 55;
    line(ctx, `${i + 1}`.padStart(2, '0'), 72, y, 65, 31, accent);
    line(ctx, track.title || '未命名歌曲', 148, y, byCount ? 430 : 330, 36, PAPER, i === 0);
    line(ctx, track.artist || '未知歌手', byCount ? 600 : 500, y, byCount ? 215 : 165, 30, MUTED);
    line(ctx, byCount ? `${track.playCount} 次` : annualDuration(track.listenMs), byCount ? 835 : 685, y,
      byCount ? 180 : 330, 30, PAPER);
  }
  line(ctx, '02   /   歌手榜', 72, 1502, 655, 44, accent, true);
  if (report.topArtists.length > 0) {
    const byTime = report.topArtists.some((row: AnnualArtist): boolean => row.listenMs > 0);
    line(ctx, byTime ? '收听时长优先' : '播放次数优先', 794, 1499, 230, 32, MUTED);
  } else {
    line(ctx, '记录中没有歌手信息', 72, 1570, 915, 34, MUTED);
  }
  for (let i = 0; i < Math.min(5, report.topArtists.length); i++) {
    const artist = report.topArtists[i];
    const y = 1566 + 49 * i;
    line(ctx, `${i + 1}`.padStart(2, '0'), 72, y, 65, 31, accent);
    line(ctx, artist.name || '未知歌手', 148, y, 490, 35, PAPER, i === 0);
    line(ctx, artist.listenMs > 0 ? annualDuration(artist.listenMs) : `${artist.playCount} 次`, 666, y, 350, 30, MUTED);
  }
  line(ctx, `NERIPLAYER    /    ${report.year}    •    ${m.trackCount} 首歌`, 72, 1860, 936, 32, accent, true);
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
        Text('正在生成海报…').fontColor(PAPER)
      }
      if (this.message) {
        Text(this.message)
          .fontColor(PAPER)
          .fontSize(12)
          .textAlign(TextAlign.Center)
      }
    }
  }
}
