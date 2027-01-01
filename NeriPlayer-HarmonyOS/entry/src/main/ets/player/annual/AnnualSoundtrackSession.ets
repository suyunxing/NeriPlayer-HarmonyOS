// SPDX-License-Identifier: GPL-3.0

import { SongItem } from '../../model/SongItem';
import { PlayerManager } from '../PlayerManager';
import { AnnualAvClip } from './AnnualAvClip';
import { AnnualSoundtrackCore } from './AnnualSoundtrackCore';

export class AnnualSoundtrackSession extends AnnualSoundtrackCore {
  constructor(onChange: (status: string) => void) {
    super(onChange, PlayerManager.annualTransport(() => new AnnualAvClip()));
  }

  static async replayAfterRelease(songs: SongItem[], release: () => Promise<void>, current: () => boolean,
    failed: () => void): Promise<boolean> {
    const revision = AnnualSoundtrackCore.controlRevision();
    await release();
    if (revision !== AnnualSoundtrackCore.controlRevision() || !current() || !AnnualSoundtrackSession.canReplay()) {
      return false;
    }
    PlayerManager.playPlaylist(songs, 0).catch(failed);
    return true;
  }

  static canReplay(): boolean {
    return PlayerManager.canReplayAnnual();
  }
}
