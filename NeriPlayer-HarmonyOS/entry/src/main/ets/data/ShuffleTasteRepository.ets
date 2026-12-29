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

/** A taste mutation recorded while the initial load is still in flight. */
class PendingTasteOp {
  skip: boolean;
  key: string;
  now: number;

  constructor(skip: boolean, key: string, now: number) {
    this.skip = skip;
    this.key = key;
    this.now = now;
  }
}

/**
 * Local-only persistence for enhanced shuffle taste weights under the
 * `shuffle_taste` preferences key.
 *
 * - Never synced (no AutoSyncScheduler / cross-device payload involvement).
 * - In-memory state is mutated synchronously on the main thread so planners
 *   can query peekState() synchronously.
 * - Writes are debounced and serialized through a KeyedMutex (reading old
 *   payload into .bak then writing the new value is not atomic otherwise).
 * - The initial load (including SchemaStore's .bak recovery writeback) runs
 *   under the same lock so a clear() can never be undone by an older load.
 * - Mutations made while the load is in flight are buffered and replayed on
 *   top of the loaded snapshot instead of overwriting saved history.
 */
export class ShuffleTasteRepository {
  private static readonly KEY: string = 'shuffle_taste';
  private static readonly BAK_SUFFIX: string = '.bak';
  private static readonly DEBOUNCE_MS: number = 800;
  private static readonly WRITE_LOCK: KeyedMutex = new KeyedMutex();

  private static state: ShuffleTasteState = new ShuffleTasteState();
  private static loadPromise: Promise<void> | null = null;
  private static loadCompleted: boolean = false;
  private static revision: number = 0;
  private static persistedRevision: number = 0;
  private static clearGeneration: number = 0;
  // True from clear() until both the empty backup and the new primary payload
  // are confirmed written, so a retried save never copies an old primary back
  // into the backup after the backup was already cleared.
  private static clearBackupPending: boolean = false;
  private static pendingOps: PendingTasteOp[] = [];
  private static timer: number = -1;

  /** Loads once from preferences (with .bak fallback); safe to call repeatedly. */
  static load(): Promise<void> {
    if (ShuffleTasteRepository.loadPromise !== null) {
      return ShuffleTasteRepository.loadPromise;
    }
    const clearGenAtStart = ShuffleTasteRepository.clearGeneration;
    // Serialize the load (including SchemaStore's recovery writeback) with
    // persistSnapshot/clear so an older load cannot rewrite cleared data.
    ShuffleTasteRepository.loadPromise = ShuffleTasteRepository.WRITE_LOCK.run(
      ShuffleTasteRepository.KEY,
      async (): Promise<ShuffleTasteState> => {
        return SchemaStore.load(
          ShuffleTasteRepository.KEY,
          new ShuffleTasteState(),
          (json: string): ShuffleTasteState | null => parseTasteState(json)
        );
      }
    ).then((loaded: ShuffleTasteState): void => {
      ShuffleTasteRepository.finishLoad(loaded, clearGenAtStart);
    }).catch((error: Object): void => {
      ShuffleTasteRepository.loadCompleted = true;
      ShuffleTasteRepository.pendingOps = [];
      Logger.warn(`ShuffleTasteRepository.load failed: ${(error as Error).message}`);
    });
    return ShuffleTasteRepository.loadPromise;
  }

  private static finishLoad(loaded: ShuffleTasteState, clearGenAtStart: number): void {
    ShuffleTasteRepository.loadCompleted = true;
    const pending = ShuffleTasteRepository.pendingOps;
    ShuffleTasteRepository.pendingOps = [];
    if (ShuffleTasteRepository.clearGeneration !== clearGenAtStart) {
      // clear() ran while the load was in flight: keep the cleared memory state
      // (post-clear records were applied to it directly) and never adopt the
      // stale snapshot; a later flush/persist writes only the post-clear data.
      if (pending.length > 0) {
        ShuffleTasteRepository.persistDebounced();
      }
      return;
    }
    // Replay records made during the load on top of the loaded snapshot so
    // neither the saved history nor the new records are lost.
    ShuffleTasteRepository.state = loaded;
    for (const op of pending) {
      if (op.skip) {
        applySkip(ShuffleTasteRepository.state, op.key, op.now);
      } else {
        applyPlayed(ShuffleTasteRepository.state, op.key, op.now);
      }
    }
    if (pending.length > 0) {
      ShuffleTasteRepository.persistDebounced();
    }
  }

  /** Synchronous read view for planners (empty table until load completes). */
  static peekState(): ShuffleTasteState {
    return ShuffleTasteRepository.state;
  }

  static notePlayed(key: string, now: number): void {
    applyPlayed(ShuffleTasteRepository.state, key, now);
    ShuffleTasteRepository.revision += 1;
    if (!ShuffleTasteRepository.loadCompleted) {
      ShuffleTasteRepository.pendingOps.push(new PendingTasteOp(false, key, now));
    }
    ShuffleTasteRepository.persistDebounced();
  }

  static noteSkip(key: string, now: number): void {
    applySkip(ShuffleTasteRepository.state, key, now);
    ShuffleTasteRepository.revision += 1;
    if (!ShuffleTasteRepository.loadCompleted) {
      ShuffleTasteRepository.pendingOps.push(new PendingTasteOp(true, key, now));
    }
    ShuffleTasteRepository.persistDebounced();
  }

  /**
   * Clears memory and both preference keys. Resolves true only when the empty
   * snapshot was confirmed written; on failure the cleared memory state stays
   * dirty so a later flush() retries.
   */
  static clear(): Promise<boolean> {
    ShuffleTasteRepository.cancelTimer();
    ShuffleTasteRepository.state = new ShuffleTasteState();
    ShuffleTasteRepository.revision += 1;
    ShuffleTasteRepository.clearGeneration += 1;
    ShuffleTasteRepository.clearBackupPending = true;
    ShuffleTasteRepository.pendingOps = [];
    return ShuffleTasteRepository.persistSnapshot(true).catch((error: Object): boolean => {
      Logger.warn(`ShuffleTasteRepository.clear failed: ${(error as Error).message}`);
      return false;
    });
  }

  /** Immediately flushes any pending taste changes (call on persistNow/background). */
  static flush(): void {
    ShuffleTasteRepository.cancelTimer();
    if (ShuffleTasteRepository.revision !== ShuffleTasteRepository.persistedRevision ||
      ShuffleTasteRepository.clearBackupPending) {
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

  /**
   * Writes the current snapshot under the per-key lock. Returns true only when
   * every preferences write was confirmed; on any failure persistedRevision is
   * left untouched so the next flush() retries the still-dirty state.
   */
  private static persistSnapshot(clearBackup: boolean): Promise<boolean> {
    return ShuffleTasteRepository.WRITE_LOCK.run(
      ShuffleTasteRepository.KEY,
      async (): Promise<boolean> => {
        const pruned = pruneTasteState(ShuffleTasteRepository.state, Date.now());
        ShuffleTasteRepository.state = pruned;
        const json = serializeTasteState(pruned);
        const targetRev = ShuffleTasteRepository.revision;
        const clearGen = ShuffleTasteRepository.clearGeneration;
        const key = ShuffleTasteRepository.KEY;
        const bakKey = key + ShuffleTasteRepository.BAK_SUFFIX;
        // A pending clear keeps clearing the backup on every retry: if the
        // primary write failed after the backup was cleared, flush() must not
        // copy the old primary back into the backup.
        const clearBackupNow = clearBackup || ShuffleTasteRepository.clearBackupPending;
        if (clearBackupNow) {
          if (!(await AppPreferences.putStringVerified(bakKey, ''))) {
            return false;
          }
        } else {
          const old = await AppPreferences.getString(key, '');
          if (old.length > 0 && old !== json) {
            if (!(await AppPreferences.putStringVerified(bakKey, old))) {
              return false;
            }
          }
        }
        if (!(await AppPreferences.putStringVerified(key, json))) {
          return false;
        }
        // A newer clear may have been queued while this snapshot was writing.
        if (clearBackupNow && clearGen === ShuffleTasteRepository.clearGeneration) {
          ShuffleTasteRepository.clearBackupPending = false;
        }
        ShuffleTasteRepository.persistedRevision = targetRev;
        return true;
      }
    );
  }
}
