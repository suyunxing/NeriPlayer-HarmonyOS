// SPDX-License-Identifier: GPL-3.0

import { AnnualMonth, AnnualReport, AnnualTrack } from '../../data/annual/AnnualReport';
import { SongItem } from '../../model/SongItem';

export function annualChapters(report: AnnualReport): string[] {
  const result = ['cover', 'total'];
  if (report.highlights.streakDays > 1) {
    result.push('streak');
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

export function chapterTrack(report: AnnualReport, kind: string): AnnualTrack | null {
  if (kind === 'months') {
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

export function chapterSongs(report: AnnualReport, kind: string, songs: Map<string, SongItem>): SongItem[] {
  const representative = chapterTrack(report, kind);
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
