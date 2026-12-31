// SPDX-License-Identifier: GPL-3.0

import { AnnualMonth, AnnualReport, AnnualTrack } from '../../data/annual/AnnualReport';
import { annualSeasons } from './AnnualInsights';
import { SongItem } from '../../model/SongItem';

export function annualChapters(report: AnnualReport): string[] {
  const result = ['cover', 'total'];
  if (report.highlights.streakDays > 1) {
    result.push('streak');
  }
  if (annualSeasons(report).filter(season => season.listenMs > 0 || season.playCount > 0).length > 1) {
    result.push('seasons');
  }
  if (report.months.filter((month: AnnualMonth): boolean => month.listenMs > 0).length >= 2) {
    result.push('months');
  }
  if (report.highlights.peakMs > 0) {
    result.push('peak');
  }
  result.push('track');
  if (report.topArtists.length) {
    result.push('artist');
  }
  if (report.metrics.activeDays > 1) {
    result.push('keyword');
  }
  result.push('ticket');
  return result;
}

export function initialYear(available: number[], now: Date): number {
  const last = now.getFullYear() - 1;
  if (now.getMonth() === 0 && available.includes(last)) {
    return last;
  }
  return available.length ? available.reduce((a: number, b: number): number => Math.max(a, b)) : now.getFullYear();
}

export function featuredSeason(report: AnnualReport): number {
  const seasons = annualSeasons(report);
  let best = 0;
  for (let i = 1; i < seasons.length; i++) {
    if (report.metrics.listenMs > 0 ? seasons[i].listenMs > seasons[best].listenMs :
      seasons[i].playCount > seasons[best].playCount) {
      best = i;
    }
  }
  return best;
}

export function chapterTrack(report: AnnualReport, kind: string, selection: number = -1): AnnualTrack | null {
  if (kind === 'seasons') {
    return annualSeasons(report)[selection < 0 ? featuredSeason(report) : selection]?.track ?? null;
  }
  if (kind === 'months') {
    if (selection >= 0) {
      return report.months[selection]?.track ?? null;
    }
    let best: AnnualMonth | null = null;
    for (const month of report.months) {
      if (!best || month.listenMs > best.listenMs) {
        best = month;
      }
    }
    return best?.track ?? null;
  }
  if (kind === 'peak') {
    return report.highlights.track;
  }
  if (kind === 'artist' && report.topArtists.length) {
    return report.topArtists[0].track;
  }
  return report.topTracks[kind === 'ticket' && report.topTracks.length > 1 ? 1 : 0] ?? null;
}

export function replaySongs(report: AnnualReport, songs: Map<string, SongItem>): SongItem[] {
  const result: SongItem[] = [];
  for (const row of report.topTracks) {
    const song = songs.get(row.id);
    if (song) {
      result.push(song);
    }
  }
  return result;
}

export function chapterSongs(report: AnnualReport, kind: string, songs: Map<string, SongItem>,
  selection: number = -1): SongItem[] {
  const representative = chapterTrack(report, kind, selection);
  if ((kind === 'seasons' || kind === 'months') && (!representative || !songs.has(representative.id))) {
    return [];
  }
  const selected = representative ? songs.get(representative.id) : undefined;
  const ranked = replaySongs(report, songs);
  if (kind === 'ticket' && ranked.length > 1) {
    ranked.push(ranked.shift()!);
    return ranked.slice(0, 2);
  }
  const result: SongItem[] = selected ? [selected] : [];
  for (const song of ranked) {
    if (selected !== song) {
      result.push(song);
    }
    if (result.length === 2) {
      break;
    }
  }
  return result;
}

export function annualAccent(year: number, seed: string | null): string {
  if (!seed || !/^#[0-9a-f]{6}$/i.test(seed)) {
    return ['#FFD59A', '#B1EADA', '#DBC5FF'][year % 3];
  }
  let light = '#';
  for (let i = 1; i <= 5; i += 2) {
    light += Math.round(150 + parseInt(seed.slice(i, i + 2), 16) * 0.41).toString(16);
  }
  return light;
}
