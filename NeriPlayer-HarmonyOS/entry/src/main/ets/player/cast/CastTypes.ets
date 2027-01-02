// SPDX-License-Identifier: GPL-3.0

export interface CastRouteEvents {
  available: (value: boolean) => void;
  connecting: (active: boolean) => void;
  connected: (device: string, port: CastPort) => void;
  retire?: () => void;
  disconnected: () => void;
  failed: () => void;
}

export interface CastPort {
  readonly supportedProtocols?: number;
  listen(events: CastEvents): void;
  prepare(item: CastItem): Promise<void>;
  start(item: CastItem): Promise<void>;
  command(name: string, value?: number): Promise<void>;
  currentId(): Promise<string>;
  state(): Promise<CastState>;
  release(): Promise<void>;
}

export interface CastEvents {
  state: (value: CastState) => void;
  item: (id: string) => void;
  seekDone: (ms: number) => void;
  commands: (seek: boolean, speed: boolean) => void;
  next: (delta: number) => void;
  ended: () => void;
  error: () => void;
}

export interface CastState {
  playing?: boolean;
  position?: number;
  duration?: number;
  speed?: number;
}

export interface CastItem {
  id: string;
  title: string;
  artist: string;
  album: string;
  duration: number;
  position: number;
  lyric: string;
  uri: string;
  fd: number;
  length: number;
}
