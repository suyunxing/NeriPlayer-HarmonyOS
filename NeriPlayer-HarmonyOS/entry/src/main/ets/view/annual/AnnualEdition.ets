// SPDX-License-Identifier: GPL-3.0

import { AnnualCoordinator } from '../../data/annual/AnnualCoordinator';
import { AnnualReport } from '../../data/annual/AnnualReport';
import { annualId, annualYears, buildAnnualReport } from '../../data/annual/AnnualReportBuilder';
import { PlaybackStatsRepository } from '../../data/PlaybackStatsRepository';
import { buildSongIndex } from '../../data/StatsSongIndex';
import { SongItem } from '../../model/SongItem';
import { initialYear } from './AnnualStory';

export class AnnualEdition {
  report: AnnualReport = new AnnualReport();
  years: number[] = [];
  archived: boolean = false;
  covers: Map<string, string> = new Map<string, string>();
  songs: Map<string, SongItem> = new Map<string, SongItem>();

  static async load(request: number, cancelled: () => boolean): Promise<AnnualEdition> {
    const edition = new AnnualEdition();
    await AnnualCoordinator.refresh().catch(() => {});
    if (cancelled()) {
      return edition;
    }
    const now = new Date();
    const current = now.getFullYear();
    const root = await PlaybackStatsRepository.snapshot();
    const saved = await AnnualCoordinator.years(root.clearedAt).catch((): number[] => []);
    const all = new Set<number>(annualYears(root, now));
    for (const year of saved) {
      if (year < current) {
        all.add(year);
      }
    }
    const year = request || initialYear(Array.from(all), now);
    all.add(current);
    edition.years = Array.from(all).sort((a: number, b: number): number => b - a);
    const archive = year < current ? await AnnualCoordinator.read(year, root.clearedAt).catch(() => null) : null;
    if (cancelled() || (!archive && !all.has(year))) {
      edition.report.year = year;
      return edition;
    }
    const index = await buildSongIndex().catch((): Map<string, SongItem> => new Map<string, SongItem>());
    if (cancelled()) {
      return edition;
    }
    const report = archive ?? buildAnnualReport(root, index, year, now);
    if (report === null) {
      edition.report.year = year;
      return edition;
    }
    edition.report = report;
    edition.archived = archive !== null;
    // Never keep an entire library in the page or persist its current URLs in a finalized report.
    const wanted = new Set<string>();
    for (const row of report.topTracks) {
      wanted.add(row.id);
    }
    for (const month of report.months) {
      if (month.track) {
        wanted.add(month.track.id);
      }
    }
    if (report.highlights.track) {
      wanted.add(report.highlights.track.id);
    }
    for (const artist of report.topArtists) {
      wanted.add(artist.track.id);
    }
    let processed = 0;
    for (const key of index.keys()) {
      // Give navigation and clear events a chance to cancel large library lookups.
      if (++processed % 128 === 0) {
        await new Promise<void>((resolve) => setTimeout(resolve, 0));
        if (cancelled()) {
          return edition;
        }
      }
      const id = annualId(key);
      if (wanted.has(id)) {
        const song = index.get(key)!;
        edition.songs.set(id, song);
        if (song.effectiveCoverUrl.trim()) {
          edition.covers.set(id, song.effectiveCoverUrl.trim());
        }
        wanted.delete(id);
        if (wanted.size === 0) {
          break;
        }
      }
    }
    return edition;
  }
}
