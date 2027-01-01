// The browser's connection to the ride server (server/src/server.ts).
// app.js creates one RideRoom and calls create, join, command, leave and end.
// RideRoom tells app.js what happened through three functions: onState (the ride
// changed), onNotice (show a message) and onClose (the ride is over).
// The Android app does the same job in online_ride_transport.dart.

// The server sends short error codes. These are the sentences people see.
const notices = {
  invalid_invite: "That invite is invalid or expired. Ask the host for a new invite.",
  room_full: "This ride is full. Try again when a rider leaves.",
  room_closed: "This ride has ended.",
  invalid_resume: "Your place in the ride expired. Join again with an invite.",
  superseded: "Your rider has connected from another session.",
  forbidden: "Only the current host can do that.",
  stale_epoch: "The host changed. Check the ride and try again.",
  track_changed: "The song changed. Check the current song and try again.",
  track_not_ready: "Every connected rider needs a matching copy of that song.",
  empty_queue: "There are no songs in the ride.",
  queue_busy: "Pause playback and wait for the change to finish before removing another song.",
  server_busy: "The ride server is full. Try again in a few minutes.",
  not_connected: "Wait for the ride to reconnect before using the controls.",
  invalid_request: "The server could not accept that request. Check your invite or song list.",
};

function randomId(bytes) {
  const data = crypto.getRandomValues(new Uint8Array(bytes));
  return btoa(String.fromCharCode(...data)).replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "");
}

const localMs = () => Math.floor(performance.now());

function openSocket() {
  const protocol = location.protocol === "https:" ? "wss:" : "ws:";
  return new WebSocket(`${protocol}//${location.host}/`);
}

// A lost leave acknowledgement must never cause a fresh join. Release only
// the old proof, even if the UI has already started another ride.
function release(proof) {
  let socket;
  try {
    socket = openSocket();
  } catch {
    return;
  }
  const deadline = setTimeout(() => socket.close(), 4000);
  socket.onopen = () => socket.send(JSON.stringify({ type: "release_entry", ...proof }));
  socket.onmessage = () => socket.close();
  socket.onclose = () => clearTimeout(deadline);
}

// A name that starts with # is private: only code inside this class can use it.
export class RideRoom {
  #ride;
  #offset = 0;
  #onState;
  #onNotice;
  #onClose;

  constructor({ onState, onNotice, onClose }) {
    this.#onState = onState;
    this.#onNotice = onNotice;
    this.#onClose = onClose;
  }

  // The shared ride clock: this browser's clock + the difference to the server's.
  now() {
    return Math.round(performance.now() + this.#offset);
  }

  async create(queue) {
    const tracks = queue.map(({ id, sha256, title, artist, durationMs, fileSizeBytes }) =>
      ({ id, sha256, title, artist, durationMs, fileSizeBytes }));
    return this.#enter({ type: "create_room", mode: "online", queue: tracks });
  }

  async join(code) {
    const inviteCode = code.trim();
    if (!/^[a-zA-Z0-9_-]{1,96}$/.test(inviteCode)) throw new Error(notices.invalid_invite);
    return this.#enter({ type: "join_room", inviteCode });
  }

  #enter(entry) {
    if (this.#ride) throw new Error("Leave your current ride first.");
    const proof = { participantId: randomId(16), clientId: randomId(16), resumeToken: randomId(32) };
    this.#offset = 0;
    return new Promise((resolve, reject) => {
      const ride = this.#ride = {
        proof, entry, resolve, reject, inviteCode: entry.inviteCode,
        connected: false, hashes: [], requestId: 0, retries: 0,
      };
      window.addEventListener("pagehide", this.#pagehide);
      this.#connect(ride);
    });
  }

  #pagehide = (event) => {
    if (!event.persisted) this.leave();
  };

  // Opens the connection. The first message creates or joins a ride. After a lost
  // connection it is "resume_room", which asks for the old place back.
  #connect(ride) {
    if (this.#ride !== ride || ride.leaving) return;
    let socket;
    try {
      socket = ride.socket = openSocket();
    } catch {
      this.#finish(ride, "Cannot open the ride connection. Check the server address.");
      return;
    }
    ride.deadline = setTimeout(() => this.#lost(ride), 9000);
    socket.onopen = () => {
      if (ride.socket !== socket) return;
      const entry = ride.entry ?? {
        type: "resume_room", sessionId: ride.snapshot.sessionId, automatic: true,
      };
      const clientSentAtMs = localMs();
      const frame = JSON.stringify({ ...entry, ...ride.proof, clientSentAtMs });
      if (new TextEncoder().encode(frame).length > 128 * 1024) {
        this.#finish(ride, "The song list is too large. Try fewer songs.");
        return;
      }
      ride.sentAt = clientSentAtMs;
      socket.send(frame);
    };
    socket.onmessage = (event) => {
      if (ride.socket !== socket) return;
      const received = localMs();
      let message;
      try {
        message = JSON.parse(event.data);
      } catch {
        this.#lost(ride);
        return;
      }
      if (message) this.#receive(ride, message, received);
    };
    socket.onclose = ({ reason }) => {
      if (ride.socket !== socket) return;
      if (reason === "superseded" || reason === "room_closed") this.#finish(ride, notices[reason]);
      else if (reason === "left") this.#finish(ride, "You left the ride.");
      else this.#lost(ride);
    };
  }

  // Works out the difference between our clock and the server's from one question and
  // answer. server/src/clock_sync.ts explains the sum.
  #observe(ride, { clientSentAtMs, roomReceivedAtMs }, received) {
    const delay = received - clientSentAtMs;
    if (!Number.isSafeInteger(delay) || delay < 0 || !Number.isSafeInteger(roomReceivedAtMs)) return;
    ride.lastReply = received;
    // Use the least congested round trip in the same window as the mobile client.
    ride.samples.push({ delay, offset: roomReceivedAtMs - clientSentAtMs - delay / 2 });
    if (ride.samples.length > 8) ride.samples.shift();
    this.#offset = ride.samples.reduce((a, b) => a.delay < b.delay ? a : b).offset;
  }

  // Handles one message from the server, in this order: leaving, errors, the first
  // answer after connecting, then normal ride updates.
  #receive(ride, message, received) {
    const { type, code, snapshot, snapshotAtRoomMs, command } = message;
    const previous = ride.snapshot;
    const { participantId } = ride.proof;
    if (ride.leaving) {
      if (message.requestId === ride.leaving) {
        if (type === "request_ok") this.#finish(ride, "You left the ride.");
        else this.#lost(ride);
      }
      return;
    }
    if (type === "request_error") {
      const reason = notices[code] ?? "The request failed. Please try again.";
      if (!ride.connected || ["room_closed", "invalid_resume", "superseded"].includes(code)) {
        this.#finish(ride, reason);
      } else if (code === "not_connected") {
        this.#lost(ride);
      } else {
        if (message.requestId === ride.reportId) ride.lastReport = undefined;
        this.#onNotice(reason);
      }
      return;
    }
    if (!ride.connected) {
      if (type !== "room_entered" || message.clientSentAtMs !== ride.sentAt ||
          snapshot?.mode !== "online" || !snapshot.participantIds?.includes(participantId) ||
          (previous && snapshot.sessionId !== previous.sessionId)) {
        this.#lost(ride);
        return;
      }
      clearTimeout(ride.deadline);
      ride.samples = [];
      this.#observe(ride, message, received);
      ride.inviteCode = message.inviteCode ?? ride.inviteCode;
      ride.snapshot = snapshot;
      ride.anchorMs = snapshotAtRoomMs;
      ride.connected = true;
      ride.retries = 0;
      ride.entry = undefined;
      ride.lastReport = undefined;
      ride.resolve?.();
      ride.resolve = ride.reject = undefined;
      const probe = () => {
        this.#send(ride, { type: "clock_probe", clientSentAtMs: localMs() });
      };
      // Every 2 seconds: say "still here" and check the clock. No answer for 8 seconds
      // means the connection is dead, even if the browser has not noticed.
      ride.heartbeat = setInterval(() => {
        if (localMs() - ride.lastReply > 8000) return this.#lost(ride);
        this.#send(ride, { type: "heartbeat", participantId });
        probe();
      }, 2000);
      probe();
      this.#publish(ride);
      // onState can supply newer matches synchronously. A resume always
      // resets server readiness, even when our local library did not change.
      if (this.#ride === ride) this.report(ride.hashes);
      return;
    }
    switch (type) {
      case "clock_reply":
        this.#observe(ride, message, received);
        return;
      case "room_closed":
        if (message.sessionId === previous.sessionId) this.#finish(ride, notices.room_closed);
        return;
      case "participant_left":
        if (message.participantId === participantId) this.#lost(ride);
        return;
      case "room_snapshot":
        // Presence and host changes are followed by a full snapshot, so use
        // one consistent view of roles, participants and their ready indexes.
        if (snapshot.sessionId !== previous.sessionId || snapshot.epoch < previous.epoch ||
            snapshot.sequence < previous.sequence || snapshotAtRoomMs < ride.anchorMs) return;
        if (!snapshot.participantIds.includes(participantId)) return this.#lost(ride);
        ride.snapshot = snapshot;
        ride.anchorMs = snapshotAtRoomMs;
        break;
      case "command_accepted":
        if (command.sessionId !== previous.sessionId || command.epoch < previous.epoch ||
            command.sequence <= previous.sequence || !previous.participantIds.includes(command.actorId)) return;
        // Both seek and next can leave playback paused. Follow the server's
        // projected state at its deadline instead of inferring it from action.
        ride.snapshot = {
          ...previous, epoch: command.epoch, sequence: command.sequence,
          currentTrackId: command.trackId, positionMs: command.positionMs, isPlaying: command.isPlaying,
        };
        ride.anchorMs = command.executeAtRoomMs;
        break;
      default:
        return;
    }
    this.#publish(ride);
  }

  // Gives app.js the newest state, so it can redraw the page and move the music.
  #publish({ snapshot, anchorMs, proof, inviteCode, connected }) {
    this.#onState({ snapshot, anchorMs, participantId: proof.participantId, inviteCode, connected });
  }

  #send(ride, message) {
    if (ride.socket?.readyState === WebSocket.OPEN) ride.socket.send(JSON.stringify(message));
    else if (ride.connected) this.#lost(ride);
  }

  #request(type, fields) {
    const ride = this.#ride;
    if (!ride?.connected || ride.leaving) {
      this.#onNotice(notices.not_connected);
      return;
    }
    const requestId = String(++ride.requestId);
    this.#send(ride, { type, requestId, ...fields });
    return requestId;
  }

  // Tells the server which queued songs this browser has. Skips it if nothing changed.
  report(hashes) {
    const ride = this.#ride;
    if (!ride?.snapshot || ride.leaving) return;
    const queued = new Set(ride.snapshot.queue.map(track => track.sha256));
    ride.hashes = [...new Set(hashes)].filter(hash => queued.has(hash)).sort();
    const key = ride.hashes.join(",");
    if (!ride.connected || ride.lastReport === key) return;
    ride.lastReport = key;
    ride.reportId = this.#request("report_tracks", { hashes: ride.hashes });
  }

  // Asks for Play, Pause, Seek or Next. The music does not change yet. It changes when
  // the server accepts and sends "command_accepted" to everyone, including us.
  command(action, positionMs) {
    const ride = this.#ride;
    const state = ride?.snapshot;
    if (!state) return;
    this.#request("submit_command", {
      command: {
        action, sessionId: state.sessionId, actorId: ride.proof.participantId,
        epoch: state.epoch, trackId: state.currentTrackId,
        positionMs: action === "seek" ? Math.max(0, Math.round(positionMs)) : undefined,
      },
    });
  }

  remove(trackId) {
    const state = this.#ride?.snapshot;
    if (state) this.#request("remove_queue_track", { trackId, epoch: state.epoch, sequence: state.sequence });
  }

  end() {
    const state = this.#ride?.snapshot;
    if (state) this.#request("end_room", { epoch: state.epoch });
  }

  leave() {
    const ride = this.#ride;
    if (!ride || ride.leaving) return;
    ride.leaving = String(++ride.requestId);
    if (!ride.connected) return this.#lost(ride);
    clearInterval(ride.heartbeat);
    ride.deadline = setTimeout(() => this.#lost(ride), 2500);
    this.#send(ride, { type: "leave_room", requestId: ride.leaving });
  }

  #detach(ride) {
    clearInterval(ride.heartbeat);
    clearTimeout(ride.deadline);
    clearTimeout(ride.retry);
    const socket = ride.socket;
    ride.socket = undefined;
    if (socket) {
      socket.onopen = socket.onmessage = socket.onclose = null;
      socket.close();
    }
  }

  // The connection dropped. Try again after 0.5, 1, 2, 4 and then every 8 seconds.
  #lost(ride) {
    if (this.#ride !== ride) return;
    if (ride.leaving || !ride.snapshot) {
      this.#finish(ride, ride.leaving ? "You left the ride." : "Could not reach the ride server. Try again.");
      if (ride.sentAt !== undefined) release(ride.proof);
      return;
    }
    this.#detach(ride);
    const wasConnected = ride.connected;
    ride.connected = false;
    const delay = Math.min(8000, 500 * 2 ** ride.retries++);
    ride.retry = setTimeout(() => this.#connect(ride), delay);
    if (wasConnected) this.#publish(ride);
  }

  // The ride is over for this browser. Clean up and say why.
  #finish(ride, message) {
    if (this.#ride !== ride) return;
    this.#detach(ride);
    this.#ride = undefined;
    window.removeEventListener("pagehide", this.#pagehide);
    if (ride.reject) ride.reject(new Error(message));
    else this.#onClose(message);
  }
}
