// SPDX-License-Identifier: GPL-3.0

import { avSession } from '@kit.AVSessionKit';
import { Logger } from '../../app/Logger';
import { CastRouteEvents } from './CastTypes';
import { SystemCastPolicy } from './SystemCastPolicy';
import { SystemCastPort } from './SystemCastPort';
import { SystemCastRouteState } from './SystemCastRouteState';

/** Exactly one subscription per active AVSession; ownership of delivered ports passes to the host. */
export class SystemCastRoute {
  private session: avSession.AVSession;
  private events: CastRouteEvents;
  private bound: boolean = false;
  private closed: boolean = false;
  private state: SystemCastRouteState = new SystemCastRouteState();
  private query: number = 0;
  private retry: number = -1;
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
      if (this.state.active() && state === avSession.ConnectionState.STATE_CONNECTED) {
        void this.refresh();
      }
      return;
    }
    if (!remote.deviceId) {
      void this.refresh();
      return;
    }
    if (state === avSession.ConnectionState.STATE_DISCONNECTED) {
      if (this.state.tracks(remote.deviceId)) {
        const pending = this.state.pending();
        const disconnected = this.state.disconnect(remote.deviceId, () => this.events.retire?.());
        // Retiring the old port alone must not discard an in-flight output confirmation.
        if (disconnected || pending !== this.state.pending() || !this.state.active()) {
          this.query++;
        }
        this.notifyLoss(pending, disconnected);
        if (this.state.needsRefresh()) {
          void this.refresh();
        }
      } else if (!this.state.active()) {
        this.query++;
      }
      return;
    }
    if (!SystemCastPolicy.supports(remote.supportedProtocols)) {
      return;
    }
    if (state === avSession.ConnectionState.STATE_CONNECTING) {
      if (this.state.connecting(remote.deviceId)) {
        this.query++;
        this.events.connecting(true);
      }
    } else if (state === avSession.ConnectionState.STATE_CONNECTED) {
      void this.connect(remote);
    }
  };

  private async connect(device: avSession.DeviceInfo, snapshot: boolean = false): Promise<void> {
    const pending = this.state.pending();
    const token = this.state.acquire(device.deviceId, snapshot);
    if (!token) {
      return;
    }
    this.query++;
    clearTimeout(this.retry);
    if (!pending) {
      this.events.connecting(true);
    }
    let controller: avSession.AVCastController;
    try {
      controller = await this.session.getAVCastController();
      if (!controller) {
        throw new Error('Cast controller unavailable');
      }
    } catch {
      if (this.state.settle(token)) {
        this.query++;
        this.events.connecting(false);
        this.events.failed();
      }
      return;
    }
    const port = new SystemCastPort(controller, device.supportedProtocols);
    if (!this.state.settle(token)) {
      await port.release();
      return;
    }
    this.query++;
    this.events.connecting(false);
    this.events.connected(SystemCastPolicy.text(device.deviceName), port);
  }

  private notifyLoss(wasPending: boolean, disconnected: boolean): void {
    if (!this.state.active()) {
      clearTimeout(this.retry);
    }
    if (wasPending && !this.state.pending()) {
      this.events.connecting(false);
    }
    if (disconnected) {
      this.events.disconnected();
      // The host resets its phase to local on disconnect, even mid-handoff.
      if (this.state.pending()) {
        this.events.connecting(true);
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
        if (remote.deviceId && SystemCastPolicy.supports(remote.supportedProtocols)) {
          await this.connect(remote, true);
        }
      } else if (devices.some((device: avSession.DeviceInfo) =>
        device.castCategory === avSession.AVCastCategory.CATEGORY_LOCAL)) {
        const pending = this.state.pending();
        this.notifyLoss(pending, this.state.local());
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
    if (!this.ready) {
      return;
    }
    const token = this.state.stop();
    if (!token) {
      return;
    }
    this.query++;
    try {
      await this.session.stopCasting();
    } catch {
      // A racing disconnect can reject stopCasting. Check actual output in either case.
      Logger.warn('System cast stop request failed');
    }
    if (this.state.stoppingAt(token)) {
      await this.refresh();
    }
    if (this.state.finishStop(token)) {
      this.scheduleRefresh();
    }
  }

  release(): void {
    this.closed = true;
    this.ready = false;
    this.state.release();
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
