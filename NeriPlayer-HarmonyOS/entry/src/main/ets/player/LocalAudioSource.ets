// SPDX-License-Identifier: GPL-3.0

import { fileIo } from '@kit.CoreFileKit';
import { LocalDirectoryScanner } from '../data/LocalDirectoryScanner';
import { SettingsRepository } from '../data/SettingsRepository';
import { DownloadStorage } from '../download/DownloadStorage';
import { MusicPlatform } from '../model/MusicPlatform';
import { stableKeyOf } from '../model/SongIdentity';
import { SongItem } from '../model/SongItem';

export interface LocalAudioSource {
  file: fileIo.File;
  length: number;
  catalogKey: string;
}

/** Each successful open transfers an independent read-only file to the caller. */
export function openAudioFile(uri: string, catalogKey: string = '', strict: boolean = true): LocalAudioSource | null {
  const path = DownloadStorage.resolveFilePath(uri);
  if (path.length === 0 || (strict && (!path.startsWith('/') || !DownloadStorage.hasPlausibleAudioHeader(path)))) {
    return null;
  }
  let file: fileIo.File | null = null;
  try {
    file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    const length = fileIo.statSync(file.fd).size;
    if (length > 0) {
      return { file: file, length: length, catalogKey: catalogKey };
    }
  } catch (error) {
    // Unreadable catalog entries fall through to the ordinary network resolver.
  }
  if (file !== null) {
    closeAudioFile(file);
  }
  return null;
}

export function closeAudioFile(file: fileIo.File): void {
  try {
    fileIo.closeSync(file);
  } catch (error) {
    // Never surface the user's path or prevent subsequent cache cleanup.
  }
}

function openLocalCandidates(song: SongItem, strict: boolean): LocalAudioSource | null {
  const local = openAudioFile(song.localFilePath, '', strict);
  if (local !== null || song.mediaUri === song.localFilePath) {
    return local;
  }
  return openAudioFile(song.mediaUri, '', strict);
}

export async function openLocalAudioSource(song: SongItem, strict: boolean = true): Promise<LocalAudioSource | null> {
  if (song.platform !== MusicPlatform.LOCAL) {
    const entry = await DownloadStorage.findCatalogEntry(song);
    return entry === null ? null : openAudioFile(entry.audioPath, stableKeyOf(song), strict);
  }
  const local = openLocalCandidates(song, strict);
  if (local !== null || (song.localFilePath.length === 0 && song.mediaUri.length === 0)) {
    return local;
  }
  const directory = SettingsRepository.getString(SettingsRepository.KEY_LOCAL_SCAN_DIRECTORY_URI, '');
  if (directory.length > 0 && await LocalDirectoryScanner.ensureReadPermission(directory)) {
    return openLocalCandidates(song, strict);
  }
  return null;
}
