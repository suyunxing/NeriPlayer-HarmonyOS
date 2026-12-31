// SPDX-License-Identifier: GPL-3.0

import { fileIo, statfs } from '@kit.CoreFileKit';
import { Logger } from '../../app/Logger';
import { buildBiliCookieHeader } from '../../data/auth/BiliAuth';
import { BiliCookieRepository } from '../../data/auth/BiliCookieRepository';
import { MusicPlatform } from '../../model/MusicPlatform';
import { SongItem } from '../../model/SongItem';
import {
  HttpStreamDownloader, StreamDownloadHeaders, StrictStreamError, StrictStreamFailure
} from '../../network/HttpStreamDownloader';
import { streamHeadersFor } from '../../network/StreamHeaders';
import { StreamResolver } from '../../network/StreamResolver';
import { closeAudioFile, LocalAudioSource, openAudioFile, openLocalAudioSource } from '../LocalAudioSource';
import { retrySongUrlResolution } from '../SongUrlResolutionRetry';
import { CastBody, CastReason, CastRoute, castRoute, CastSourceError, CastStage } from './CastSourcePolicy';

export interface CastResource {
  uri: string;
  fd: number;
  length: number;
  close(): void;
}

function removeTemporary(path: string): void {
  if (path.length === 0) {
    return;
  }
  try {
    fileIo.unlinkSync(path);
  } catch (error) {
    // The OS may already have evicted this file. Cold start retries leftovers.
  }
}

class AudioResource implements CastResource {
  uri: string;
  fd: number;
  length: number;
  private local: LocalAudioSource | null;
  private temporary: string;

  constructor(uri: string, local: LocalAudioSource | null = null, temporary: string = '') {
    this.uri = uri;
    this.local = local;
    this.temporary = temporary;
    this.fd = local === null ? -1 : local.file.fd;
    this.length = local === null ? 0 : local.length;
  }

  close(): void {
    if (this.local !== null) {
      closeAudioFile(this.local.file);
      this.local = null;
      this.fd = -1;
      removeTemporary(this.temporary);
    }
  }
}

/** One pending resolution. The consumer owns completed resources until the sink releases them. */
export class CastSource {
  private static serial: number = 0;
  private directory: string;
  private generation: number = 0;
  private abort: (() => void) | null = null;

  constructor(cacheDir: string) {
    this.directory = cacheDir.startsWith('/') ? `${cacheDir}/cast-audio` : '';
  }

  /** Cold start only. Never follow a catalog path or recursively clear shared cache. */
  sweep(): void {
    if (this.directory.length === 0) {
      return;
    }
    try {
      for (const name of fileIo.listFileSync(this.directory)) {
        if (/^track-\d+-\d+\.part$/.test(name)) {
          removeTemporary(`${this.directory}/${name}`);
        }
      }
    } catch (error) {
      // No cache directory on first launch.
    }
  }

  cancel(): void {
    this.generation++;
    const abort = this.abort;
    this.abort = null;
    if (abort !== null) {
      abort();
    }
  }

  private check(generation: number): void {
    if (generation !== this.generation) {
      throw new Error('cast cancelled');
    }
  }

  async resolve(song: SongItem, currentUrl: string, progress: (percent: number) => void): Promise<CastResource> {
    this.cancel();
    const generation = this.generation;
    let stage = CastStage.LOCAL;
    try {
      const local = await openLocalAudioSource(song);
      if (local !== null) {
        if (generation !== this.generation) {
          closeAudioFile(local.file);
          throw new Error('cast cancelled');
        }
        return new AudioResource('', local);
      }
      this.check(generation);
      if (song.platform === MusicPlatform.LOCAL) {
        throw new CastSourceError(CastStage.LOCAL, CastReason.UNAVAILABLE);
      }
      stage = CastStage.RESOLVE;
      let url = currentUrl;
      let route = castRoute(url, Date.now(), true);
      if (route === CastRoute.REJECT) {
        // The fallback resolver writes streamUrl. Do not mutate the live queue or
        // let a persisted, expired link short-circuit fresh platform resolution.
        const copy = SongItem.fromJson(song.toJson());
        StreamResolver.invalidateResolvedUrl(copy);
        url = await retrySongUrlResolution<string>((): Promise<string> => {
          this.check(generation);
          copy.streamUrl = '';
          return StreamResolver.resolveWithNeteaseAutoFallback(copy);
        }, (candidate: string): boolean => candidate.length === 0 && generation === this.generation);
        this.check(generation);
        route = castRoute(url, Date.now(), false);
      }
      if (route === CastRoute.DIRECT) {
        return new AudioResource(url);
      }
      if (route !== CastRoute.CACHE) {
        throw new CastSourceError(CastStage.RESOLVE, url.length === 0 ? CastReason.UNAVAILABLE : CastReason.UNSUPPORTED);
      }
      if (this.directory.length === 0) {
        throw new CastSourceError(CastStage.STORAGE, CastReason.UNAVAILABLE);
      }
      stage = CastStage.REQUEST;
      const resource = await this.cache(url, progress, generation);
      if (generation !== this.generation) {
        resource.close();
        throw new Error('cast cancelled');
      }
      return resource;
    } catch (error) {
      this.check(generation);
      const failure = CastSourceError.from(error as Error, stage,
        stage === CastStage.REQUEST ? CastReason.TRANSPORT : CastReason.UNAVAILABLE);
      Logger.warn(failure.diagnostic());
      throw failure;
    } finally {
      if (generation === this.generation) {
        this.abort = null;
      }
    }
  }

  private async cache(url: string, progress: (percent: number) => void, generation: number): Promise<CastResource> {
    const cookie = BiliCookieRepository.isLoggedIn() ? buildBiliCookieHeader(BiliCookieRepository.getCookies()) : '';
    const headers = streamHeadersFor(url, cookie);
    headers['Accept-Encoding'] = 'identity';
    const path = `${this.directory}/track-${Date.now()}-${++CastSource.serial}.part`;
    let free: number;
    let writer: fileIo.File;
    try {
      if (!fileIo.accessSync(this.directory)) {
        fileIo.mkdirSync(this.directory, true);
      }
      free = await statfs.getFreeSize(this.directory);
      this.check(generation);
      writer = fileIo.openSync(path, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    } catch (error) {
      removeTemporary(path);
      throw CastSourceError.from(error as Error, CastStage.STORAGE, CastReason.UNAVAILABLE);
    }
    const body = new CastBody();
    let last = -1;
    try {
      let code = 0;
      try {
        code = await HttpStreamDownloader.download(url, -1, '', {
          onHeaders: (metadata: StreamDownloadHeaders): void => {
            if (!body.headers(metadata.contentType, metadata.contentLength, metadata.contentRange, free)) {
              throw new Error('invalid cast response');
            }
          },
          onData: (chunk: ArrayBuffer): boolean => {
            if (generation !== this.generation || !body.accept(chunk.byteLength)) {
              return false;
            }
            try {
              if (fileIo.writeSync(writer.fd, chunk) !== chunk.byteLength) {
                body.failure = new CastSourceError(CastStage.STORAGE, CastReason.WRITE);
                return false;
              }
            } catch (error) {
              body.failure = CastSourceError.from(error as Error, CastStage.STORAGE, CastReason.WRITE);
              return false;
            }
            try {
              const value = body.percent();
              if (last !== value) {
                last = value;
                progress(value);
              }
              return true;
            } catch (error) {
              body.failure = new CastSourceError(CastStage.REQUEST, CastReason.INTERRUPTED);
              return false;
            }
          }
        }, 30000, headers, {
          deadlineMs: 120000,
          bindAbort: (abort: () => void): void => {
            this.abort = abort;
          }
        });
      } catch (error) {
        // Callback rejection is deliberately generic in the shared downloader.
        if (body.failure !== null) {
          throw body.failure;
        }
        if (error instanceof StrictStreamError) {
          if (error.kind === StrictStreamFailure.STATUS) {
            throw new CastSourceError(CastStage.RESPONSE, CastReason.STATUS, error.code);
          }
          if (error.kind === StrictStreamFailure.TIMEOUT) {
            throw new CastSourceError(CastStage.REQUEST, CastReason.TIMEOUT);
          }
        }
        throw CastSourceError.from(error as Error, CastStage.REQUEST, CastReason.TRANSPORT);
      } finally {
        closeAudioFile(writer);
      }
      this.check(generation);
      if (!body.complete(code, fileIo.statSync(path).size)) {
        throw body.failure ?? new CastSourceError(CastStage.RESPONSE, CastReason.SIZE);
      }
      const reader = openAudioFile(path);
      if (reader === null) {
        throw new CastSourceError(CastStage.RESPONSE, CastReason.AUDIO);
      }
      try {
        progress(100);
        this.check(generation);
        return new AudioResource('', reader, path);
      } catch (error) {
        closeAudioFile(reader.file);
        throw new CastSourceError(CastStage.REQUEST, CastReason.INTERRUPTED);
      }
    } catch (error) {
      removeTemporary(path);
      throw CastSourceError.from(error as Error, CastStage.STORAGE, CastReason.UNAVAILABLE);
    }
  }
}
