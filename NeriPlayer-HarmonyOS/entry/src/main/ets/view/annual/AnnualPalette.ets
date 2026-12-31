// SPDX-License-Identifier: GPL-3.0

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

export function seasonArt(i: number): Resource {
  switch (i) {
    case 0: return $rawfile('annual/spring.webp');
    case 1: return $rawfile('annual/summer.webp');
    case 2: return $rawfile('annual/autumn.webp');
    default: return $rawfile('annual/winter.webp');
  }
}
