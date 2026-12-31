// SPDX-License-Identifier: GPL-3.0

import { Logger } from '../../app/Logger';
import { SongItem } from '../../model/SongItem';
import { KeyedMutex } from '../../util/KeyedMutex';
import { AnnualJob, PlaybackStatsRepository, StatsRoot } from '../PlaybackStatsRepository';
import { buildSongIndex } from '../StatsSongIndex';
import { AnnualReport } from './AnnualReport';
import { annualYears, buildAnnualReport } from './AnnualReportBuilder';
import { AnnualReportArchive } from './AnnualReportArchive';

// Kept injectable so an index read or preference flush can be suspended across clear() in tests.
export class AnnualQueue {
  private readonly archive: AnnualReportArchive;
  private readonly loadIndex: () => Promise<Map<string, SongItem>>;
  private serial: KeyedMutex = new KeyedMutex();
  private generation: number = -1;
  private capturedYear: number = -1;
  private pending: Map<number, StatsRoot> = new Map<number, StatsRoot>();

  constructor(archive: AnnualReportArchive, loadIndex: () => Promise<Map<string, SongItem>>) {
    this.archive = archive;
    this.loadIndex = loadIndex;
  }

  capture(root: StatsRoot, now: Date, force: boolean, previous: StatsRoot | null): AnnualJob | null {
    const generation = root.clearedAt;
    if (!Number.isSafeInteger(generation) || generation < 0 || generation < this.generation) {
      return null;
    }
    if (generation > this.generation) {
      this.generation = generation;
      this.archive.advance(generation);
      this.serial = new KeyedMutex();
      this.pending.clear();
      this.capturedYear = -1;
    }
    // Ordinary checkpoints in the same year/generation cost no scan, clone, index read or IO.
    if (!force && this.capturedYear === now.getFullYear()) {
      return null;
    }
    this.capturedYear = now.getFullYear();
    // trimDailyBuckets replaces the daily map, never mutates the captured rows. Do not retain
    // lifetime tracks, and don't iterate buckets or start promises while the stats lock is held.
    const snapshot = new StatsRoot();
    snapshot.daily = root.daily;
    snapshot.clearedAt = generation;
    const serial = this.serial;
    return (): Promise<void> => serial.run('annual', async (): Promise<void> => {
      if (generation !== this.generation) {
        return;
      }
      try {
        if (previous !== null && previous.clearedAt === generation) {
          this.enqueue(previous, now);
        }
        this.enqueue(snapshot, now);
        await this.archive.sweep(generation);
        await this.finalize(generation, now);
      } catch (_error) {
        Logger.warn('Annual archive: snapshot retained for next refresh');
      }
    });
  }

  private enqueue(root: StatsRoot, now: Date): void {
    for (const year of annualYears(root, now)) {
      // First source wins. In particular a same-generation sync may have pruned local rows.
      if (year < now.getFullYear() && !this.pending.has(year)) {
        this.pending.set(year, root);
      }
    }
  }

  private async finalize(generation: number, now: Date): Promise<void> {
    let index: Map<string, SongItem> | null = null;
    for (const year of Array.from(this.pending.keys())) {
      const root = this.pending.get(year);
      if (!root || generation !== this.generation) {
        return;
      }
      if (year >= now.getFullYear()) {
        continue;
      }
      let saved = await this.archive.read(year, generation);
      if (!saved && generation === this.generation) {
        if (index === null) {
          index = await this.loadIndex();
        }
        if (generation !== this.generation) {
          return;
        }
        const report = buildAnnualReport(root, index, year, now);
        if (report) {
          saved = await this.archive.save(report);
        }
      }
      if (saved && generation === this.generation) {
        this.pending.delete(year);
      }
    }
  }
}

export class AnnualCoordinator {
  private static readonly archive: AnnualReportArchive = new AnnualReportArchive();
  private static readonly queue: AnnualQueue = new AnnualQueue(AnnualCoordinator.archive, buildSongIndex);

  // Install only after stable-key migration; migration itself uses replaceFromSync.
  static start(): void {
    PlaybackStatsRepository.observeAnnual((root: StatsRoot, now: Date, force: boolean,
      previous: StatsRoot | null): AnnualJob | null => AnnualCoordinator.queue.capture(root, now, force, previous));
    AnnualCoordinator.refresh().catch(() => Logger.warn('Annual archive: startup refresh deferred'));
  }

  static refresh(): Promise<void> {
    return PlaybackStatsRepository.refreshAnnual();
  }

  static read(year: number, clearedAt: number): Promise<AnnualReport | null> {
    return AnnualCoordinator.archive.read(year, clearedAt);
  }

  static years(clearedAt: number): Promise<number[]> {
    return AnnualCoordinator.archive.years(clearedAt);
  }
}
