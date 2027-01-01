// SPDX-License-Identifier: GPL-3.0

// Only display data crosses the archive boundary. Resolve covers and playback separately.
export class AnnualTotals {
  listenMs: number = 0;
  playCount: number = 0;
}

export class AnnualTrack extends AnnualTotals {
  id: string = '';
  title: string = '';
  artist: string = '';
}

export class AnnualArtist extends AnnualTotals {
  name: string = '';
  track: AnnualTrack = new AnnualTrack();
}

export class AnnualMonth extends AnnualTotals {
  month: number = 0;
  track: AnnualTrack | null = null;
}

export class AnnualCoverage {
  firstDay: string = '';
  lastDay: string = '';
  partial: boolean = false;
}

export class AnnualMetrics extends AnnualTotals {
  trackCount: number = 0;
  activeDays: number = 0;
}

export class AnnualHighlights {
  streakStart: string = '';
  streakEnd: string = '';
  streakDays: number = 0;
  peakDay: string = '';
  peakMs: number = 0;
  track: AnnualTrack | null = null;
}

export class AnnualReport {
  schemaVersion: number = 1;
  year: number = 0;
  generatedAt: number = 0;
  clearedAt: number = 0;
  coverage: AnnualCoverage = new AnnualCoverage();
  metrics: AnnualMetrics = new AnnualMetrics();
  months: AnnualMonth[] = [];
  highlights: AnnualHighlights = new AnnualHighlights();
  topTracks: AnnualTrack[] = [];
  topArtists: AnnualArtist[] = [];
}

export function annualDuration(ms: number): string {
  if (ms > 0 && ms < 60000) {
    return '不到 1 分钟';
  }
  const minutes = Math.floor(ms / 60000);
  const hours = Math.floor(minutes / 60);
  if (hours === 0) {
    return `${minutes} 分钟`;
  }
  return minutes % 60 === 0 ? `${hours} 小时` : `${hours} 小时 ${minutes % 60} 分钟`;
}
