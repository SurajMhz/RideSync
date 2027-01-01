// The shared clock. Phone clocks differ, so songs start by "room time" instead:
// the number of milliseconds since this server started.
// room_manager.ts and server.ts read the time with roomTimeMs().
// ClockSync is the phone's side of it. The app and web/room.js have their own copy.

import { performance } from "node:perf_hooks";

/** Every room on this process shares the same monotonic timeline. */
export function roomTimeMs(): number {
  return Math.floor(performance.now());
}

/** Use the lowest-latency round trip in a rolling window to estimate offset. */
export class ClockSync {
  private samples: { delay: number; offset: number }[] = [];
  private offset = 0;

  observe(clientSentAtMs: number, roomReceivedAtMs: number, clientReceivedAtMs: number): void {
    // delay is the whole trip, there and back. We guess that the server read its
    // clock halfway, so the difference between the clocks is server time minus
    // (send time + half the trip).
    const delay = clientReceivedAtMs - clientSentAtMs;
    if (![delay, roomReceivedAtMs, clientSentAtMs].every(Number.isFinite) || delay < 0) return;
    this.samples.push({ delay, offset: roomReceivedAtMs - clientSentAtMs - delay / 2 });
    if (this.samples.length > 8) this.samples.shift();
    this.offset = this.samples.reduce((a, b) => a.delay < b.delay ? a : b).offset;
  }

  toRoomTime(localMonotonicMs: number): number {
    return Math.round(localMonotonicMs + this.offset);
  }
}
