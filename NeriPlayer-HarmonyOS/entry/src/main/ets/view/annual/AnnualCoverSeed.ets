// SPDX-License-Identifier: GPL-3.0

import { util } from '@kit.ArkTS';
import { fileIo as fs } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { CoverArtColorCache } from '../theme/CoverArtColorCache';
import { Palette } from '../theme/Palette';

const MAX_BYTES = 8 * 1024 * 1024;
const MAX_PIXELS = 16 * 1024 * 1024;
const SAMPLE = 96;

async function sample(source: image.ImageSource): Promise<string | null> {
  try {
    const size = (await source.getImageInfo()).size;
    if (size.width <= 0 || size.height <= 0 || size.width * size.height > MAX_PIXELS) {
      return null;
    }
    const scale = Math.min(1, SAMPLE / Math.max(size.width, size.height));
    const pixels = await source.createPixelMap({
      desiredSize: {
        width: Math.max(1, Math.round(size.width * scale)),
        height: Math.max(1, Math.round(size.height * scale))
      },
      desiredPixelFormat: image.PixelMapFormat.RGBA_8888
    });
    try {
      const info = await pixels.getImageInfo();
      const width = info.size.width;
      const height = info.size.height;
      if (info.pixelFormat !== image.PixelMapFormat.RGBA_8888 || width < 1 || height < 1 ||
        width > SAMPLE || height > SAMPLE) {
        return null;
      }
      // readPixelsToBuffer returns packed pixels without row alignment padding.
      const buffer = new ArrayBuffer(width * height * 4);
      await pixels.readPixelsToBuffer(buffer);
      return Palette.extractSeedHex(new Uint8Array(buffer), width, height);
    } finally {
      await pixels.release();
    }
  } finally {
    await source.release();
  }
}

/** Read the recorded artwork only; never publish a player theme or log private cover data. */
export async function annualCoverSeed(url: string): Promise<string | null> {
  try {
    if (url.length <= 8192 && /^https?:\/\//i.test(url)) {
      // A failed CDN request must not permanently pin this artwork to the fallback theme.
      // The report's own single-flight cache limits this to one extra attempt per URL.
      const hit = await CoverArtColorCache.getOrLoad(url);
      return hit ?? await CoverArtColorCache.getOrLoad(url, true);
    }
    if (url.length <= 8192 && url.startsWith('file://')) {
      const file = await fs.open(url, fs.OpenMode.READ_ONLY);
      try {
        const stat = await fs.stat(file.fd);
        if (!stat.isFile() || stat.size <= 0 || stat.size > MAX_BYTES) {
          return null;
        }
        return await sample(image.createImageSource(file.fd));
      } finally {
        await fs.close(file);
      }
    }
    const header = /^data:image\/(jpeg|png);base64,/i.exec(url);
    if (header === null || url.length - header[0].length > 4 * Math.ceil(MAX_BYTES / 3)) {
      return null;
    }
    const bytes = await new util.Base64Helper().decode(url.slice(header[0].length));
    if (bytes.byteLength === 0 || bytes.byteLength > MAX_BYTES) {
      return null;
    }
    return await sample(image.createImageSource(bytes.buffer));
  } catch {
    return null;
  }
}
