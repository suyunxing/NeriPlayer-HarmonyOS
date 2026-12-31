// SPDX-License-Identifier: GPL-3.0

/** The system can switch outputs before the host receives the replacement port. */
export class SystemCastRouteState {
  private hostId: string = '';
  private outputId: string = '';
  private pendingId: string = '';
  private cancelledId: string = '';
  private generation: number = 0;
  private stopping: boolean = false;

  active(): boolean {
    return this.outputId !== '' || this.pendingId !== '';
  }

  pending(): boolean {
    return this.pendingId !== '';
  }

  tracks(id: string): boolean {
    return id === this.hostId || id === this.outputId || id === this.pendingId;
  }

  needsRefresh(): boolean {
    // A third candidate can supersede an acquisition, then drop before delivery.
    return !this.pending() && this.outputId !== '' && this.outputId !== this.hostId;
  }

  connecting(id: string): boolean {
    if (this.stopping || id === this.hostId ||
      ((id === this.outputId || id === this.pendingId) && id !== this.cancelledId)) {
      return false;
    }
    this.generation++;
    if (this.cancelledId === id) {
      this.cancelledId = '';
      if (id === this.outputId) {
        this.outputId = this.hostId;
      }
    }
    this.pendingId = id;
    return true;
  }

  acquire(id: string, snapshot: boolean = false): number {
    if (this.stopping || id === this.cancelledId || id === this.hostId ||
      (snapshot && this.pending()) || (id === this.outputId && this.pending())) {
      return 0;
    }
    this.outputId = id;
    this.pendingId = id;
    return ++this.generation;
  }

  settle(token: number): boolean {
    if (token !== this.generation || !this.pending() || this.stopping) {
      return false;
    }
    // Both connected() and failed() make the host wait for a confirmed disconnect.
    this.hostId = this.outputId;
    this.pendingId = '';
    return true;
  }

  /** Only a delivered port (or a host waiting after failed()) needs notification. */
  disconnect(id: string): boolean {
    if (id === this.pendingId) {
      this.pendingId = '';
      if (!this.stopping) {
        this.generation++;
      }
    }
    const lostOutput = id === this.outputId;
    if (lostOutput) {
      this.outputId = '';
    }
    // Losing the new CONNECTED output also invalidates the previous host port.
    // Losing only a CONNECTING candidate does not.
    const notify = this.hostId !== '' && (id === this.hostId || lostOutput);
    if (notify) {
      this.hostId = '';
    }
    if (!this.active()) {
      this.stopping = false;
    }
    return notify;
  }

  local(): boolean {
    if (this.pending() && this.pendingId === this.cancelledId && this.pendingId !== this.outputId) {
      this.disconnect(this.pendingId);
    }
    return this.outputId !== '' && this.disconnect(this.outputId);
  }

  stop(): number {
    if (this.stopping || !this.active()) {
      return 0;
    }
    if (this.pending()) {
      this.cancelledId = this.pendingId;
    }
    this.stopping = true;
    return ++this.generation;
  }

  stoppingAt(token: number): boolean {
    return this.stopping && token === this.generation;
  }

  finishStop(token: number): boolean {
    if (!this.stoppingAt(token)) {
      return false;
    }
    this.stopping = false;
    return true;
  }

  release(): void {
    this.generation++;
    this.stopping = false;
  }
}
