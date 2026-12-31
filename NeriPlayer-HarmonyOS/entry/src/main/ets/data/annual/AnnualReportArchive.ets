// SPDX-License-Identifier: GPL-3.0

import { AppPreferences } from '../AppPreferences';
import { Logger } from '../../app/Logger';
import { KeyedMutex } from '../../util/KeyedMutex';
import { AnnualReport, AnnualTotals, AnnualTrack } from './AnnualReport';

// Generation is part of the key: even an interrupted clear cannot make old data visible.
const PREFIX = 'annual.local.';
const KEY_PATTERN = /^annual\.local\.(\d+)\.([1-9]\d{3})(?:\.bak)?$/;
// Conservative UTF-8 bound, including non-ASCII labels, before parsing untrusted JSON.
const MAX_BYTES = 128 * 1024;

export interface AnnualStore {
  keys(): Promise<string[]>;
  get(key: string): Promise<string>;
  put(key: string, text: string): Promise<boolean>;
}

class LocalAnnualStore implements AnnualStore {
  async keys(): Promise<string[]> {
    return Object.keys(await AppPreferences.getAll());
  }

  get(key: string): Promise<string> {
    return AppPreferences.getString(key, '');
  }

  put(key: string, text: string): Promise<boolean> {
    return AppPreferences.putStringVerified(key, text);
  }
}

function counter(value: number): boolean {
  return Number.isSafeInteger(value) && value >= 0;
}

function totals(value: AnnualTotals): boolean {
  return counter(value.listenMs) && counter(value.playCount);
}

function label(value: string): boolean {
  return typeof value === 'string' && value.length <= 80 &&
    !/[\u0000-\u001f]|[a-z]+:\/|\\|^\/|\|.*\||[?&](?:token|auth|key)=/i.test(value);
}

function track(value: AnnualTrack | null): boolean {
  return value !== null && Object.keys(value).length === 5 && totals(value) &&
    typeof value.id === 'string' && /^[0-9a-f]{64}$/.test(value.id) && label(value.title) && label(value.artist);
}

function day(value: string, year: number): boolean {
  return typeof value === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(value) && value.startsWith(`${year}-`) &&
    new Date(`${value}T00:00:00Z`).toISOString().slice(0, 10) === value;
}

// Check every field, including the shape of nested objects. Never persist SongItem or raw keys.
function valid(report: AnnualReport, year: number, generation: number): boolean {
  const coverage = report.coverage;
  const metrics = report.metrics;
  const best = report.highlights;
  if (Object.keys(report).length !== 10 || report.schemaVersion !== 1 || report.year !== year ||
    !Number.isInteger(year) || year < 1000 || year > 9999 || !counter(generation) || report.clearedAt !== generation ||
    !counter(report.generatedAt) || report.generatedAt < Date.UTC(year + 1, 0, 1) - 14 * 3600000 ||
    Object.keys(coverage).length !== 3 || typeof coverage.partial !== 'boolean' ||
    !day(coverage.firstDay, year) || !day(coverage.lastDay, year) || coverage.firstDay > coverage.lastDay ||
    Object.keys(metrics).length !== 4 || !totals(metrics) || !(metrics.listenMs || metrics.playCount) ||
    !counter(metrics.trackCount) || metrics.trackCount < 1 || !counter(metrics.activeDays) ||
    metrics.activeDays < 1 || metrics.activeDays > 366 || Object.keys(best).length !== 6 ||
    !day(best.streakStart, year) || !day(best.streakEnd, year) || !counter(best.streakDays) ||
    best.streakDays < 1 || best.streakDays > metrics.activeDays || best.streakStart < coverage.firstDay ||
    best.streakEnd > coverage.lastDay || best.streakStart > best.streakEnd ||
    !counter(best.peakMs) || best.peakMs > metrics.listenMs ||
    !Array.isArray(report.months) || report.months.length !== 12 || !Array.isArray(report.topTracks) ||
    report.topTracks.length !== Math.min(10, metrics.trackCount) || !Array.isArray(report.topArtists) ||
    report.topArtists.length > 5) {
    return false;
  }
  if (metrics.listenMs > 0 ? (!day(best.peakDay, year) || !track(best.track) || best.peakMs === 0) :
    (best.peakDay !== '' || best.track !== null)) {
    return false;
  }
  let ms = 0;
  let count = 0;
  for (let i = 0; i < 12; i++) {
    const month = report.months[i];
    if (Object.keys(month).length !== 4 || month.month !== i + 1 || !totals(month) ||
      (month.listenMs > 0 ? !track(month.track) : month.track !== null)) {
      return false;
    }
    ms += month.listenMs;
    count += month.playCount;
  }
  for (const value of report.topTracks) {
    if (!track(value)) {
      return false;
    }
  }
  for (const artist of report.topArtists) {
    if (Object.keys(artist).length !== 4 || !totals(artist) || !label(artist.name) || !track(artist.track)) {
      return false;
    }
  }
  return ms === metrics.listenMs && count === metrics.playCount;
}

class Copy {
  report: AnnualReport | null = null;
  protectedVersion: boolean = false;

  constructor(text: string, year: number, generation: number) {
    if (!text) {
      return;
    }
    if (typeof text !== 'string' || text.length * 3 > MAX_BYTES) {
      // Cannot safely identify the schema of an oversized value.
      this.protectedVersion = true;
      return;
    }
    try {
      const parsed = JSON.parse(text) as AnnualReport;
      if (parsed.schemaVersion !== undefined && parsed.schemaVersion !== 1) {
        this.protectedVersion = true;
      } else if (valid(parsed, year, generation)) {
        this.report = parsed;
      }
    } catch (_error) {
      // A malformed copy is repairable from its peer or the retained daily snapshot.
    }
  }
}

export class AnnualReportArchive {
  private readonly store: AnnualStore;
  private readonly lock: KeyedMutex = new KeyedMutex();
  private generation: number = -1;
  // A failed flush may already be visible in the Preferences memory cache.
  private readonly unverified: Set<string> = new Set<string>();

  constructor(store: AnnualStore = new LocalAnnualStore()) {
    this.store = store;
  }

  // Synchronous cancellation fence, including for a put already waiting on flush().
  advance(generation: number): void {
    if (counter(generation) && generation > this.generation) {
      this.generation = generation;
    }
  }

  private async write(key: string, value: string, generation: number): Promise<boolean> {
    if (generation !== this.generation) {
      return false;
    }
    this.unverified.add(key);
    const ok = await this.store.put(key, value) && await this.store.get(key) === value;
    if (ok) {
      this.unverified.delete(key);
    } else {
      Logger.warn('Annual archive: verification failed; retry on refresh');
    }
    return ok && generation === this.generation;
  }

  // Enumeration is the index. Discover orphan backups too; blank tombstones carry no report.
  async sweep(generation: number): Promise<void> {
    await this.lock.run(PREFIX, async (): Promise<void> => {
      for (const key of await this.store.keys()) {
        const match = KEY_PATTERN.exec(key);
        if (match && Number(match[1]) < generation && generation === this.generation &&
          (this.unverified.has(key) || await this.store.get(key))) {
          await this.write(key, '', generation);
        }
      }
    });
  }

  async years(generation: number): Promise<number[]> {
    const candidates = new Set<number>();
    for (const key of await this.store.keys()) {
      const match = KEY_PATTERN.exec(key);
      if (match && Number(match[1]) === generation) {
        candidates.add(Number(match[2]));
      }
    }
    const result: number[] = [];
    for (const year of candidates) {
      if (await this.read(year, generation) !== null) {
        result.push(year);
      }
    }
    return generation === this.generation ? result.sort((a: number, b: number): number => b - a) : [];
  }

  read(year: number, generation: number): Promise<AnnualReport | null> {
    return this.resolve(year, generation, null);
  }

  save(report: AnnualReport): Promise<AnnualReport | null> {
    return this.resolve(report.year, report.clearedAt, report);
  }

  private resolve(year: number, generation: number, candidate: AnnualReport | null): Promise<AnnualReport | null> {
    return this.lock.run(PREFIX, async (): Promise<AnnualReport | null> => {
      if (generation !== this.generation || !Number.isInteger(year) || year < 1000 || year > 9999) {
        return null;
      }
      const key = `${PREFIX}${generation}.${year}`;
      const primary = new Copy(await this.store.get(key), year, generation);
      const backup = new Copy(await this.store.get(`${key}.bak`), year, generation);
      let report = primary.report ?? backup.report;
      if (primary.protectedVersion || backup.protectedVersion) {
        return generation === this.generation ? report : null;
      }
      // Validate local year only at creation. Travelling west after Jan 1 must not invalidate
      // an existing ticket; the decoder accepts any possible civil zone up to UTC+14.
      if (report === null && candidate !== null && new Date(candidate.generatedAt).getFullYear() > year) {
        report = new Copy(JSON.stringify(candidate), year, generation).report;
      }
      if (report === null) {
        return null;
      }
      const json = JSON.stringify(report);
      if ((primary.report === null || this.unverified.has(key)) && !await this.write(key, json, generation) &&
        (backup.report === null || this.unverified.has(`${key}.bak`))) {
        return null;
      }
      if (backup.report === null || this.unverified.has(`${key}.bak`)) {
        await this.write(`${key}.bak`, json, generation);
      }
      return generation === this.generation ? report : null;
    });
  }
}
