// SPDX-License-Identifier: GPL-3.0

import { SongItem } from '../../model/SongItem';
import { MusicPlatform } from '../../model/MusicPlatform';

/**
 * Tuning constants for enhanced (taste-weighted) shuffle. Kept in one place
 * so tests and product tuning share a single source of truth.
 */
export class ShuffleTuning {
  /** Just-played cooldown window. */
  static readonly COOLDOWN_MS: number = 6 * 60 * 60 * 1000;
  /** Time after cooldown for freshness to ramp back to FRESH_MAX. */
  static readonly FRESH_RAMP_MS: number = 7 * 24 * 60 * 60 * 1000;
  /** Freshness ceiling (also the weight of a never-played track). */
  static readonly FRESH_MAX: number = 8;
  /** Freshness floor while inside the cooldown window. */
  static readonly COOLDOWN_WEIGHT: number = 0.1;
  /** Points added per quick skip of an auto-shuffled track. */
  static readonly SKIP_ADD: number = 1;
  /** Upper bound on accumulated skip points. */
  static readonly SKIP_CAP: number = 6;
  /** Half-life for skip points to decay. */
  static readonly SKIP_HALF_LIFE_MS: number = 7 * 24 * 60 * 60 * 1000;
  /** Decayed skip points at or above this bench the track from new cycles. */
  static readonly BENCH_THRESHOLD: number = 2;
  /** Floor for any track weight. */
  static readonly MIN_WEIGHT: number = 0.02;
  /** Absolute upper bound of the quick-skip window. */
  static readonly QUICK_SKIP_MAX_MS: number = 30000;
  /** Fraction of track duration used as quick-skip threshold. */
  static readonly QUICK_SKIP_RATIO: number = 0.25;
  /** Do not repeat an artist within this many previous positions. */
  static readonly ARTIST_GAP: number = 2;
  /** Do not repeat an album immediately after the previous position. */
  static readonly ALBUM_GAP: number = 1;
  /** How far ahead the de-clustering repair scans for a swap partner. */
  static readonly REPAIR_WINDOW: number = 32;
  /** Retention window for inactive taste entries. */
  static readonly PROFILE_RETENTION_MS: number = 180 * 24 * 60 * 60 * 1000;
  /** Hard cap on stored taste entries. */
  static readonly PROFILE_MAX_ENTRIES: number = 5000;
}

/** Per-song local shuffle preference record (never synced). */
export class ShuffleTasteEntry {
  /** Last time the song was played enough to count (0 = never played). */
  lastPlayedAt: number = 0;
  /** Un-decayed skip score baseline relative to skipUpdatedAt. */
  skipPoints: number = 0;
  /** Timestamp at which skipPoints was recorded. */
  skipUpdatedAt: number = 0;
}

/** Versioned root object persisted under the shuffle_taste preferences key. */
export class ShuffleTasteState {
  version: number = 1;
  entries: Record<string, ShuffleTasteEntry> = {};
}

export function decayedSkip(points: number, updatedAt: number, now: number): number {
  if (points <= 0) {
    return 0;
  }
  if (now <= updatedAt) {
    return points;
  }
  const elapsed = now - updatedAt;
  return points * Math.pow(2, -elapsed / ShuffleTuning.SKIP_HALF_LIFE_MS);
}

export function effectiveSkip(entry: ShuffleTasteEntry | undefined, now: number): number {
  if (entry === undefined) {
    return 0;
  }
  return decayedSkip(entry.skipPoints, entry.skipUpdatedAt, now);
}

export function isBenched(entry: ShuffleTasteEntry | undefined, now: number): boolean {
  return effectiveSkip(entry, now) >= ShuffleTuning.BENCH_THRESHOLD;
}

/** Records a quick skip: folds decay into skipPoints at `now` and adds SKIP_ADD. */
export function applySkip(state: ShuffleTasteState, key: string, now: number): void {
  if (key.length === 0) {
    return;
  }
  let entry = state.entries[key];
  if (entry === undefined) {
    entry = new ShuffleTasteEntry();
    state.entries[key] = entry;
  }
  const folded = decayedSkip(entry.skipPoints, entry.skipUpdatedAt, now);
  entry.skipPoints = Math.min(ShuffleTuning.SKIP_CAP, folded + ShuffleTuning.SKIP_ADD);
  entry.skipUpdatedAt = now;
}

/** Records a qualifying play: refreshes lastPlayedAt only (skip decays naturally). */
export function applyPlayed(state: ShuffleTasteState, key: string, now: number): void {
  if (key.length === 0) {
    return;
  }
  let entry = state.entries[key];
  if (entry === undefined) {
    entry = new ShuffleTasteEntry();
    state.entries[key] = entry;
  }
  entry.lastPlayedAt = now;
}

export function freshness(entry: ShuffleTasteEntry | undefined, now: number): number {
  if (entry === undefined || entry.lastPlayedAt <= 0) {
    return ShuffleTuning.FRESH_MAX;
  }
  const elapsed = Math.max(0, now - entry.lastPlayedAt);
  if (elapsed < ShuffleTuning.COOLDOWN_MS) {
    return ShuffleTuning.COOLDOWN_WEIGHT;
  }
  const rampMs = Math.min(Math.max(0, elapsed - ShuffleTuning.COOLDOWN_MS), ShuffleTuning.FRESH_RAMP_MS);
  const ramp = rampMs / ShuffleTuning.FRESH_RAMP_MS;
  return 1 + ramp * (ShuffleTuning.FRESH_MAX - 1);
}

export function weightFor(entry: ShuffleTasteEntry | undefined, now: number): number {
  const w = freshness(entry, now) / (1 + effectiveSkip(entry, now));
  return Math.max(ShuffleTuning.MIN_WEIGHT, w);
}

export function quickSkipThresholdMs(durationMs: number): number {
  if (durationMs > 0) {
    return Math.min(ShuffleTuning.QUICK_SKIP_MAX_MS, durationMs * ShuffleTuning.QUICK_SKIP_RATIO);
  }
  return ShuffleTuning.QUICK_SKIP_MAX_MS;
}

export function isQuickSkip(positionMs: number, durationMs: number): boolean {
  return positionMs < quickSkipThresholdMs(durationMs);
}

export function shouldRecordSkip(
  originAuto: boolean,
  manual: boolean,
  positionMs: number,
  durationMs: number
): boolean {
  return originAuto && manual && isQuickSkip(positionMs, durationMs);
}

/** Taste effect of leaving the current track. */
export enum DepartureTasteOutcome {
  NONE = 0,
  PLAYED = 1,
  SKIP = 2
}

/**
 * Classifies a departure into the taste table. trackStarted is false while the
 * selected track has not begun its own transition yet (e.g. a second skip
 * while the previous track is still fading out): positionMs/durationMs still
 * describe the previous track. A selection that never played is not feedback.
 */
export function resolveDepartureTasteOutcome(
  originAuto: boolean,
  manual: boolean,
  positionMs: number,
  durationMs: number,
  trackStarted: boolean = true
): DepartureTasteOutcome {
  if (!trackStarted) {
    return DepartureTasteOutcome.NONE;
  }
  if (shouldRecordSkip(originAuto, manual, positionMs, durationMs)) {
    return DepartureTasteOutcome.SKIP;
  }
  if (manual && !isQuickSkip(positionMs, durationMs)) {
    return DepartureTasteOutcome.PLAYED;
  }
  return DepartureTasteOutcome.NONE;
}

/**
 * Normalized primary-artist group key used by the de-clustering pass.
 * Empty artist -> '' (no constraint).
 */
export function primaryArtistKey(song: SongItem): string {
  const raw = song.displayArtist.trim().toLowerCase();
  if (raw.length === 0) {
    return '';
  }
  const separators: string[] = ['/', ',', '&', '、'];
  let first = -1;
  for (const sep of separators) {
    const idx = raw.indexOf(sep);
    if (idx >= 0 && (first < 0 || idx < first)) {
      first = idx;
    }
  }
  if (first > 0) {
    const head = raw.substring(0, first).trim();
    return head.length > 0 ? head : raw;
  }
  return raw;
}

/**
 * Normalized album group key: numeric albumId when available, else lowercased
 * album title; empty when the song carries neither.
 */
export function albumKey(song: SongItem): string {
  if (song.albumId > 0) {
    return `#${song.albumId}`;
  }
  const name = song.album.trim().toLowerCase();
  // The adapter uses the platform name as a display placeholder. Treating it
  // as a real album makes every swap fail even for unrelated uploaders.
  if (name === 'bilibili' && (song.platform === MusicPlatform.BILIBILI || song.channelId === 'bilibili')) {
    return '';
  }
  return name;
}

function isValidNonNegativeNumber(value: Object | undefined): boolean {
  if (value === undefined || typeof value !== 'number') {
    return false;
  }
  const num = value as number;
  return Number.isFinite(num) && num >= 0;
}

/**
 * Parses persisted taste JSON. Returns null when the root payload itself is
 * unusable (so SchemaStore can try .bak); malformed individual entries are
 * dropped without rejecting the rest of the table.
 */
export function parseTasteState(json: string): ShuffleTasteState | null {
  let parsed: Object;
  try {
    parsed = JSON.parse(json) as Object;
  } catch (_error) {
    return null;
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
    return null;
  }
  const raw = parsed as Record<string, Object>;
  const state = new ShuffleTasteState();
  const rawVersion = raw['version'];
  if (typeof rawVersion === 'number' && Number.isFinite(rawVersion) && rawVersion >= 1) {
    state.version = rawVersion as number;
  }
  const rawEntries = raw['entries'];
  if (rawEntries === undefined || rawEntries === null || typeof rawEntries !== 'object' || Array.isArray(rawEntries)) {
    return state;
  }
  const entriesObj = rawEntries as Record<string, Object>;
  for (const key of Object.keys(entriesObj)) {
    if (key.trim().length === 0) {
      continue;
    }
    const value = entriesObj[key];
    if (value === null || typeof value !== 'object' || Array.isArray(value)) {
      continue;
    }
    const item = value as Record<string, Object>;
    const lastRaw = item['lastPlayedAt'];
    const skipRaw = item['skipPoints'];
    const skipAtRaw = item['skipUpdatedAt'];
    if ((lastRaw !== undefined && !isValidNonNegativeNumber(lastRaw)) ||
      (skipRaw !== undefined && !isValidNonNegativeNumber(skipRaw)) ||
      (skipAtRaw !== undefined && !isValidNonNegativeNumber(skipAtRaw))) {
      continue;
    }
    const entry = new ShuffleTasteEntry();
    entry.lastPlayedAt = lastRaw !== undefined ? lastRaw as number : 0;
    entry.skipPoints = skipRaw !== undefined ? skipRaw as number : 0;
    entry.skipUpdatedAt = skipAtRaw !== undefined ? skipAtRaw as number : 0;
    state.entries[key] = entry;
  }
  return state;
}

export function serializeTasteState(state: ShuffleTasteState): string {
  return JSON.stringify(state);
}

/**
 * Enforces retention and size cap by rebuilding the entries map (ArkTS has
 * no delete operator on Record keys). Returns a fresh state object.
 */
export function pruneTasteState(state: ShuffleTasteState, now: number): ShuffleTasteState {
  const kept: Record<string, ShuffleTasteEntry> = {};
  for (const key of Object.keys(state.entries)) {
    const entry = state.entries[key];
    const stale = entry.lastPlayedAt <= 0 || (now - entry.lastPlayedAt) > ShuffleTuning.PROFILE_RETENTION_MS;
    const skipGone = effectiveSkip(entry, now) < 0.05;
    if (stale && skipGone) {
      continue;
    }
    kept[key] = entry;
  }
  const keys = Object.keys(kept);
  const result = new ShuffleTasteState();
  result.version = state.version;
  if (keys.length <= ShuffleTuning.PROFILE_MAX_ENTRIES) {
    result.entries = kept;
    return result;
  }
  keys.sort((left: string, right: string): number => {
    const lt = Math.max(kept[left].lastPlayedAt, kept[left].skipUpdatedAt);
    const rt = Math.max(kept[right].lastPlayedAt, kept[right].skipUpdatedAt);
    if (lt !== rt) {
      return lt > rt ? -1 : 1;
    }
    return left < right ? -1 : (left > right ? 1 : 0);
  });
  const capped: Record<string, ShuffleTasteEntry> = {};
  const limit = ShuffleTuning.PROFILE_MAX_ENTRIES;
  for (let i = 0; i < limit; i++) {
    capped[keys[i]] = kept[keys[i]];
  }
  result.entries = capped;
  return result;
}
