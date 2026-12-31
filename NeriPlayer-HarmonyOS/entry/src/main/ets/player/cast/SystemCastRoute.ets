// SPDX-License-Identifier: GPL-3.0

import { avSession } from '@kit.AVSessionKit';
import { Logger } from '../../app/Logger';
import { CastRouteEvents } from './CastTypes';
import { SystemCastPolicy } from './SystemCastPolicy';
import { SystemCastPort } from './SystemCastPort';

/** Exactly one subscription per active AVSession; ownership of delivered ports passes to the host. */
export class SystemCastRoute {
  private session: avSession.AVSession;
  private events: CastRouteEvents;
  private bound: boolean = false;
  private closed: boolean = false;
  private deviceId: string = '';
  private pendingId: string = '';
  private cancelledId: string = '';
  private generation: number = 0;
  private query: number = 0;
  private retry: number = -1;
  private stopping: boolean = false;
  ready: boolean = false;

  constructor(session: avSession.AVSession, events: CastRouteEvents) {
    this.session = session;
    this.events = events;
  }

  configure(events: CastRouteEvents): void {
    this.events = events;
    events.available(this.ready);
  }

  async bind(): Promise<void> {
    try {
      if (!canIUse('SystemCapability.Multimedia.AVSession.AVCast')) {
        this.events.available(false);
        return;
      }
      await this.session.setExtras({ requireAbilityList: ['url-cast'] });
      if (this.closed) {
        return;
      }
      this.session.on('outputDeviceChange', this.onChange);
      this.bound = true;
      this.ready = true;
      this.events.available(true);
      void this.refresh();
    } catch {
      if (!this.closed) {
        Logger.warn('System cast unavailable');
        this.events.available(false);
      }
    }
  }

  private onChange = (state: avSession.ConnectionState, output: avSession.OutputDeviceInfo): void => {
    if (this.closed) {
      return;
    }
    const devices = output?.devices;
    if (!devices || devices.length === 0) {
      void this.refresh();
      return;
    }
    const remote = devices.find((device: avSession.DeviceInfo) =>
      device.castCategory === avSession.AVCastCategory.CATEGORY_REMOTE);
    if (!remote) {
      // Local/BT transitions are not cast connects or remote disconnects.
      if ((this.deviceId || this.pendingId) && state === avSession.ConnectionState.STATE_CONNECTED) {
        void this.refresh();
      }
      return;
    }
    if (!remote.deviceId) {
      void this.refresh();
      return;
    }
    if (state === avSession.ConnectionState.STATE_DISCONNECTED) {
      if (remote.deviceId === this.deviceId || remote.deviceId === this.pendingId) {
        this.disconnect(remote.deviceId);
      } else if (!this.deviceId) {
        this.query++;
      }
      return;
    }
    if (!SystemCastPolicy.supports(remote.supportedProtocols)) {
      return;
    }
    this.query++;
    if (state === avSession.ConnectionState.STATE_CONNECTING) {
      if (this.stopping || remote.deviceId === this.deviceId || remote.deviceId === this.pendingId) {
        return;
      }
      this.cancelledId = '';
      this.pendingId = remote.deviceId;
      this.events.connecting(true);
    } else if (state === avSession.ConnectionState.STATE_CONNECTED) {
      void this.connect(remote);
    }
  };

  private async connect(device: avSession.DeviceInfo): Promise<void> {
    if (this.deviceId === device.deviceId || this.stopping || device.deviceId === this.cancelledId) {
      return;
    }
    if (!this.pendingId) {
      this.events.connecting(true);
    }
    this.pendingId = device.deviceId;
    this.deviceId = device.deviceId;
    const generation = ++this.generation;
    try {
      const controller = await this.session.getAVCastController();
      const port = new SystemCastPort(controller);
      if (generation !== this.generation || this.stopping) {
        await port.release();
        return;
      }
      this.pendingId = '';
      this.events.connecting(false);
      this.events.connected(SystemCastPolicy.text(device.deviceName), port);
    } catch {
      if (generation === this.generation && !this.stopping) {
        this.pendingId = '';
        this.events.connecting(false);
        this.events.failed();
      }
    }
  }

  private disconnect(id: string): void {
    this.query++;
    clearTimeout(this.retry);
    this.stopping = false;
    const pending = this.pendingId === id;
    if (pending) {
      this.pendingId = '';
      this.events.connecting(false);
    }
    if (this.deviceId === id) {
      this.generation++;
      this.deviceId = '';
      if (!pending) {
        this.events.disconnected();
      }
    }
  }

  async refresh(recheck: boolean = true): Promise<void> {
    if (!this.ready) {
      return;
    }
    const query = ++this.query;
    try {
      const output = await this.session.getOutputDevice();
      if (query !== this.query) {
        return;
      }
      const devices = output?.devices;
      if (!devices || devices.length === 0) {
        // An empty snapshot is not evidence that audio is back on this phone.
        if (recheck) {
          this.scheduleRefresh();
        }
        return;
      }
      const remote = devices.find((device: avSession.DeviceInfo) =>
        device.castCategory === avSession.AVCastCategory.CATEGORY_REMOTE);
      if (remote) {
        // getOutputDevice lists current outputs, not candidate devices. Never promote a pending connection.
        if (!this.pendingId && remote.deviceId && SystemCastPolicy.supports(remote.supportedProtocols)) {
          await this.connect(remote);
        }
      } else if (devices.some((device: avSession.DeviceInfo) =>
        device.castCategory === avSession.AVCastCategory.CATEGORY_LOCAL)) {
        if (this.pendingId && this.pendingId === this.cancelledId) {
          this.disconnect(this.pendingId);
        }
        if (this.deviceId) {
          this.disconnect(this.deviceId);
        }
      }
    } catch {
      if (query === this.query && recheck) {
        this.scheduleRefresh();
      }
    }
  }

  private scheduleRefresh(): void {
    clearTimeout(this.retry);
    this.retry = setTimeout((): void => { void this.refresh(false); }, 500);
  }

  async stop(): Promise<void> {
    if (!this.ready || this.stopping || (!this.pendingId && !this.deviceId)) {
      return;
    }
    if (this.pendingId) {
      // Invalidate a controller still being acquired. A late CONNECTED event for
      // the cancelled device must not silence local playback or reopen the port.
      this.cancelledId = this.pendingId;
      this.generation++;
    }
    this.stopping = true;
    const generation = this.generation;
    try {
      await this.session.stopCasting();
    } catch {
      // A racing disconnect can reject stopCasting. Check actual output in either case.
      Logger.warn('System cast stop request failed');
    }
    if (generation === this.generation) {
      await this.refresh();
    }
    if (generation === this.generation) {
      this.stopping = false;
      this.scheduleRefresh();
    }
  }

  release(): void {
    this.closed = true;
    this.ready = false;
    this.generation++;
    this.query++;
    clearTimeout(this.retry);
    if (this.bound) {
      try {
        this.session.off('outputDeviceChange', this.onChange);
      } catch {
        Logger.warn('System cast listener already detached');
      }
      this.bound = false;
    }
    this.events.available(false);
  }
}
