// SPDX-License-Identifier: GPL-3.0

import { AnnualReport, AnnualTrack } from '../../data/annual/AnnualReport';
import { coverThumbnailUrl } from '../../util/CoverUrls';
import { chapterTrack } from './AnnualStory';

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
  return urls.map((url: string, i: number): string => url.includes('?') ? url : coverThumbnailUrl(url, i ? 384 : 640));
}
