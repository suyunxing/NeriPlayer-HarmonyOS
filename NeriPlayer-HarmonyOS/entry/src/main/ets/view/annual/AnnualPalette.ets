// SPDX-License-Identifier: GPL-3.0

import { ColorScience } from '../theme/ColorScience';

// Shared by the destination chrome and the page being revealed by the Swiper.
export class AnnualPalette {
  paper: string;
  ink: string;
  soft: string;
  mark: string;
  tint: string;

  constructor(paper: string, ink: string, soft: string, mark: string, tint: string) {
    this.paper = paper;
    this.ink = ink;
    this.soft = soft;
    this.mark = mark;
    this.tint = tint;
  }
}

const coast = new AnnualPalette('#FFF3D9', '#142A45', '#515964', '#B73B21', '#EFDEBD');
const mint = new AnnualPalette('#DBF2DF', '#113C3A', '#3F6457', '#076354', '#C1E2CD');
const sunset = new AnnualPalette('#FFE2C9', '#482039', '#77504D', '#AF301B', '#F6C8AA');
const sea = new AnnualPalette('#D5F0F4', '#123552', '#365C70', '#005F84', '#B2DEE6');
const snow = new AnnualPalette('#EAE6FE', '#25254B', '#58567B', '#554296', '#D3CDEF');
const night = new AnnualPalette('#191C3A', '#FFF3DB', '#CDC8E1', '#FFAF90', '#323255');
const vinyl = new AnnualPalette('#912F35', '#FFF3D9', '#FFE1CC', '#FFD180', '#792530');
const stage = new AnnualPalette('#133D40', '#F8F1DB', '#C0DBD0', '#F6C779', '#245456');
const seasons: AnnualPalette[] = [mint, sea, sunset, snow];

export function paletteFor(kind: string, season: number): AnnualPalette {
  switch (kind) {
    case 'total': return mint;
    case 'streak': return sunset;
    case 'seasons': return seasons[season] ?? coast;
    case 'months': return sea;
    case 'peak':
    case 'keyword': return night;
    case 'track': return vinyl;
    case 'artist': return stage;
    default: return coast;
  }
}

function mix(a: string, b: string, t: number): string {
  const x = parseInt(a.slice(1), 16);
  const y = parseInt(b.slice(1), 16);
  return ColorScience.rgbToHex((x >> 16) * (1 - t) + (y >> 16) * t,
    ((x >> 8) & 255) * (1 - t) + ((y >> 8) & 255) * t, (x & 255) * (1 - t) + (y & 255) * t);
}

/** Derive once per cover. Bounded L* keeps even the secondary ink legible on both surfaces. */
export function coverPalette(kind: string, season: number, seed: string | null): AnnualPalette {
  const base = paletteFor(kind, season);
  if (!seed || !/^#[0-9a-fA-F]{6}$/.test(seed)) {
    return base;
  }
  const dark = ColorScience.relativeLuminance(base.paper) < CROSSOVER;
  const cover = ColorScience.hexToLch(seed)!;
  // Blend before taking the hue: a nearly neutral cover borrows the chapter's temperature.
  const wash = ColorScience.hexToLch(mix(base.paper, seed, 0.35))!;
  const accent = ColorScience.hexToLch(mix(base.mark, seed, 0.58))!;
  const lightness = (dark ? 18 : 88) + cover.l * 0.06;
  const chroma = Math.min(36, 9 + wash.c * 0.8);
  return new AnnualPalette(
    ColorScience.lchToHexInGamut(lightness, chroma, wash.h),
    ColorScience.lchToHexInGamut(dark ? 96 : 15, 13, wash.h),
    ColorScience.lchToHexInGamut(dark ? 81 : 32, 10, wash.h),
    ColorScience.lchToHexInGamut(dark ? 83 : 31, 56, accent.h),
    ColorScience.lchToHexInGamut(lightness + (dark ? 7 : -7), chroma + 5, wash.h)
  );
}

// Black and white both exceed 4.5:1 at this relative luminance. Only the text polarity
// must switch here; interpolating through mid-grey would briefly erase the labels.
const CROSSOVER = 0.179;

function readable(color: string, surface: number, dark: boolean): string {
  const ink = ColorScience.relativeLuminance(color) + 0.05;
  const ratio = dark ? ink / (surface + 0.05) : (surface + 0.05) / ink;
  return ratio >= 4.5 ? color : dark ? '#FFFFFF' : '#000000';
}

export function transitionPalette(a: AnnualPalette, b: AnnualPalette, progress: number): AnnualPalette {
  if (a === b || !(progress > 0)) {
    return a;
  }
  if (progress >= 1) {
    return b;
  }
  const paper = mix(a.paper, b.paper, progress);
  const level = ColorScience.relativeLuminance(paper);
  const dark = level < CROSSOVER;
  let tint = mix(a.tint, b.tint, progress);
  let ink: string;
  let soft: string;
  let mark: string;
  const start = ColorScience.relativeLuminance(a.paper);
  const end = ColorScience.relativeLuminance(b.paper);
  if ((start < CROSSOVER) !== (end < CROSSOVER)) {
    const fromStart = dark === (start < CROSSOVER);
    const side = fromStart ? a : b;
    const edge = dark ? '#FFFFFF' : '#000000';
    const weight = Math.min(1, Math.abs((level - CROSSOVER) / ((fromStart ? start : end) - CROSSOVER)));
    tint = mix(paper, tint, weight);
    ink = mix(edge, side.ink, weight);
    soft = mix(edge, side.soft, weight);
    mark = mix(edge, side.mark, weight);
  } else {
    ink = mix(a.ink, b.ink, progress);
    soft = mix(a.soft, b.soft, progress);
    mark = mix(a.mark, b.mark, progress);
  }
  const button = ColorScience.relativeLuminance(tint);
  if ((button < CROSSOVER) !== dark) {
    tint = paper;
  }
  const worst = tint === paper ? level : dark ? Math.max(level, button) : Math.min(level, button);
  return new AnnualPalette(paper, readable(ink, worst, dark), readable(soft, worst, dark),
    readable(mark, worst, dark), tint);
}

export function seasonArt(i: number): Resource {
  switch (i) {
    case 0: return $rawfile('annual/spring.webp');
    case 1: return $rawfile('annual/summer.webp');
    case 2: return $rawfile('annual/autumn.webp');
    default: return $rawfile('annual/winter.webp');
  }
}
