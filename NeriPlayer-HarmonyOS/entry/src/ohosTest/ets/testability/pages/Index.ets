import { DailyTrackStats, StatsRoot } from '../../../../main/ets/data/PlaybackStatsRepository';
import { buildAnnualReport } from '../../../../main/ets/data/annual/AnnualReportBuilder';
import { SongItem } from '../../../../main/ets/model/SongItem';
import { AnnualEdition } from '../../../../main/ets/view/annual/AnnualEdition';
import { AnnualReportPage } from '../../../../main/ets/view/pages/AnnualReportPage';
import { Router } from '../../../../main/ets/view/Router';

// Device-only fixture: no preferences, song URLs, network or writes to playback history.
async function fixture(year: number): Promise<AnnualEdition> {
  const edition = new AnnualEdition();
  edition.years = [2026, 2025];
  if (year === 2026) {
    edition.report.year = 2026;
    return edition;
  }
  const index = new Map<string, SongItem>();
  const stats = new StatsRoot();
  for (const day of ['2025-02-01', '2025-02-02', '2025-10-03']) {
    stats.daily[day] = {};
    for (let i = 1; i <= 10; i++) {
      const song = new SongItem(i, i === 1 ? '星河' : `远行 · ${i}`, `演唱者 ${i}`);
      const bucket = new DailyTrackStats();
      bucket.playCount = 11 - i;
      bucket.listenMs = bucket.playCount * 60000;
      stats.daily[day][`${i}`] = bucket;
      index.set(`${i}`, song);
    }
  }
  edition.report = buildAnnualReport(stats, index, 2025, new Date(2026, 0, 3))!;
  edition.archived = true;
  return edition;
}

@Entry
@Component
struct Index {
  @State message: string = 'Hello World';
  @StorageProp('test.annual') annual: boolean = false;
  private stack: NavPathStack = new NavPathStack();

  @Builder
  destination(name: string) {
    if (name === Router.ANNUAL) {
      AnnualReportPage({ loadEdition: fixture })
    }
  }

  build() {
    if (this.annual) {
      Navigation(this.stack) {
        Button('年度测试').id('annual.fixture').onClick(() => Router.push(Router.ANNUAL))
      }
      .mode(NavigationMode.Stack)
      .navDestination(this.destination)
      .onAppear(() => {
        Router.attach(this.stack, this.getUIContext());
        AppStorage.setOrCreate('abilityContext', this.getUIContext().getHostContext());
      })
      .onDisAppear(() => Router.detach())
    } else {
      Row() {
        Column() {
          Text(this.message)
            .fontSize(50)
            .fontWeight(FontWeight.Bold)
        }
        .width('100%')
      }
      .height('100%')
    }
  }
}
