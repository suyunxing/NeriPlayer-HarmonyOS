// SPDX-License-Identifier: GPL-3.0

import { AnnualReport, AnnualTrack } from '../../data/annual/AnnualReport';
import { coverThumbnailUrl } from '../../util/CoverUrls';
import { chapterTrack } from './AnnualStory';

export function annualCoverUrl(url: string, size: number = 640): string {
  return url.includes('?') || url.includes('#') ? url : coverThumbnailUrl(url, size);
}

/** Keep the artwork tied to the recorded subject, never the fallback audio candidate. */
export function chapterAlbums(report: AnnualReport, covers: Map<string, string>, kind: string,
  season: number, month: number): string[] {
  const urls: string[] = [];
  const add = (track: AnnualTrack | null): void => {
    if (track === null || urls.length >= 7) {
      return;
    }
    const url = covers.get(track.id)?.trim() ?? '';
    if (url && !urls.includes(url)) {
      urls.push(url);
    }
  };
  if (kind === 'cover' || kind === 'keyword') {
    for (const row of report.topTracks) {
      add(row);
    }
  } else if (kind === 'seasons') {
    add(chapterTrack(report, kind, season));
    for (const row of report.months) {
      if (Math.floor(((row.month + 9) % 12) / 3) === season) {
        add(row.track);
      }
    }
  } else if (kind === 'artist' && report.topArtists.length > 0) {
    const artist = report.topArtists[0];
    add(artist.track);
    for (const row of report.topTracks) {
      if (row.artist === artist.name && !artist.name.endsWith('…')) {
        add(row);
      }
    }
  } else if (kind === 'months' || kind === 'peak' || kind === 'track') {
    add(chapterTrack(report, kind, month));
  }
  return urls.map((url: string, i: number): string => annualCoverUrl(url, i ? 384 : 640));
}

/** Use the same foreground sleeve as the chapter, not a playback fallback or an unrelated song. */
export function colourSubject(report: AnnualReport, covers: Map<string, string>, kind: string,
  season: number, month: number): string {
  if (kind === 'streak') {
    return '';
  }
  if (kind === 'total' || kind === 'ticket') {
    for (const row of report.topTracks.slice(0, kind === 'total' ? 3 : 10)) {
      const url = covers.get(row.id);
      if (url) {
        return annualCoverUrl(url);
      }
    }
    return '';
  }
  return chapterAlbums(report, covers, kind, season, month)[0] ?? '';
}
