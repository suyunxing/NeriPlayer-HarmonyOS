// SPDX-License-Identifier: GPL-3.0

import { describe, expect, it, MockKit } from '@ohos/hypium';
import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { abilityDelegatorRegistry, Driver, ON } from '@kit.TestKit';
import { AppPreferences } from '../../../main/ets/data/AppPreferences';
import { DailyTrackStats, StatsRoot } from '../../../main/ets/data/PlaybackStatsRepository';
import { buildAnnualReport } from '../../../main/ets/data/annual/AnnualReportBuilder';
import { MusicPlatform } from '../../../main/ets/model/MusicPlatform';
import { stableKeyOf } from '../../../main/ets/model/SongIdentity';
import { SongItem } from '../../../main/ets/model/SongItem';
import { PlayerManager } from '../../../main/ets/player/PlayerManager';
import { CastSource } from '../../../main/ets/player/cast/CastSource';
import { AnnualSoundtrackSession } from '../../../main/ets/player/annual/AnnualSoundtrackSession';
import { sampleSleeve } from './AnnualFixture';
import { annualCoverSeed } from '../../../main/ets/view/annual/AnnualCoverSeed';
import { renderAnnualPoster } from '../../../main/ets/view/annual/AnnualPoster';

const WAV_SECONDS = 2;

function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve) => setTimeout(resolve, ms));
}

// Mono PCM16, low-amplitude 440 Hz tone, not a zero-filled silent clip.
function makeWav(): ArrayBuffer {
  const rate = 44100;
  const bytes = rate * WAV_SECONDS * 2;
  const wav = new ArrayBuffer(44 + bytes);
  const view = new DataView(wav);
  view.setUint32(0, 0x52494646); // RIFF
  view.setUint32(4, bytes + 36, true);
  view.setUint32(8, 0x57415645); // WAVE
  view.setUint32(12, 0x666d7420); // fmt
  view.setUint32(16, 16, true);
  view.setUint16(20, 1, true);
  view.setUint16(22, 1, true);
  view.setUint32(24, rate, true);
  view.setUint32(28, rate * 2, true);
  view.setUint16(32, 2, true);
  view.setUint16(34, 16, true);
  view.setUint32(36, 0x64617461); // data
  view.setUint32(40, bytes, true);
  for (let i = 0; i < rate * WAV_SECONDS; i++) {
    view.setInt16(44 + i * 2, Math.round(1800 * Math.sin(2 * Math.PI * 440 * i / rate)), true);
  }
  return wav;
}

async function waitFor(states: string[], status: string): Promise<void> {
  const deadline = Date.now() + 9000;
  while (states.indexOf(status) < 0) {
    if (Date.now() >= deadline || states.includes('silent') || states.includes('interrupted')) {
      throw new Error(`Expected ${status}, got ${states.join(' -> ')}`);
    }
    await sleep(40);
  }
}

// Read raw values: SchemaStore.load can repair a corrupt primary from .bak.
// Compare booleans only so a failed assertion never prints private payloads.
async function snapshot(): Promise<string[]> {
  return [await AppPreferences.getString('playback_stats', ''), await AppPreferences.getString('history', ''),
    await AppPreferences.getString('playback_state', ''), JSON.stringify(PlayerManager.getQueue()),
    String(PlayerManager.getCurrentQueueIndex())];
}

async function withSoundtrack(check: (session: AnnualSoundtrackSession, song: SongItem,
  states: string[]) => Promise<void>): Promise<void> {
  const context = abilityDelegatorRegistry.getAbilityDelegator().getAppContext().getApplicationContext();
  const path = `${context.cacheDir}/annual-${util.generateRandomUUID(false)}.wav`;
  const file = await fileIo.open(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY);
  try {
    try {
      const wav = makeWav();
      expect(await fileIo.write(file.fd, wav)).assertEqual(wav.byteLength);
    } finally {
      await fileIo.close(file);
    }
    const song = new SongItem(101, 'Test tone', 'Fixture', 'Annual', 0, WAV_SECONDS * 1000, '', path, MusicPlatform.LOCAL);
    song.localFilePath = path;
    const before = await snapshot();
    if (PlayerManager.isTransportActive()) {
      throw new Error('Annual soundtrack tests require an idle main player');
    }
    const states: string[] = [];
    const session = new AnnualSoundtrackSession((state: string): void => {
      states.push(state);
    });
    let closingAt = 0;
    try {
      await check(session, song, states);
    } finally {
      closingAt = states.length;
      await session.close(true);
    }
    // Outlast both the 250 ms clip debounce and a pending playback-state write.
    await sleep(800);
    expect(states.slice(closingAt).includes('playing')).assertFalse();
    const after = await snapshot();
    expect(after[0] === before[0]).assertTrue();
    expect(after[1] === before[1]).assertTrue();
    expect(after[2] === before[2]).assertTrue();
    expect(after[3] === before[3]).assertTrue();
    expect(after[4] === before[4]).assertTrue();
  } finally {
    await fileIo.unlink(path);
  }
}

export default function annualReportTest(): void {
  describe('ActsAnnualReportTest', () => {
    it('localWavPlaysAndMutesWithoutChangingPlaybackData', 0, async () => {
      await withSoundtrack(async (session: AnnualSoundtrackSession, song: SongItem, states: string[]) => {
        session.show([song]);
        await waitFor(states, 'playing');
        expect(states[0]).assertEqual('preparing');
        session.mute();
        await sleep(600);
        expect(states[states.length - 1]).assertEqual('muted');
        expect(states.lastIndexOf('playing')).assertEqual(states.indexOf('playing'));
      });
    });

    it('closingAnnualWavKeepsTheCastDescriptorReadableAtItsOwnOffset', 0, async () => {
      await withSoundtrack(async (session: AnnualSoundtrackSession, song: SongItem, states: string[]) => {
        const cast = await new CastSource('').resolve(song, '', (): void => {
          throw new Error('Unexpected download for local WAV');
        });
        try {
          session.show([song]);
          await waitFor(states, 'playing');
          await session.close(false);
          const header = new ArrayBuffer(4);
          expect(fileIo.readSync(cast.fd, header)).assertEqual(4);
          expect(new DataView(header).getUint32(0)).assertEqual(0x52494646);
          expect(fileIo.statSync(cast.fd).size).assertEqual(cast.length);
        } finally {
          cast.close();
        }
      });
    });

    it('interruptionWhileReleasingRealWavPreventsAnnualReplay', 0, async () => {
      await withSoundtrack(async (session: AnnualSoundtrackSession, song: SongItem, states: string[]) => {
        session.show([song]);
        await waitFor(states, 'playing');
        const mocks = new MockKit();
        let starts = 0;
        try {
          mocks.mockProperty(PlayerManager, 'playPlaylist', (): Promise<void> => {
            starts++;
            return Promise.resolve();
          });
          expect(AnnualSoundtrackSession.canReplay()).assertTrue();
          const replay = AnnualSoundtrackSession.replayAfterRelease([song], () => session.close(false),
            (): boolean => true, () => { throw new Error('Unexpected replay failure'); });
          AnnualSoundtrackSession.interrupt();
          expect(await replay).assertFalse();
          expect(starts).assertEqual(0);
          expect(states[states.length - 1]).assertEqual('interrupted');
        } finally {
          mocks.clear(PlayerManager);
        }
      });
    });

    it('closingPlayingWavDoesNotRestartIt', 0, async () => {
      await withSoundtrack(async (session: AnnualSoundtrackSession, song: SongItem, states: string[]) => {
        session.show([song]);
        await waitFor(states, 'playing');
        // Allow the real AVPlayer fade-in to complete before normal exit.
        await sleep(500);
        expect(states[states.length - 1]).assertEqual('playing');
      });
    });

    it('closingDuringPreparationPreventsLatePlayback', 0, async () => {
      await withSoundtrack(async (session: AnnualSoundtrackSession, song: SongItem, states: string[]) => {
        session.show([song]);
        expect(states.join(',')).assertEqual('preparing');
        // withSoundtrack closes in finally, before the scheduled clip starts.
      });
    });

    it('interruptCancelsPendingPlaybackAndRejectsLateShow', 0, async () => {
      await withSoundtrack(async (session: AnnualSoundtrackSession, song: SongItem, states: string[]) => {
        session.show([song]);
        AnnualSoundtrackSession.interrupt();
        session.show([song]);
        await sleep(800);
        expect(states.join(',')).assertEqual('preparing,interrupted');
      });
    });

    it('interruptStopsPlayingWavWithoutRestart', 0, async () => {
      await withSoundtrack(async (session: AnnualSoundtrackSession, song: SongItem, states: string[]) => {
        session.show([song]);
        await waitFor(states, 'playing');
        const at = states.length;
        AnnualSoundtrackSession.interrupt();
        await sleep(800);
        expect(states.slice(at).join(',')).assertEqual('interrupted');
      });
    });

    it('emptyChapterIsSilentAndShortWavEndsNaturally', 0, async () => {
      await withSoundtrack(async (session: AnnualSoundtrackSession, song: SongItem, states: string[]) => {
        session.show([]);
        await waitFor(states, 'silent');
        states.length = 0;
        session.show([song]);
        await waitFor(states, 'playing');
        await waitFor(states, 'ended');
        expect(states.join(',')).assertEqual('preparing,playing,ended');
      });
    });

    it('posterPngDecodesToNonBlankAnnualReport', 0, async () => {
      const song = new SongItem(102, '星河', '夜航', '年度测试');
      const key = stableKeyOf(song);
      const index = new Map<string, SongItem>();
      index.set(key, song);
      const root = new StatsRoot();
      const row = new DailyTrackStats();
      row.playCount = 12;
      row.listenMs = 2160000;
      root.daily['2025-06-01'] = {};
      root.daily['2025-06-01'][key] = row;
      const report = buildAnnualReport(root, index, 2025, new Date(2026, 0, 1));
      if (report === null) {
        throw new Error('Expected annual report from in-memory daily fixture');
      }
      expect(report.topTracks[0].title).assertEqual(song.name);
      const png = await renderAnnualPoster(report);
      expect(new Uint8Array(png, 0, 8).join(',')).assertEqual('137,80,78,71,13,10,26,10');
      const source = image.createImageSource(png);
      try {
        const pixels = await source.createPixelMap({ desiredPixelFormat: image.PixelMapFormat.RGBA_8888 });
        try {
          const info = await pixels.getImageInfo();
          expect(info.size.width).assertEqual(1080);
          expect(info.size.height).assertEqual(1920);
          // Sample the first ranked title, not the decorative gradient or logo.
          const area: image.PositionArea = {
            pixels: new ArrayBuffer(450 * 55 * 4), offset: 0, stride: 450 * 4,
            region: { x: 148, y: 860, size: { width: 450, height: 55 } }
          };
          await pixels.readPixels(area);
          const bgra = new Uint8Array(area.pixels);
          let ink = 0;
          let paper = 0;
          for (let i = 0; i < bgra.length; i += 4) {
            const sum = bgra[i] + bgra[i + 1] + bgra[i + 2];
            if (bgra[i + 3] > 128 && sum < 250) {
              ink++;
            } else if (bgra[i + 3] > 128 && sum > 550) {
              paper++;
            }
          }
          expect(ink > 20 && paper > 1000).assertTrue();
        } finally {
          await pixels.release();
        }
      } finally {
        await source.release();
      }
    });
  });

  describe('ActsAnnualMotionTest', () => {
    it('samplesDistinctCoversWithoutPublishingThePlayerSeed', 0, async () => {
      const previous = AppStorage.get<string>('player.coverSeedHex');
      const red = await annualCoverSeed(await sampleSleeve(0));
      const blue = await annualCoverSeed(await sampleSleeve(4));
      expect(red !== null && blue !== null && red !== blue).assertTrue();
      expect(await annualCoverSeed('data:image/png;base64,AA==') === null).assertTrue();
      expect(previous === AppStorage.get<string>('player.coverSeedHex')).assertTrue();
    });

    it('restoresAfterCancelledDragThenSwipesForwardAndBack', 0, async () => {
      const driver = Driver.create();
      const click = async (id: string): Promise<void> => {
        const node = await driver.waitForComponent(ON.id(id), 5000);
        await node.click();
        await sleep(700);
      };
      AppStorage.setOrCreate('test.annual.artwork', true);
      AppStorage.setOrCreate('test.annual', true);
      try {
        await click('annual.fixture');
        await click('annual.sound');
        await click('annual.open');
        await driver.assertComponentExist(ON.text('2 / 10'));
        const area = await (await driver.findComponent(ON.id('annual.swiper'))).getBounds();
        const x = Math.round((area.left + area.right) / 2);
        const start = Math.round(area.top + (area.bottom - area.top) * 0.78);
        const end = Math.round(area.top + (area.bottom - area.top) * 0.19);
        await driver.swipe(x, start, x, start - Math.round((start - end) * 0.12), 280);
        await sleep(650);
        await driver.assertComponentExist(ON.text('2 / 10'));
        await driver.swipe(x, start, x, end, 1300);
        await sleep(650);
        await driver.assertComponentExist(ON.text('3 / 10'));
        await driver.swipe(x, end, x, start, 1700);
        await sleep(650);
        await driver.assertComponentExist(ON.text('2 / 10'));
        // Consecutive gestures must not leave a stale target or a fractional page on screen.
        await driver.swipe(x, start, x, end, 4600);
        await driver.swipe(x, start, x, end, 4600);
        await sleep(850);
        await driver.assertComponentExist(ON.text('4 / 10'));
        await driver.assertComponentExist(ON.id('annual.season.0'));
        await click('annual.exit');
        await driver.assertComponentExist(ON.id('annual.fixture'));
      } finally {
        AppStorage.setOrCreate('test.annual', false);
        AppStorage.setOrCreate('test.annual.artwork', false);
      }
    });
  });

  describe('ActsAnnualStoryTest', () => {
    it('navigatesEmptyAndFinalYearsWithoutChangingUserStats', 0, async () => {
      const before = await snapshot();
      const driver = Driver.create();
      const click = async (id: string): Promise<void> => {
        const button = await driver.waitForComponent(ON.id(id), 4000);
        if (!button) {
          throw new Error(`Missing report control: ${id}`);
        }
        await button.click();
        await sleep(600);
      };
      AppStorage.setOrCreate('test.annual', true);
      try {
        await click('annual.fixture');
        expect(AppStorage.get<boolean>('ui.annualVisible') === true).assertTrue();
        const art = await driver.waitForComponent(ON.id('annual.art.cover'), 4000);
        expect(!!art).assertTrue();
        await click('annual.year.2026');
        await driver.assertComponentExist(ON.text('2026 年还没有听歌记录'));
        await click('annual.year.2025');
        await click('annual.sound');
        await click('annual.open');
        for (let page = 2; page < 10; page++) {
          await driver.assertComponentExist(ON.text(`${page} / 10`));
          if (page === 4) {
            await click('annual.season.0');
            await driver.assertComponentExist(ON.text('5 月听得最久的歌，是《海风信笺》。'));
            await click('annual.season.3');
            await driver.assertComponentExist(ON.text('1 月听得最久的歌，是《落日列车》。'));
            await click('annual.season.2');
            await driver.assertComponentExist(ON.text('10 月听得最久的歌，是《十月放映室》。'));
          } else if (page === 5) {
            await click('annual.month.4');
            await driver.assertComponentExist(ON.text('听得最久：《散步到银河》'));
          } else if (page === 9) {
            await driver.assertComponentExist(ON.text('长跑'));
          }
          await click('annual.next');
        }
        await driver.assertComponentExist(ON.text('10 / 10'));
        const save = await driver.waitForComponent(ON.id('annual.save'), 4000);
        expect(!!save).assertTrue();
        const replay = await driver.findComponent(ON.id('annual.replay'));
        expect(await replay.isEnabled()).assertFalse();
        // Explicit opt-in for a manual SaveButton / system permission smoke, never auto-authorize.
        const args = abilityDelegatorRegistry.getArguments().parameters;
        if (args['-s annualGallery'] === '1' || args['annualGallery'] === '1') {
          const saved = await driver.waitForComponent(ON.text('已保存到图库'), 90000);
          expect(!!saved).assertTrue();
        }
        await click('annual.exit');
        expect(AppStorage.get<boolean>('ui.annualVisible') === false).assertTrue();
        await driver.assertComponentExist(ON.id('annual.fixture'));
        expect(JSON.stringify(await snapshot()) === JSON.stringify(before)).assertTrue();
      } finally {
        AppStorage.setOrCreate('test.annual', false);
      }
    });
  });
}
