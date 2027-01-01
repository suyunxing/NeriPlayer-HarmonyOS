// SPDX-License-Identifier: GPL-3.0

import { DailyTrackStats, PlaybackStatsRepository, StatsRoot } from '../PlaybackStatsRepository';
import { SongItem } from '../../model/SongItem';
import { sha256Bytes } from '../../sync/SyncModels';
import { AnnualArtist, AnnualMonth, AnnualReport, AnnualTotals, AnnualTrack } from './AnnualReport';

// Convert a civil date to a calendar ordinal, not the instant at local midnight.
function ordinal(day: string): number {
  if (!/^[1-9]\d{3}-\d{2}-\d{2}$/.test(day)) {
    return -Infinity;
  }
  const year = Number(day.slice(0, 4));
  const month = Number(day.slice(5, 7));
  const date = Number(day.slice(8));
  const ms = Date.UTC(year, month - 1, date);
  return month >= 1 && month <= 12 && date >= 1 && ms < Date.UTC(year, month, 1) ? ms / 86400000 : -Infinity;
}

function validDay(day: string, today: string): boolean {
  return day <= today && Number.isFinite(ordinal(day));
}

function positive(value: number): number {
  return Number.isFinite(value) && value > 0 ? value : 0;
}

export function annualYears(root: StatsRoot, now: Date): number[] {
  const today = PlaybackStatsRepository.dayKey(now.getTime());
  const years = new Set<number>();
  for (const day of Object.keys(root.daily)) {
    const year = Number(day.slice(0, 4));
    const rows = root.daily[day];
    if (!rows || years.has(year) || !validDay(day, today)) {
      continue;
    }
    for (const key of Object.keys(rows)) {
      const value = rows[key];
      if (key && value && (positive(value.listenMs) || positive(value.playCount))) {
        years.add(year);
        break;
      }
    }
  }
  return Array.from(years).sort((a: number, b: number): number => b - a);
}

export function annualId(key: string): string {
  return sha256Bytes(key).map((b: number): string => b.toString(16).padStart(2, '0')).join('');
}

// Album/URI-bearing keys, paths and URL-like metadata must never reach the ticket.
function label(text: string): string {
  const value = text.trim();
  if (/(?:[a-z]+:\/|[a-z]:\\|\\|^\/|\|.*\||(?:^|\s)\.{0,2}\/\S+\/|[?&](?:token|auth|key)=)/i.test(value)) {
    return '';
  }
  return value.replace(/[\u0000-\u001f]/g, ' ');
}

function bounded(text: string): string {
  return text.length <= 80 ? text : text.slice(0, 79).replace(/[\uD800-\uDBFF]$/, '') + '…';
}

class Ranked extends AnnualTotals {
  key: string = '';
  firstDay: string = '';

  constructor(key: string, day: string) {
    super();
    this.key = key;
    this.firstDay = day;
  }
}

function order(a: string, b: string): number {
  return a < b ? -1 : (a === b ? 0 : 1);
}

function byTime(a: Ranked, b: Ranked): number {
  return b.listenMs - a.listenMs || order(a.firstDay, b.firstDay) || order(a.key, b.key);
}

function add(target: AnnualTotals, ms: number, count: number): void {
  target.listenMs += ms;
  target.playCount += count;
}

function accumulate(rows: Map<string, Ranked>, key: string, day: string, ms: number, count: number): Ranked {
  let row = rows.get(key);
  if (!row) {
    row = new Ranked(key, day);
    rows.set(key, row);
  }
  add(row, ms, count);
  return row;
}

function display(row: Ranked, index: Map<string, SongItem>): AnnualTrack {
  const song = index.get(row.key);
  const track = new AnnualTrack();
  track.id = annualId(row.key);
  track.title = bounded(label(song?.displayName ?? ''));
  track.artist = bounded(label(song?.displayArtist ?? ''));
  add(track, row.listenMs, row.playCount);
  return track;
}

function rank(report: AnnualReport, songs: Ranked[], index: Map<string, SongItem>): void {
  report.metrics.trackCount = songs.length;
  songs.sort((a: Ranked, b: Ranked): number => b.playCount - a.playCount || b.listenMs - a.listenMs || order(a.key, b.key));
  report.topTracks = songs.slice(0, 10).map((row: Ranked): AnnualTrack => display(row, index));
  const artists = new Map<string, Ranked>();
  const representatives = new Map<string, Ranked>();
  for (const row of songs) {
    const name = label(index.get(row.key)?.displayArtist ?? '');
    if (!name) {
      continue;
    }
    accumulate(artists, name, row.firstDay, row.listenMs, row.playCount);
    const current = representatives.get(name);
    if (!current || byTime(row, current) < 0) {
      representatives.set(name, row);
    }
  }
  const sorted = Array.from(artists.values()).sort((a: Ranked, b: Ranked): number =>
    b.listenMs - a.listenMs || b.playCount - a.playCount || order(a.key, b.key));
  for (const row of sorted.slice(0, 5)) {
    const artist = new AnnualArtist();
    artist.name = bounded(row.key);
    add(artist, row.listenMs, row.playCount);
    artist.track = display(representatives.get(row.key)!, index);
    report.topArtists.push(artist);
  }
}

export function buildAnnualReport(root: StatsRoot, index: Map<string, SongItem>, year: number,
  now: Date): AnnualReport | null {
  const report = new AnnualReport();
  report.year = year;
  report.generatedAt = now.getTime();
  report.clearedAt = root.clearedAt;
  const today = PlaybackStatsRepository.dayKey(report.generatedAt);
  const songs = new Map<string, Ranked>();
  const monthly: Map<string, Ranked>[] = [];
  for (let i = 1; i <= 12; i++) {
    const month = new AnnualMonth();
    month.month = i;
    report.months.push(month);
    monthly.push(new Map<string, Ranked>());
  }
  let buckets = 0;
  let hasModernBucket = false;
  let previous = -Infinity;
  let streak = 0;
  let start = '';
  const highlights = report.highlights;
  for (const day of Object.keys(root.daily).sort()) {
    const rows: Record<string, DailyTrackStats> = root.daily[day];
    if (!rows) {
      continue;
    }
    const keys = Object.keys(rows);
    buckets += keys.length;
    if (!day.startsWith(`${year}-`) || !validDay(day, today)) {
      continue;
    }
    const m = Number(day.slice(5, 7)) - 1;
    let dayMs = 0;
    let best: Ranked | null = null;
    for (const key of keys) {
      const value = rows[key];
      if (!key || !value) {
        continue;
      }
      const ms = positive(value.listenMs);
      const count = positive(value.playCount);
      if (!ms && !count) {
        continue;
      }
      hasModernBucket = hasModernBucket || count > 0 || value.firstPlayedAt > 0 || value.lastPlayedAt > 0;
      add(report.metrics, ms, count);
      add(report.months[m], ms, count);
      accumulate(songs, key, day, ms, count);
      accumulate(monthly[m], key, day, ms, count);
      dayMs += ms;
      const single = new Ranked(key, day);
      add(single, ms, count);
      if (best === null || byTime(single, best) < 0) {
        best = single;
      }
    }
    if (best === null) {
      continue;
    }
    report.metrics.activeDays++;
    report.coverage.firstDay = report.coverage.firstDay || day;
    report.coverage.lastDay = day;
    const current = ordinal(day);
    if (current !== previous + 1) {
      streak = 0;
      start = day;
    }
    streak++;
    previous = current;
    if (streak > highlights.streakDays) {
      highlights.streakDays = streak;
      highlights.streakStart = start;
      highlights.streakEnd = day;
    }
    if (dayMs > highlights.peakMs) {
      highlights.peakMs = dayMs;
      highlights.peakDay = day;
      highlights.track = display(best, index);
    }
  }
  if (!songs.size) {
    return null;
  }
  report.coverage.partial = year < now.getFullYear() || !hasModernBucket ||
    buckets >= PlaybackStatsRepository.MAX_DAILY_BUCKETS || root.clearedAt >= new Date(year, 0, 1).getTime();
  rank(report, Array.from(songs.values()), index);
  for (let i = 0; i < 12; i++) {
    if (report.months[i].listenMs > 0) {
      const first = Array.from(monthly[i].values()).sort(byTime)[0];
      report.months[i].track = display(first, index);
    }
  }
  return report;
}
