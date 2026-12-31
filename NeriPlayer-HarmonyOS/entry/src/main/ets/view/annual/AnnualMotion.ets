// SPDX-License-Identifier: GPL-3.0

// Each visible Swiper item reports once per frame. Subtracting its signed position
// converts both callbacks into the same absolute cursor, including reverse drags.
export function annualCursor(index: number, position: number, count: number, current: number): number {
  if (!Number.isInteger(index) || index < 0 || index >= count || !Number.isFinite(position) ||
    Math.abs(position) > 1.001) {
    return current;
  }
  const value = Math.max(0, Math.min(count - 1, index - position));
  return Math.round(value * 1000) / 1000;
}

export function pageOffset(index: number, cursor: number, enabled: boolean): number {
  return enabled ? Math.min(1, Math.max(-1, index - cursor)) : 0;
}

// A foreground sleeve travels further than the small prints behind it.
export function sleeveShift(offset: number, layer: number): number {
  return offset * (layer === 0 ? 30 : (layer <= 2 ? 15 : 6));
}

export function pageScale(offset: number): number {
  return 1 - Math.abs(offset) * 0.065;
}

export function pageOpacity(offset: number): number {
  return 1 - Math.abs(offset) * 0.54;
}
