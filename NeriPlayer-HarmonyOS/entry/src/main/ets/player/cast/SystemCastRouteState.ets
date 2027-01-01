// SPDX-License-Identifier: GPL-3.0

/** The system can switch outputs before the host receives the replacement port. */
export class SystemCastRouteState {
  private hostId: string = '';
  private outputId: string = '';
  private pendingId: string = '';
  private cancelledId: string = '';
  private acquiring: boolean = false;
  private awaitingDisconnect: boolean = false;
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

  private cancellingOutput(): boolean {
    // stopCasting() can settle before the cancelled CONNECTED output is gone.
    return this.awaitingDisconnect && this.outputId === this.cancelledId && this.pendingId === this.outputId;
  }

  private duplicateOutput(id: string): boolean {
    if (id !== this.outputId) {
      return false;
    }
    if (!this.pending()) {
      return id === this.hostId;
    }
    // A delivered port can be reselected, but a superseded acquisition cannot.
    return id === this.pendingId ? this.acquiring : id !== this.hostId;
  }

  connecting(id: string): boolean {
    if (this.stopping || this.cancellingOutput() || (id !== this.cancelledId &&
      (id === this.pendingId || this.duplicateOutput(id)))) {
      return false;
    }
    this.generation++;
    if (this.cancelledId === id) {
      this.cancelledId = '';
    }
    this.acquiring = false;
    this.pendingId = id;
    return true;
  }

  acquire(id: string, snapshot: boolean = false): number {
    if (this.stopping || this.cancellingOutput() || id === this.cancelledId ||
      (snapshot && this.pending()) || this.duplicateOutput(id)) {
      return 0;
    }
    this.acquiring = true;
    this.outputId = id;
    this.pendingId = id;
    return ++this.generation;
  }

  settle(token: number): boolean {
    if (token !== this.generation || !this.pending() || this.stopping) {
      return false;
    }
    // Both connected() and failed() make the host wait for a confirmed disconnect.
    this.awaitingDisconnect = true;
    this.hostId = this.outputId;
    this.pendingId = '';
    return true;
  }

  /** Retiring a superseded port is not confirmation that output is local. */
  disconnect(id: string, retire?: () => void): boolean {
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
    const notify = lostOutput && this.awaitingDisconnect;
    if (notify) {
      this.awaitingDisconnect = false;
      this.hostId = '';
    } else if (id === this.hostId && this.outputId !== '') {
      this.hostId = '';
      retire?.();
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
