// SPDX-License-Identifier: GPL-3.0

import { AppPreferences } from './AppPreferences';
import { SchemaStore } from './schema/SchemaStore';
import { KeyedMutex } from '../util/KeyedMutex';
import { Logger } from '../app/Logger';
import {
  ShuffleTasteState,
  applyPlayed,
  applySkip,
  parseTasteState,
  pruneTasteState,
  serializeTasteState
} from '../player/queue/ShuffleTaste';

/**
 * Local-only persistence for enhanced shuffle taste weights under the
 * `shuffle_taste` preferences key.
 *
 * - Never synced (no AutoSyncScheduler / cross-device payload involvement).
 * - In-memory state is mutated synchronously on the main thread so planners
 *   can query peekState() synchronously.
 * - Writes are debounced and serialized through a KeyedMutex (reading old
 *   payload into .bak then writing the new value is not atomic otherwise).
 */
export class ShuffleTasteRepository {
  private static readonly KEY: string = 'shuffle_taste';
  private static readonly BAK_SUFFIX: string = '.bak';
  private static readonly DEBOUNCE_MS: number = 800;
  private static readonly WRITE_LOCK: KeyedMutex = new KeyedMutex();

  private static state: ShuffleTasteState = new ShuffleTasteState();
  private static loadPromise: Promise<void> | null = null;
  private static revision: number = 0;
  private static persistedRevision: number = 0;
  private static timer: number = -1;

  /** Loads once from preferences (with .bak fallback); safe to call repeatedly. */
  static load(): Promise<void> {
    if (ShuffleTasteRepository.loadPromise !== null) {
      return ShuffleTasteRepository.loadPromise;
    }
    const revBefore = ShuffleTasteRepository.revision;
    ShuffleTasteRepository.loadPromise = SchemaStore.load(
      ShuffleTasteRepository.KEY,
      new ShuffleTasteState(),
      (json: string): ShuffleTasteState | null => parseTasteState(json)
    ).then((loaded: ShuffleTasteState): void => {
      // Only replace memory when no local notePlayed/noteSkip raced the read.
      if (ShuffleTasteRepository.revision === revBefore) {
        ShuffleTasteRepository.state = loaded;
        ShuffleTasteRepository.persistedRevision = ShuffleTasteRepository.revision;
      } else {
        ShuffleTasteRepository.persistDebounced();
      }
    }).catch((error: Object): void => {
      Logger.warn(`ShuffleTasteRepository.load failed: ${(error as Error).message}`);
    });
    return ShuffleTasteRepository.loadPromise;
  }

  /** Synchronous read view for planners (empty table until load completes). */
  static peekState(): ShuffleTasteState {
    return ShuffleTasteRepository.state;
  }

  static notePlayed(key: string, now: number): void {
    applyPlayed(ShuffleTasteRepository.state, key, now);
    ShuffleTasteRepository.revision += 1;
    ShuffleTasteRepository.persistDebounced();
  }

  static noteSkip(key: string, now: number): void {
    applySkip(ShuffleTasteRepository.state, key, now);
    ShuffleTasteRepository.revision += 1;
    ShuffleTasteRepository.persistDebounced();
  }

  /** Clears both the primary key and .bak so cleared weights cannot resurrect. */
  static clear(): Promise<void> {
    ShuffleTasteRepository.cancelTimer();
    ShuffleTasteRepository.state = new ShuffleTasteState();
    ShuffleTasteRepository.revision += 1;
    return ShuffleTasteRepository.persistSnapshot(true).catch((error: Object) => {
      Logger.warn(`ShuffleTasteRepository.clear failed: ${(error as Error).message}`);
    });
  }

  /** Immediately flushes any pending taste changes (call on persistNow/background). */
  static flush(): void {
    ShuffleTasteRepository.cancelTimer();
    if (ShuffleTasteRepository.revision !== ShuffleTasteRepository.persistedRevision) {
      ShuffleTasteRepository.persistSnapshot(false).catch((error: Object) => {
        Logger.warn(`ShuffleTasteRepository.flush failed: ${(error as Error).message}`);
      });
    }
  }

  private static cancelTimer(): void {
    if (ShuffleTasteRepository.timer >= 0) {
      clearTimeout(ShuffleTasteRepository.timer);
      ShuffleTasteRepository.timer = -1;
    }
  }

  private static persistDebounced(): void {
    ShuffleTasteRepository.cancelTimer();
    ShuffleTasteRepository.timer = setTimeout(() => {
      ShuffleTasteRepository.timer = -1;
      ShuffleTasteRepository.persistSnapshot(false).catch((error: Object) => {
        Logger.warn(`ShuffleTasteRepository.save failed: ${(error as Error).message}`);
      });
    }, ShuffleTasteRepository.DEBOUNCE_MS);
  }

  private static persistSnapshot(clearBackup: boolean): Promise<void> {
    return ShuffleTasteRepository.WRITE_LOCK.run(
      ShuffleTasteRepository.KEY,
      async (): Promise<void> => {
        const pruned = pruneTasteState(ShuffleTasteRepository.state, Date.now());
        ShuffleTasteRepository.state = pruned;
        const json = serializeTasteState(pruned);
        const targetRev = ShuffleTasteRepository.revision;
        const key = ShuffleTasteRepository.KEY;
        const old = await AppPreferences.getString(key, '');
        if (clearBackup) {
          await AppPreferences.putString(key + ShuffleTasteRepository.BAK_SUFFIX, '');
        } else if (old.length > 0 && old !== json) {
          await AppPreferences.putString(key + ShuffleTasteRepository.BAK_SUFFIX, old);
        }
        await AppPreferences.putString(key, json);
        ShuffleTasteRepository.persistedRevision = targetRev;
      }
    );
  }
}
