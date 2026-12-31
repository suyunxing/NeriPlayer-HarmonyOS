// SPDX-License-Identifier: GPL-3.0
// Ported from the Android upstream project NeriPlayer (github.com/cwuom/NeriPlayer).

import { SongItem } from './SongItem';
import { RepeatMode } from '../player/PlaybackConstants';

/**
 * Durable snapshot of the playback session, written to preferences so the
 * queue and position survive cold starts. Mirrors the Android
 * PersistedState (last_playlist.json).
 *
 * v2 adds optional enhanced-shuffle plan fields: shufflePlanned marks that
 * shufflePlan/shuffleFuture hold the engine-internal planned bag and parked
 * future stack (last future element plays next); v1 payloads omit them and
 * fall back to a freshly built bag on restore.
 */
export class PersistedPlaybackState {
  static readonly CURRENT_VERSION: number = 2;

  version: number;
  songs: SongItem[];
  queueIndex: number;
  positionMs: number;
  repeatMode: RepeatMode;
  shuffle: boolean;
  speed: number;
  shufflePlan: number[];
  shufflePlanned: boolean;
  shuffleFuture: number[];

  constructor(
    songs: SongItem[] = [],
    queueIndex: number = 0,
    positionMs: number = 0,
    repeatMode: RepeatMode = RepeatMode.ALL,
    shuffle: boolean = false,
    speed: number = 1.0,
    shufflePlan: number[] = [],
    shufflePlanned: boolean = false,
    shuffleFuture: number[] = []
  ) {
    this.version = PersistedPlaybackState.CURRENT_VERSION;
    this.songs = songs;
    this.queueIndex = queueIndex;
    this.positionMs = positionMs;
    this.repeatMode = repeatMode;
    this.shuffle = shuffle;
    this.speed = speed;
    this.shufflePlan = shufflePlan;
    this.shufflePlanned = shufflePlanned;
    this.shuffleFuture = shuffleFuture;
  }

  toJson(): string {
    return JSON.stringify(this);
  }

  /**
   * Parses a persisted snapshot. Unknown/missing fields fall back to defaults
   * and an invalid repeatMode falls back to ALL (Android applies the same
   * whitelist on restore). Corrupted shufflePlan/shuffleFuture only drops the
   * plan, never the queue itself. Returns null when the payload is not usable.
   */
  static fromJson(json: string): PersistedPlaybackState | null {
    let raw: Record<string, Object>;
    try {
      raw = JSON.parse(json) as Record<string, Object>;
    } catch (error) {
      return null;
    }
    const songs: SongItem[] = [];
    const rawSongs = raw['songs'];
    if (rawSongs !== undefined && !Array.isArray(rawSongs)) {
      return null;
    }
    if (rawSongs !== undefined) {
      const entries = rawSongs as Object[];
      for (const entry of entries) {
        try {
          songs.push(SongItem.fromJson(JSON.stringify(entry)));
        } catch (error) {
          return null;
        }
      }
    }
    const repeatModeRaw = Number(raw['repeatMode'] ?? RepeatMode.ALL);
    const repeatMode = PersistedPlaybackState.validRepeatMode(repeatModeRaw);
    const speedRaw = Number(raw['speed'] ?? 1.0);
    const shuffle = Boolean(raw['shuffle'] ?? false);
    let shufflePlanned = Boolean(raw['shufflePlanned'] ?? false);
    let shufflePlan: number[] = [];
    let shuffleFuture: number[] = [];
    let planInvalid = false;
    const rawPlan = raw['shufflePlan'];
    if (rawPlan !== undefined) {
      if (!Array.isArray(rawPlan)) {
        planInvalid = true;
      } else {
        const entries = rawPlan as Object[];
        for (const entry of entries) {
          if (typeof entry !== 'number' || !Number.isFinite(entry as number)) {
            planInvalid = true;
            break;
          }
          shufflePlan.push(entry as number);
        }
      }
    }
    const rawFuture = raw['shuffleFuture'];
    if (rawFuture !== undefined) {
      if (!Array.isArray(rawFuture)) {
        planInvalid = true;
      } else {
        const entries = rawFuture as Object[];
        for (const entry of entries) {
          if (typeof entry !== 'number' || !Number.isFinite(entry as number)) {
            planInvalid = true;
            break;
          }
          shuffleFuture.push(entry as number);
        }
      }
    }
    if (planInvalid || !shuffle || !shufflePlanned) {
      shufflePlan = [];
      shuffleFuture = [];
      shufflePlanned = false;
    }
    return new PersistedPlaybackState(
      songs,
      Math.max(0, Number(raw['queueIndex'] ?? 0)),
      Math.max(0, Number(raw['positionMs'] ?? 0)),
      repeatMode,
      shuffle,
      speedRaw > 0 ? speedRaw : 1.0,
      shufflePlan,
      shufflePlanned,
      shuffleFuture
    );
  }

  static validRepeatMode(mode: number): RepeatMode {
    if (mode === RepeatMode.OFF || mode === RepeatMode.ONE || mode === RepeatMode.ALL) {
      return mode;
    }
    return RepeatMode.ALL;
  }
}

/**
 * Validates a persisted planned bag (engine-internal order) against the
 * restored queue: integers within [0, queueSize), no duplicates, never the
 * current track, and no longer than queueSize - 1. A plan shorter than
 * queueSize - 1 is valid (tracks parked by playAt or future are excluded).
 */
export function validateShufflePlan(plan: number[], queueSize: number, currentIndex: number): boolean {
  if (queueSize <= 0 || currentIndex < 0 || currentIndex >= queueSize) {
    return false;
  }
  if (plan.length > queueSize - 1) {
    return false;
  }
  const seen: Set<number> = new Set<number>();
  for (const value of plan) {
    if (!Number.isInteger(value) || value < 0 || value >= queueSize ||
      value === currentIndex || seen.has(value)) {
      return false;
    }
    seen.add(value);
  }
  return true;
}

/**
 * Validates the persisted future stack (last element plays next) against the
 * queue and the planned bag. Future is a replay trajectory, not a set: it may
 * legitimately contain the current track ("play next" on the current song),
 * repeated indices (rollback traces) and be longer than queueSize - 1. Only
 * bounds, integrality and non-overlap with the planned bag are enforced.
 */
export function validateShuffleFuture(
  future: number[],
  plan: number[],
  queueSize: number,
  currentIndex: number
): boolean {
  if (queueSize <= 0 || currentIndex < 0 || currentIndex >= queueSize) {
    return false;
  }
  const inBag: Set<number> = new Set<number>();
  for (const value of plan) {
    inBag.add(value);
  }
  for (const value of future) {
    if (!Number.isInteger(value) || value < 0 || value >= queueSize || inBag.has(value)) {
      return false;
    }
  }
  return true;
}

/**
 * Defensive filter used before persisting a planned bag: the saved plan must
 * never contain the current index, regardless of how the engine reached it.
 */
export function filterPersistedShufflePlan(plan: number[], currentIndex: number): number[] {
  const out: number[] = [];
  for (const value of plan) {
    if (value !== currentIndex) {
      out.push(value);
    }
  }
  return out;
}
