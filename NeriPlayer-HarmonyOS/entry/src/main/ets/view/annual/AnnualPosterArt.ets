// SPDX-License-Identifier: GPL-3.0

import { LengthMetricsUnit } from '@kit.ArkUI';

export const PAPER = '#FBF4E3';
export const INK = '#172E50';
export const RED = '#C63D24';

interface Inks {
  sun: string;
  haze: string;
  ridge: string;
  sea: string;
}

function inks(season: string): Inks {
  switch (season) {
    case '春':
      return { sun: '#F46B55', haze: '#C3D7A2', ridge: '#68AB88', sea: '#23776D' };
    case '秋':
      return { sun: '#ED4F27', haze: '#F2BE72', ridge: '#78A28C', sea: '#25666A' };
    case '冬':
      return { sun: '#EC5F49', haze: '#BDDBE1', ridge: '#6FA5BA', sea: '#326385' };
    default:
      return { sun: '#F35230', haze: '#ABDBBE', ridge: '#42A897', sea: '#126F78' };
  }
}

// All plates, including SVG paths, use output pixels rather than device-dependent vp.
function plate(ctx: OffscreenCanvasRenderingContext2D, color: string, path: string): void {
  ctx.fillStyle = color;
  ctx.fill(new Path2D(path, LengthMetricsUnit.PX));
}

function star(ctx: OffscreenCanvasRenderingContext2D, x: number, y: number, r: number, color: string): void {
  ctx.save();
  ctx.translate(x, y);
  ctx.scale(r / 20, r / 20);
  plate(ctx, color, 'M0 -24 Q2 -3 18 0 Q2 3 0 24 Q-2 3 -18 0 Q-2 -3 0 -24Z');
  ctx.restore();
}

function sunset(ctx: OffscreenCanvasRenderingContext2D, palette: Inks): void {
  ctx.fillStyle = palette.sun;
  ctx.beginPath();
  ctx.arc(844, 259, 155, 0, Math.PI * 2);
  ctx.fill();
  // A single screened pass, increasing the dot size towards the horizon.
  ctx.save();
  ctx.clip();
  ctx.beginPath();
  for (let row = 0; row < 18; row++) {
    const size = 1 + row * 0.28;
    for (let x = 688 + (row % 2) * 5; x < 1000; x += 10) {
      ctx.rect(x, 207 + row * 10, size, size);
    }
  }
  ctx.fillStyle = PAPER;
  ctx.globalAlpha = 0.55;
  ctx.fill();
  ctx.restore();
  plate(ctx, PAPER, 'M666 234 Q712 223 732 229 Q749 205 771 231 L838 235Z M890 190 L967 181 L1035 190Z');
  plate(ctx, INK, 'M563 270 Q585 268 599 280 Q609 263 635 260 Q612 269 600 292 Q584 276 563 270Z ' +
    'M630 231 Q644 229 654 237 Q666 222 681 225 Q663 231 655 246 Q643 236 630 231Z ' +
    'M691 278 Q705 278 713 286 Q721 275 735 275 Q719 282 713 294 Q705 283 691 278Z');
  star(ctx, 1025, 155, 17, RED);
  star(ctx, 450, 282, 12, palette.sea);
}

function headlands(ctx: OffscreenCanvasRenderingContext2D, palette: Inks): void {
  plate(ctx, palette.haze, 'M0 336 Q80 300 188 328 C294 359 324 276 403 298 ' +
    'C486 318 505 361 589 345 Q636 333 677 351 Q765 389 820 354 L1080 305 V427 H0Z');
  plate(ctx, palette.ridge, 'M0 289 C137 276 153 368 273 346 C358 329 372 382 520 391 ' +
    'Q598 396 628 416 H0Z M536 416 C702 370 754 385 827 328 C886 280 908 327 959 279 ' +
    'Q1013 225 1080 228 V416Z');
  plate(ctx, palette.sea, 'M0 314 C127 317 143 393 245 370 Q317 356 403 417 H0Z ' +
    'M753 408 Q832 399 882 363 C967 302 977 358 1080 263 V428 H753Z');
  plate(ctx, INK, 'M0 345 C88 331 135 408 217 395 Q263 386 335 423 L0 445Z ' +
    'M917 408 Q954 404 981 380 Q1005 357 1029 360 L1080 333 V430Z');
}

function sail(ctx: OffscreenCanvasRenderingContext2D): void {
  plate(ctx, INK, 'M521 304 H525 V451 H521Z M456 445 L615 439 L589 460 H479Z');
  plate(ctx, PAPER, 'M529 310 Q587 365 599 427 L529 435Z M515 339 L515 436 L462 436Z');
  plate(ctx, RED, 'M526 302 L481 311 L526 319Z M515 349 L515 431 L471 431Z');
  plate(ctx, '#FFA43A', 'M536 333 Q558 354 570 377 L536 379Z');
  plate(ctx, PAPER, 'M360 458 Q456 450 546 459 L692 453 Q624 464 507 465Z M434 472 L582 472 L505 478Z');
}

function currents(ctx: OffscreenCanvasRenderingContext2D, palette: Inks): void {
  // The same contour moves from a crest of water to the grooves of a record.
  plate(ctx, INK, 'M0 397 C179 385 266 539 548 490 C790 448 859 518 1080 401 V590 H0Z');
  for (let i = 0; i < 7; i++) {
    const d = 13 * i;
    ctx.beginPath();
    ctx.moveTo(0, 408 + d);
    ctx.bezierCurveTo(171, 389 + d, 271, 552 + d, 550, 502 + d);
    ctx.bezierCurveTo(788, 460 + d, 875, 527 + d, 1080, 414 + d);
    ctx.strokeStyle = i === 2 ? '#FFA43A' : (i % 2 === 0 ? PAPER : palette.ridge);
    ctx.lineWidth = i === 2 ? 7 : 3;
    ctx.stroke();
  }
  plate(ctx, PAPER, 'M0 498 C256 400 432 613 694 546 C873 501 929 517 1080 478 V592 H0Z');
  plate(ctx, palette.ridge, 'M0 510 Q117 453 306 515 Q123 471 0 527Z M718 549 Q910 529 1080 490 V500Z');
  star(ctx, 199, 458, 16, PAPER);
  star(ctx, 935, 455, 21, PAPER);
}

export function drawVoyage(ctx: OffscreenCanvasRenderingContext2D, season: string): void {
  const palette = inks(season);
  sunset(ctx, palette);
  headlands(ctx, palette);
  ctx.fillStyle = palette.sea;
  ctx.fillRect(0, 410, 1080, 110);
  plate(ctx, PAPER, 'M295 418 L521 412 L667 418Z M666 425 L905 416 L1024 425Z M205 434 H423 L327 439Z');
  plate(ctx, '#FFB04B', 'M736 412 H929 L799 420Z M750 432 H896 L812 439Z M766 448 H880 L828 456Z');
  sail(ctx);
  currents(ctx, palette);
}

// Short lists leave room for the return trip. Keep the lighthouse proportions independent of the gap.
export function drawHarbour(ctx: OffscreenCanvasRenderingContext2D, season: string, gap: number): void {
  if (gap < 180) {
    return;
  }
  const palette = inks(season);
  const scale = Math.min(1.4, gap / 410);
  ctx.save();
  ctx.translate(0, 1820);
  ctx.scale(1, scale);
  plate(ctx, palette.haze, 'M0 -219 C266 -176 212 -83 523 -108 Q682 -120 841 -43 L1080 0 H0Z');
  plate(ctx, palette.ridge, 'M0 -126 C325 -36 480 -159 760 -79 L1080 0 H0Z');
  plate(ctx, palette.sea, 'M0 -109 C345 -11 595 -39 787 -83 L1080 -82 V0 H0Z');
  ctx.restore();
  ctx.save();
  ctx.translate(830, 1820 - 146 * scale);
  ctx.scale(scale, scale);
  plate(ctx, '#F9C777', 'M-17 -129 L-306 -76 L-17 -151Z');
  plate(ctx, INK, 'M-25 -153 L0 -177 L25 -153Z M-19 -151 H19 V-128 H26 V-120 H-26 V-128 H-19Z');
  plate(ctx, PAPER, 'M-13 -149 H13 V-128 H-13Z');
  plate(ctx, RED, 'M-17 -120 H17 L34 18 H-34Z');
  plate(ctx, PAPER, 'M-20 -94 H20 L24 -63 H-24Z M-28 -35 H28 L32 -4 H-32Z');
  star(ctx, -94, -184, 15, RED);
  star(ctx, 114, -109, 10, INK);
  ctx.restore();
  ctx.save();
  ctx.translate(0, 1820);
  ctx.scale(1, scale);
  plate(ctx, INK, 'M0 -23 C285 -92 430 38 670 -96 Q787 -163 850 -149 Q973 -152 1080 -225 V0 H0Z');
  plate(ctx, PAPER, 'M0 -67 Q190 -28 338 -53 Q212 -17 0 -60Z M370 -52 L607 -73 L518 -58Z');
  ctx.restore();
}
