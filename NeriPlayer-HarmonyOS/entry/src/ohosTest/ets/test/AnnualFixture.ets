import { DailyTrackStats, StatsRoot } from '../../../main/ets/data/PlaybackStatsRepository';
import { buildAnnualReport } from '../../../main/ets/data/annual/AnnualReportBuilder';
import { SongItem } from '../../../main/ets/model/SongItem';
import { AnnualEdition } from '../../../main/ets/view/annual/AnnualEdition';

// Fictional listening history, intentionally disconnected from preferences and playback.
export async function annualFixture(year: number): Promise<AnnualEdition> {
  const edition = new AnnualEdition();
  edition.years = [2026, 2025];
  if (year === 2026) {
    edition.report.year = year;
    return edition;
  }
  const index = new Map<string, SongItem>();
  const stats = new StatsRoot();
  const songs = ['落日列车', '岛屿电台', '春山来信', '散步到银河', '海风信笺', '冬日航线', '月台上的猫', '候鸟归来', '橘子汽水', '十月放映室'];
  const artists = ['南岸乐队', '小满', '风铃与树', '宇宙邮差', '蓝色时差'];
  const days = [6, 2, 5, 4, 6, 8, 12, 9, 5, 7, 2, 4];
  for (let m = 0; m < days.length; m++) {
    for (let date = 1; date <= days[m]; date++) {
      const day = `2025-${String(m + 1).padStart(2, '0')}-${String(date).padStart(2, '0')}`;
      stats.daily[day] = {};
      for (let i = 0; i < songs.length; i++) {
        const key = `${i + 1}`;
        index.set(key, new SongItem(i + 1, songs[i], artists[i % artists.length]));
        const bucket = new DailyTrackStats();
        bucket.playCount = 1 + (i === m % songs.length ? 3 : 0) + (i === 0 ? 1 : 0);
        bucket.listenMs = bucket.playCount * (175000 + 3600 * i);
        stats.daily[day][key] = bucket;
      }
    }
  }
  edition.report = buildAnnualReport(stats, index, 2025, new Date(2026, 0, 3))!;
  edition.archived = true;
  return edition;
}
