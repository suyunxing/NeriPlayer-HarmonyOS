// SPDX-License-Identifier: GPL-3.0
// Ported from the Android upstream project NeriPlayer (github.com/cwuom/NeriPlayer).

/**
 * AppStorage keys shared between PlayerManager and the ArkUI components.
 */
export class PlaybackConstants {
  static readonly KEY_CURRENT_SONG: string = 'player.currentSong';
  static readonly KEY_STATUS: string = 'player.status';
  static readonly KEY_POSITION_MS: string = 'player.positionMs';
  static readonly KEY_DURATION_MS: string = 'player.durationMs';
  static readonly KEY_QUEUE_INDEX: string = 'player.queueIndex';
  static readonly KEY_REPEAT_MODE: string = 'player.repeatMode';
  static readonly KEY_SHUFFLE: string = 'player.shuffle';
  static readonly KEY_SPEED: string = 'player.speed';
  static readonly KEY_QUEUE_JSON: string = 'player.queueJson';
  static readonly KEY_FAVORITE: string = 'player.favorite';
  static readonly KEY_SLEEP_ACTIVE: string = 'player.sleepActive';
  static readonly KEY_SLEEP_REMAINING_MIN: string = 'player.sleepRemainingMin';
  static readonly KEY_LT_MUTE_SUPPRESSED: string = 'player.ltMuteSuppressed';
  static readonly CAST_AVAILABLE: string = 'player.castAvailable';
  static readonly CAST_PHASE: string = 'player.castPhase';
  static readonly CAST_DEVICE: string = 'player.castDevice';
  static readonly CAST_PROGRESS: string = 'player.castProgress';
  static readonly CAST_CAN_SEEK: string = 'player.castCanSeek';
  static readonly CAST_CAN_SPEED: string = 'player.castCanSpeed';
}

export enum PlaybackStatus {
  IDLE = 0,
  LOADING = 1,
  PLAYING = 2,
  PAUSED = 3,
  COMPLETED = 4,
  ERROR = 5
}

export enum RepeatMode {
  OFF = 0,
  ONE = 1,
  ALL = 2
}
