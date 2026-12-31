// SPDX-License-Identifier: GPL-3.0

import { PlayerManager } from '../PlayerManager';
import { AnnualAvClip } from './AnnualAvClip';
import { AnnualSoundtrackCore } from './AnnualSoundtrackCore';

export class AnnualSoundtrackSession extends AnnualSoundtrackCore {
  constructor(onChange: (status: string) => void) {
    super(onChange, PlayerManager.annualTransport(() => new AnnualAvClip()));
  }

  static canReplay(): boolean {
    return PlayerManager.canReplayAnnual();
  }
}
