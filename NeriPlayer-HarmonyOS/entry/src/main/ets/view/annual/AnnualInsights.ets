// SPDX-License-Identifier: GPL-3.0

import { AnnualMonth, AnnualReport, AnnualTotals, AnnualTrack } from '../../data/annual/AnnualReport';

export class AnnualSeason extends AnnualTotals {
  name: string;
  percent: number = 0;
  month: number = 0;
  // The archive only identifies a representative track for the selected month.
  track: AnnualTrack | null = null;

  constructor(name: string) {
    super();
    this.name = name;
  }
}

function season(report: AnnualReport, name: string, months: number[]): AnnualSeason {
  const result = new AnnualSeason(name);
  let peak = new AnnualMonth();
  // Frozen months are in calendar order, so ties keep the earlier month.
  for (const row of report.months) {
    if (!months.includes(row.month)) {
      continue;
    }
    result.listenMs += row.listenMs;
    result.playCount += row.playCount;
    if (row.listenMs > peak.listenMs || (peak.listenMs === 0 && row.playCount > peak.playCount)) {
      peak = row;
    }
  }
  result.month = peak.month;
  result.track = peak.track;
  return result;
}

export function annualSeasons(report: AnnualReport): AnnualSeason[] {
  const seasons = [season(report, '春', [3, 4, 5]), season(report, '夏', [6, 7, 8]),
    season(report, '秋', [9, 10, 11]), season(report, '冬', [12, 1, 2])];
  const byTime = seasons.some((item: AnnualSeason): boolean => item.listenMs > 0);
  const weights = seasons.map((item: AnnualSeason): number => byTime ? item.listenMs : item.playCount);
  const total = weights.reduce((sum: number, weight: number): number => sum + weight, 0);
  if (total === 0) {
    return seasons;
  }
  const remainders: number[] = [];
  let left = 100;
  for (let i = 0; i < seasons.length; i++) {
    const scaled = weights[i] * 100;
    seasons[i].percent = Math.floor(scaled / total);
    left -= seasons[i].percent;
    remainders.push(scaled % total);
  }
  // Break equal remainders in display order without reordering the seasons.
  const order = [0, 1, 2, 3].sort((a: number, b: number): number => remainders[b] - remainders[a] || a - b);
  for (let i = 0; i < left; i++) {
    seasons[order[i]].percent++;
  }
  return seasons;
}

class Insight {
  keyword: string;
  reason: string;

  constructor(keyword: string, reason: string) {
    this.keyword = keyword;
    this.reason = reason;
  }
}

function insight(report: AnnualReport): Insight {
  const metrics = report.metrics;
  const streak = report.highlights.streakDays;
  if (streak >= 7) {
    return new Insight('长跑', `最长的一段，连续 ${streak} 天都有听歌记录。`);
  }
  const plays = report.topTracks[0]?.playCount ?? 0;
  if (plays >= 3 && plays <= metrics.playCount && plays * 2 >= metrics.playCount) {
    return new Insight('重逢', `记录的 ${metrics.playCount} 次播放里，有 ${plays} 次是同一首歌。`);
  }
  const months = report.months.filter((row: AnnualMonth): boolean => row.listenMs > 0 || row.playCount > 0).length;
  if (months >= 6 || metrics.activeDays >= 30) {
    return new Insight('常伴', `${months} 个月里，共有 ${metrics.activeDays} 天留下了听歌记录。`);
  }
  if (metrics.trackCount >= 50) {
    return new Insight('远游', `听过的歌里，有 ${metrics.trackCount} 首不同的曲目。`);
  }
  if (metrics.activeDays > 1) {
    return new Insight('回响', `${metrics.activeDays} 天里，听过 ${metrics.trackCount} 首不同的歌。`);
  }
  if (metrics.activeDays === 1) {
    return new Insight('序曲', `目前有 1 天的听歌记录，收录了 ${metrics.trackCount} 首歌。`);
  }
  return new Insight('留白', '目前有 0 天的听歌记录。');
}

export function annualKeyword(report: AnnualReport): string {
  return insight(report).keyword;
}

export function annualReason(report: AnnualReport): string {
  return insight(report).reason;
}
