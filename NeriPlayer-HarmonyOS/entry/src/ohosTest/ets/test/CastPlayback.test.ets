// SPDX-License-Identifier: GPL-3.0

import { describe, it, expect } from '@ohos/hypium';
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { common } from '@kit.AbilityKit';
import { avSession } from '@kit.AVSessionKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { media } from '@kit.MediaKit';
import { MusicPlatform } from '../../../main/ets/model/MusicPlatform';
import { SongItem } from '../../../main/ets/model/SongItem';
import { NeteaseApi } from '../../../main/ets/network/NeteaseApi';
import { preferDlnaMp3 } from '../../../main/ets/player/cast/CastSourcePolicy';
import { AVSessionManager, SessionControlListener } from '../../../main/ets/player/AVSessionManager';
import { BackgroundTaskRunner } from '../../../main/ets/player/BackgroundTaskRunner';
import { CastSource } from '../../../main/ets/player/cast/CastSource';
import { CastPort, CastRouteEvents } from '../../../main/ets/player/cast/CastTypes';
import { openLocalAudioSource } from '../../../main/ets/player/LocalAudioSource';
import { RepeatMode } from '../../../main/ets/player/PlaybackConstants';
import { PlayerManager } from '../../../main/ets/player/PlayerManager';

// Never forward control-center commands to the user's playback queue.
class TestSessionListener implements SessionControlListener {
  onPlay(): void {}
  onPause(): void {}
  onStop(): void {}
  onNext(): void {}
  onPrevious(): void {}
  onSeek(_timeMs: number): void {}
  onSpeed(_speed: number): void {}
  onLoopMode(_mode: RepeatMode): void {}
  onToggleFavorite(_assetId: string): void {}
}

const BAD_FD = 13900008;
const DURATION_SECONDS = 20;
const SAMPLE_RATE = 16000;
const PCM_BYTES = SAMPLE_RATE * 2 * DURATION_SECONDS;

async function testContext(): Promise<common.UIAbilityContext> {
  const ability = await abilityDelegatorRegistry.getAbilityDelegator().getCurrentTopAbility();
  if (ability.context.abilityInfo.name !== 'TestAbility') {
    throw new Error('Cast tests require an isolated TestAbility');
  }
  return ability.context;
}

function writeFile(path: string, data: ArrayBuffer): void {
  const file = fileIo.openSync(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY);
  try {
    expect(fileIo.writeSync(file.fd, data)).assertEqual(data.byteLength);
  } finally {
    fileIo.closeSync(file);
  }
}

// A real mono PCM16 WAV, generated locally so no URL resolution or account is needed.
function localSong(root: string): SongItem {
  const data = new ArrayBuffer(44 + PCM_BYTES);
  const wav = new DataView(data);
  wav.setUint32(0, 0x52494646); // RIFF
  wav.setUint32(4, 36 + PCM_BYTES, true);
  wav.setUint32(8, 0x57415645); // WAVE
  wav.setUint32(12, 0x666D7420); // fmt
  wav.setUint32(16, 16, true);
  wav.setUint16(20, 1, true);
  wav.setUint16(22, 1, true);
  wav.setUint32(24, SAMPLE_RATE, true);
  wav.setUint32(28, SAMPLE_RATE * 2, true);
  wav.setUint16(32, 2, true);
  wav.setUint16(34, 16, true);
  wav.setUint32(36, 0x64617461); // data
  wav.setUint32(40, PCM_BYTES, true);
  const path = `${root}/user.wav`;
  writeFile(path, data);
  const song = new SongItem(41, 'Cast fixture', 'Test artist', 'Test album', 0, DURATION_SECONDS * 1000,
    '', path, MusicPlatform.LOCAL);
  song.localFilePath = path;
  return song;
}

function expectRiff(fd: number): void {
  const header = new ArrayBuffer(4);
  expect(fileIo.readSync(fd, header)).assertEqual(4);
  expect(new DataView(header).getUint32(0)).assertEqual(0x52494646);
}

function expectBadFd(operation: () => void): void {
  try {
    operation();
  } catch (error) {
    expect((error as BusinessError).code).assertEqual(BAD_FD);
    return;
  }
  throw new Error('Expected EBADF from CoreFileKit');
}

function unexpectedDownload(percent: number): void {
  throw new Error(`Local cast unexpectedly downloaded data: ${percent}%`);
}

async function waitFor(condition: () => boolean, description: string): Promise<void> {
  const deadline = Date.now() + 5000;
  while (!condition()) {
    if (Date.now() >= deadline) {
      throw new Error(`Timed out waiting for ${description}`);
    }
    await new Promise<void>((resolve) => setTimeout(resolve, 50));
  }
}

async function audioTask(context: common.UIAbilityContext): Promise<number | undefined> {
  const tasks = await backgroundTaskManager.getAllContinuousTasks(context, false);
  return tasks.find((task: backgroundTaskManager.ContinuousTaskInfo) =>
    task.abilityName === context.abilityInfo.name && task.backgroundModes.indexOf('audioPlayback') >= 0)?.continuousTaskId;
}

async function waitTask(context: common.UIAbilityContext, present: boolean): Promise<number | undefined> {
  const deadline = Date.now() + 10000;
  do {
    const id = await audioTask(context);
    if ((id !== undefined) === present) {
      return id;
    }
    await new Promise<void>((resolve) => setTimeout(resolve, 100));
  } while (Date.now() < deadline);
  throw new Error(`Timed out waiting for audioPlayback task presence=${present}`);
}

export default function castPlaybackTest(): void {
  describe('ActsCastPlaybackTest', () => {
    it('dlnaOnlyAcceptsSameTrackFullMp3WithoutNetwork', 0, () => {
      const dlna = avSession.ProtocolType.TYPE_DLNA;
      expect(preferDlnaMp3(dlna, 42, '', Date.now())).assertTrue();
      expect(preferDlnaMp3(dlna | avSession.ProtocolType.TYPE_CAST_PLUS_STREAM, 42, '', Date.now())).assertFalse();
      const url = 'https://m7.music.126.net/song.mp3';
      const full = `{"code":200,"data":[{"id":42,"url":"${url}","type":"mp3","freeTrialInfo":null}]}`;
      const trial = full.replace('null', '{"start":0,"end":30}');
      expect(NeteaseApi.parseLegacyUrl(full, 42, true)).assertEqual(url);
      expect(NeteaseApi.parseLegacyUrl(full, 43, true)).assertEqual('');
      expect(NeteaseApi.parseLegacyUrl(trial, 42, true)).assertEqual('');
      expect(NeteaseApi.parseLegacyUrl(full.replace('"mp3"', '"aac"'), 42, true)).assertEqual('');
      expect(NeteaseApi.parseLegacyUrl('{"code":200,"data":[{"id":42,"url":null}]}', 42, true)).assertEqual('');
      expect(NeteaseApi.parseLegacyUrl(trial, 42, false)).assertEqual(url);
    });

    it('castOwnsAnIndependentReadOnlyDescriptor', 0, async () => {
      const root = fileIo.mkdtempSync(`${(await testContext()).cacheDir}/cast-test-XXXXXX`);
      try {
        const song = localSong(root);
        const local = await openLocalAudioSource(song);
        if (local === null) {
          throw new Error('Local playback could not open WAV fixture');
        }
        try {
          const source = new CastSource(root);
          const cast = await source.resolve(song, `fd://${local.file.fd}`, unexpectedDownload);
          const fd = cast.fd;
          try {
            expect(cast.uri).assertEqual('');
            expect(fd !== local.file.fd).assertTrue();
            expect(cast.length).assertEqual(44 + PCM_BYTES);
            source.cancel(); // Completed resources belong to the sink, not the resolver.
            expectRiff(fd);
            expectBadFd(() => { fileIo.writeSync(fd, 'x'); });
            expect(fileIo.statSync(fd).size).assertEqual(local.length);
          } finally {
            cast.close();
          }
          expectBadFd(() => { fileIo.statSync(fd); });
          cast.close();
          expectRiff(local.file.fd); // Its cursor did not move with the cast read.
          expect(fileIo.statSync(song.localFilePath).size).assertEqual(local.length);
        } finally {
          fileIo.closeSync(local.file);
        }
      } finally {
        fileIo.rmdirSync(root);
      }
    });

    it('cancelRejectsPendingOpenAndAllowsTheNextResolve', 0, async () => {
      const root = fileIo.mkdtempSync(`${(await testContext()).cacheDir}/cast-test-XXXXXX`);
      try {
        const song = localSong(root);
        const source = new CastSource(root);
        const pending = source.resolve(song, '', unexpectedDownload);
        source.cancel();
        let failure = '';
        try {
          const unexpected = await pending;
          unexpected.close();
        } catch (error) {
          failure = (error as Error).message;
        }
        expect(failure).assertEqual('cast cancelled');
        const retry = await source.resolve(song, '', unexpectedDownload);
        try {
          expectRiff(retry.fd);
        } finally {
          retry.close();
        }
        expect(fileIo.statSync(song.localFilePath).size).assertEqual(44 + PCM_BYTES);
      } finally {
        fileIo.rmdirSync(root);
      }
    });

    it('coldSweepOnlyRemovesOwnedPartialFiles', 0, async () => {
      const root = fileIo.mkdtempSync(`${(await testContext()).cacheDir}/cast-test-XXXXXX`);
      try {
        const directory = `${root}/cast-audio`;
        fileIo.mkdirSync(directory);
        const partial = `track-${Date.now()}-1.part`;
        const stale = `${directory}/${partial}`;
        const outside = `${root}/${partial}`;
        const unrelated = `${directory}/track-user-1.part`;
        const song = localSong(directory);
        writeFile(stale, new ArrayBuffer(1));
        writeFile(outside, new ArrayBuffer(2));
        writeFile(unrelated, new ArrayBuffer(3));
        expect(fileIo.accessSync(stale)).assertTrue();
        new CastSource(root).sweep();
        expect(fileIo.accessSync(stale)).assertFalse();
        expect(fileIo.statSync(outside).size).assertEqual(2);
        expect(fileIo.statSync(unrelated).size).assertEqual(3);
        expect(fileIo.statSync(song.localFilePath).size).assertEqual(44 + PCM_BYTES);
      } finally {
        fileIo.rmdirSync(root);
      }
    });

    it('ownSessionPublishesLocalMetadataAndCastEligibilityWithoutReceiver', 0, async () => {
      const context = await testContext();
      // Do not initialize PlayerManager: restoreFromDisk can autoplay a real account's queue.
      let reported = false;
      let available = false;
      let unexpectedRoute = false;
      const releases: Promise<void>[] = [];
      const events: CastRouteEvents = {
        available: (value: boolean): void => { available = value; reported = true; },
        connecting: (active: boolean): void => { unexpectedRoute = unexpectedRoute || active; },
        connected: (_device: string, port: CastPort): void => {
          unexpectedRoute = true;
          releases.push(port.release());
        },
        disconnected: (): void => {},
        failed: (): void => { unexpectedRoute = true; }
      };
      try {
        AVSessionManager.configureCast(events);
        await AVSessionManager.init(context, new TestSessionListener());
        const session = await avSession.getAVSession(context);
        const controller = await session.getController();
        try {
          await waitFor(() => reported, 'system cast capability callback');
          const song = new SongItem(42, 'Session fixture', 'Test artist', 'Test album', 0, 20000,
            '', 'fixture.wav', MusicPlatform.LOCAL);
          AVSessionManager.allowCast(true);
          await AVSessionManager.updateMetadata(song, song.durationMs);
          const metadata = await controller.getAVMetadata();
          expect(metadata.assetId).assertEqual(AVSessionManager.assetIdOf(song));
          expect(metadata.title).assertEqual(song.name);
          expect(metadata.artist).assertEqual(song.artist);
          expect(metadata.album).assertEqual(song.album);
          expect(metadata.duration).assertEqual(song.durationMs);
          const protocols = avSession.ProtocolType.TYPE_CAST_PLUS_STREAM | avSession.ProtocolType.TYPE_DLNA;
          expect(metadata.filter).assertEqual(available ? protocols : 0);
          AVSessionManager.allowCast(false);
          await AVSessionManager.updateLyricLine('Test line', song);
          const disabled = await controller.getAVMetadata();
          expect(disabled.filter).assertEqual(0);
          expect(disabled.title).assertEqual(song.name);
          expect(disabled.duration).assertEqual(song.durationMs);
          const output = await controller.getOutputDevice();
          expect(output.devices.some((info: avSession.DeviceInfo) =>
            info.castCategory === avSession.AVCastCategory.CATEGORY_REMOTE)).assertFalse();
          expect(unexpectedRoute).assertFalse();
        } finally {
          await controller.destroy();
        }
      } finally {
        await AVSessionManager.release();
        await Promise.all(releases);
      }
    });

    it('inactiveCastCommandsPreserveLocalPlaybackAndTheAudioTask', 0, async () => {
      const context = await testContext();
      if (await audioTask(context) !== undefined || PlayerManager.isCasting()) {
        throw new Error('Expected idle TestAbility without an existing audio task or cast');
      }
      const root = fileIo.mkdtempSync(`${context.cacheDir}/cast-test-XXXXXX`);
      try {
        const song = localSong(root);
        const file = fileIo.openSync(song.localFilePath, fileIo.OpenMode.READ_ONLY);
        try {
          const player = await media.createAVPlayer();
          try {
            player.fdSrc = { fd: file.fd, offset: 0, length: fileIo.statSync(file.fd).size };
            await waitFor(() => player.state === 'initialized', 'AVPlayer initialization');
            await player.prepare();
            await player.play();
            await waitFor(() => player.state === 'playing' && player.currentTime > 0, 'local playback');
            BackgroundTaskRunner.init(context);
            BackgroundTaskRunner.start(context);
            try {
              const taskId = await waitTask(context, true);
              const cast = await new CastSource(root).resolve(song, `fd://${file.fd}`, unexpectedDownload);
              cast.close();
              expect(await PlayerManager.cancelCast()).assertTrue();
              expect(await PlayerManager.returnFromCast()).assertTrue();
              expect(PlayerManager.isCasting()).assertFalse();
              const position = player.currentTime;
              await waitFor(() => player.currentTime > position, 'continued local playback');
              expect(player.state).assertEqual('playing');
              expect(await audioTask(context)).assertEqual(taskId);
              await player.pause();
              await waitFor(() => player.state === 'paused', 'local pause');
            } finally {
              BackgroundTaskRunner.stop(context);
              await waitTask(context, false);
            }
          } finally {
            await player.release();
          }
        } finally {
          fileIo.closeSync(file);
        }
      } finally {
        fileIo.rmdirSync(root);
      }
    });
  });
}
