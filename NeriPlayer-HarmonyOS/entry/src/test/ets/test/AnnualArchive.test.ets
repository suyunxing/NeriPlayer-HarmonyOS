// SPDX-License-Identifier: GPL-3.0

import { describe, expect, it } from '@ohos/hypium';
import { AnnualQueue } from '../../../main/ets/data/annual/AnnualCoordinator';
import { AnnualReport } from '../../../main/ets/data/annual/AnnualReport';
import { AnnualReportArchive, AnnualStore } from '../../../main/ets/data/annual/AnnualReportArchive';
import { buildAnnualReport } from '../../../main/ets/data/annual/AnnualReportBuilder';
import { DailyTrackStats, PlaybackStatsRepository, StatsRoot } from '../../../main/ets/data/PlaybackStatsRepository';
import { SongItem } from '../../../main/ets/model/SongItem';

const NOW = new Date(2027, 0, 1, 12);
const KEY = 'annual.local.0.2026';

class Gate {
  open: () => void = (): void => {};
  wait: Promise<void> = new Promise<void>((resolve: () => void) => {
    this.open = resolve;
  });
}

class FakeStore implements AnnualStore {
  rows: Map<string, string> = new Map<string, string>();
  fail: boolean = false;
  flushFailed: boolean = false;
  corrupt: boolean = false;
  writes: number = 0;
  entered: Gate = new Gate();
  pause: Gate | null = null;

  async keys(): Promise<string[]> {
    return Array.from(this.rows.keys());
  }

  async get(key: string): Promise<string> {
    return this.rows.get(key) ?? '';
  }

  async put(key: string, text: string): Promise<boolean> {
    this.writes++;
    this.entered.open();
    if (this.pause !== null) {
      await this.pause.wait;
    }
    if (this.fail) {
      return false;
    }
    this.rows.set(key, this.corrupt ? '{' : text);
    return !this.flushFailed;
  }
}

function rootFor(year: number = 2026, ms: number = 100): StatsRoot {
  const root = new StatsRoot();
  const stats = new DailyTrackStats();
  stats.listenMs = ms;
  stats.playCount = 1;
  root.daily[`${year}-01-01`] = { '7|album|file:///secret': stats };
  return root;
}

function ticket(ms: number = 100): AnnualReport {
  return buildAnnualReport(rootFor(2026, ms), new Map<string, SongItem>(), 2026, NOW)!;
}

async function emptyIndex(): Promise<Map<string, SongItem>> {
  return new Map<string, SongItem>();
}

export default function annualArchiveTest(): void {
  describe('AnnualArchive', () => {
    it('firstValidFinalWinsAcrossConcurrentWritesAndRestart', 0, async () => {
      const store = new FakeStore();
      const archive = new AnnualReportArchive(store);
      archive.advance(0);
      await Promise.all([archive.save(ticket()), archive.save(ticket(500))]);
      const restart = new AnnualReportArchive(store);
      restart.advance(0);
      expect((await restart.read(2026, 0))?.metrics.listenMs).assertEqual(100);
      expect(store.writes).assertEqual(2);
      expect((await store.get(KEY)).includes('secret')).assertFalse();
      expect(await store.get(KEY)).assertEqual(await store.get(`${KEY}.bak`));
    });

    it('recoversCorruptPrimaryAndFindsBackupWithoutAnIndex', 0, async () => {
      const store = new FakeStore();
      const archive = new AnnualReportArchive(store);
      archive.advance(0);
      store.rows.set(`${KEY}.bak`, JSON.stringify(ticket()));
      expect((await archive.years(0)).join(',')).assertEqual('2026');
      store.rows.set(KEY, '{');
      expect((await archive.save(ticket(900)))?.metrics.listenMs).assertEqual(100);
      expect(await store.get(KEY)).assertEqual(await store.get(`${KEY}.bak`));
      store.rows.set(`${KEY}.bak`, 'null');
      await archive.read(2026, 0);
      expect(await store.get(KEY)).assertEqual(await store.get(`${KEY}.bak`));
    });

    it('rejectsBadDatesLabelsIdsTotalsShapesAndOversizePayloads', 0, async () => {
      const store = new FakeStore();
      const archive = new AnnualReportArchive(store);
      archive.advance(0);
      const invalid = ticket();
      invalid.coverage.firstDay = '2026-02-30';
      expect(await archive.save(invalid) === null).assertTrue();
      const oversized = ticket();
      oversized.topTracks[0].title = '歌'.repeat(81);
      expect(await archive.save(oversized) === null).assertTrue();
      const badId = ticket();
      badId.topTracks[0].id = 'raw|key|uri';
      expect(await archive.save(badId) === null).assertTrue();
      const inconsistent = ticket();
      inconsistent.metrics.listenMs = -1;
      expect(await archive.save(inconsistent) === null).assertTrue();
      store.rows.set(KEY, JSON.stringify(ticket()).replace('{', '{"path":"private",'));
      expect(await archive.read(2026, 0) === null).assertTrue();
      store.rows.set(KEY, '歌'.repeat(50000));
      expect((await archive.years(0)).length).assertEqual(0);
      expect(store.writes).assertEqual(0);
    });

    it('doesNotOverwriteAnUnknownVersionInEitherSlot', 0, async () => {
      const store = new FakeStore();
      const archive = new AnnualReportArchive(store);
      archive.advance(0);
      const future = '{"schemaVersion":2}';
      for (const key of [KEY, `${KEY}.bak`]) {
        store.rows.clear();
        store.rows.set(key, future);
        expect(await archive.save(ticket()) === null).assertTrue();
        expect(await store.get(key)).assertEqual(future);
      }
      expect(store.writes).assertEqual(0);
    });

    it('retriesCorruptReadbackEvenAfterThePreTrimYearDisappears', 0, async () => {
      const store = new FakeStore();
      const archive = new AnnualReportArchive(store);
      const queue = new AnnualQueue(archive, emptyIndex);
      const root = rootFor(2025);
      root.daily['2027-01-01'] = rootFor(2027).daily['2027-01-01'];
      const run = queue.capture(root, NOW, false, null)!;
      root.daily = PlaybackStatsRepository.trimDailyBuckets(root.daily);
      expect(root.daily['2025-01-01'] === undefined).assertTrue();
      store.corrupt = true;
      await run();
      expect(await archive.read(2025, 0) === null).assertTrue();
      store.corrupt = false;
      await queue.capture(root, NOW, true, null)!();
      expect((await archive.years(0)).join(',')).assertEqual('2025');
    });

    it('doesNotTreatACachedUnflushedValueAsADurableReport', 0, async () => {
      const store = new FakeStore();
      const archive = new AnnualReportArchive(store);
      archive.advance(0);
      store.flushFailed = true;
      expect(await archive.save(ticket()) === null).assertTrue();
      expect(await archive.read(2026, 0) === null).assertTrue();
      store.flushFailed = false;
      expect((await archive.read(2026, 0))?.metrics.listenMs).assertEqual(100);
      expect(await store.get(`${KEY}.bak`)).assertEqual(await store.get(KEY));
      archive.advance(1);
      store.flushFailed = true;
      await archive.sweep(1);
      const writes = store.writes;
      store.flushFailed = false;
      await archive.sweep(1);
      expect(store.writes - writes).assertEqual(2);
    });

    it('skipsCurrentYearAndDuplicateCheckpointsAndSharesAnIndexForSync', 0, async () => {
      const store = new FakeStore();
      let loads = 0;
      const archive = new AnnualReportArchive(store);
      const queue = new AnnualQueue(archive, async (): Promise<Map<string, SongItem>> => {
        loads++;
        return emptyIndex();
      });
      const before = rootFor();
      await queue.capture(before, new Date(2026, 11, 31), false, null)!();
      expect(loads).assertEqual(0);
      const after = rootFor(2025);
      after.daily['2026-01-01'] = rootFor(2026, 999).daily['2026-01-01'];
      await queue.capture(after, NOW, true, before)!();
      expect(queue.capture(after, NOW, false, null) === null).assertTrue();
      await queue.capture(after, NOW, true, null)!();
      expect(loads).assertEqual(1);
      expect((await archive.years(0)).join(',')).assertEqual('2026,2025');
      expect((await archive.read(2026, 0))?.metrics.listenMs).assertEqual(100);
    });

    it('cancelsAnOlderIndexReadWithoutBlockingTheNewGeneration', 0, async () => {
      const store = new FakeStore();
      const archive = new AnnualReportArchive(store);
      const entered = new Gate();
      const resume = new Gate();
      const queue = new AnnualQueue(archive, async (): Promise<Map<string, SongItem>> => {
        entered.open();
        await resume.wait;
        return emptyIndex();
      });
      const stale = queue.capture(rootFor(), NOW, true, null)!();
      await entered.wait;
      const cleared = new StatsRoot();
      cleared.clearedAt = 10;
      await queue.capture(cleared, NOW, true, null)!();
      resume.open();
      await stale;
      expect(queue.capture(rootFor(), NOW, true, null) === null).assertTrue();
      expect(store.writes).assertEqual(0);
    });

    it('invalidatesAnInFlightWriteAndRetriesBothFailedTombstones', 0, async () => {
      const store = new FakeStore();
      const archive = new AnnualReportArchive(store);
      archive.advance(0);
      const pause = new Gate();
      store.pause = pause;
      const stale = archive.save(ticket());
      await store.entered.wait;
      archive.advance(10);
      pause.open();
      expect(await stale === null).assertTrue();
      store.rows.set(`${KEY}.bak`, JSON.stringify(ticket()));
      store.fail = true;
      await archive.sweep(10);
      expect(await archive.read(2026, 0) === null).assertTrue();
      expect((await archive.years(10)).length).assertEqual(0);
      expect((await store.get(KEY)).length > 0).assertTrue();
      store.fail = false;
      await archive.sweep(10);
      expect(await store.get(KEY)).assertEqual('');
      expect(await store.get(`${KEY}.bak`)).assertEqual('');
    });
  });
}
