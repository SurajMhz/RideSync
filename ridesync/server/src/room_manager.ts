// The rules of a ride: who can join, who is host, and what Play, Pause, Seek and
// Next do. This file knows nothing about the network. server.ts reads the messages,
// calls the methods here and sends out whatever this file passes to broadcast().
// tests/rooms.test.js checks these rules.
// Start reading at RoomManager: createRoom, then joinRoom, then submitCommand.

import { randomBytes, randomUUID } from "node:crypto";
import { roomTimeMs } from "./clock_sync.js";
import type {
  PlaybackCommandDto, PlaybackRequestDto, RideMode, RideSnapshotDto, RoomEventDto, TrackDto,
} from "./protocol.js";

// Times are in milliseconds. 10_000 is 10 seconds; the _ only makes it easier to read.
const hostTimeoutMs = 10_000;
const reconnectGraceMs = 120_000;
const roomLifetimeMs = 12 * 60 * 60_000;
const inviteLifetimeMs = 60 * 60_000;
// A command runs 400 ms after it is accepted, so it reaches every phone in time.
const commandLeadMs = 400;
// Rooms live in memory, so cap them in total and for each network address.
const maxRooms = 100;
const maxRoomsPerAddress = 8;

type RoomErrorCode =
  | "invalid_request" | "invalid_invite" | "invalid_resume" | "room_closed"
  | "room_full" | "participant_id_taken" | "not_connected" | "stale_epoch"
  | "forbidden" | "empty_queue" | "track_changed" | "queue_busy" | "invalid_backup_claim" | "superseded"
  | "track_not_ready" | "server_busy";

export class RoomError extends Error {
  constructor(readonly code: RoomErrorCode) {
    super(code);
  }
}

export interface SnapshotFrame {
  snapshot: RideSnapshotDto;
  snapshotAtRoomMs: number;
}

export type RoomBroadcast = RoomEventDto & { snapshotAtRoomMs?: number };

// A rider's proof of identity. token is a long secret that lets them come back
// after losing signal. clientId says which connection of that rider is the newest.
export interface EntryProof {
  token: string;
  clientId: string;
}

// A rider in the room. readyHashes are the queued songs this rider has.
interface Member extends EntryProof {
  online: boolean;
  lastSeen: number;
  readyHashes: Set<string>;
}

// One ride. "state" is what riders can see. Everything else stays on the server.
// state.positionMs was right at anchorMs. frame() works out the position after that.
interface Room {
  state: RideSnapshotDto;
  anchorMs: number;
  members: Map<string, Member>;
  invite: string;
  inviteUntil: number;
  expires: number;
  lastSnapshot: number;
  creatorToken: string;
  address: string;
  backupClaim?: { participantId: string; token: string };
}

// Never trust data from outside: "unknown" makes TypeScript insist on a check first.
// "value is string" tells it that the value is safe to use when this returns true.
export function isIdentifier(value: unknown): value is string {
  return typeof value === "string" && /^[a-zA-Z0-9_-]{1,96}$/.test(value);
}

export function integer(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0;
}

// Reconstruct allowlisted metadata. Client fields such as localPath never enter room state.
export function readQueue(value: unknown): TrackDto[] {
  if (!Array.isArray(value) || value.length > 100) throw new RoomError("invalid_request");
  const ids = new Set<string>();
  return value.map(track => {
    if (!track || !isIdentifier(track.id) || ids.has(track.id) ||
        typeof track.title !== "string" || track.title.length > 256 ||
        typeof track.artist !== "string" || track.artist.length > 256 ||
        typeof track.sha256 !== "string" || !/^[a-f0-9]{64}$/.test(track.sha256) ||
        !integer(track.durationMs) || track.durationMs <= 0 || !integer(track.fileSizeBytes)) {
      throw new RoomError("invalid_request");
    }
    ids.add(track.id);
    const { id, title, artist, durationMs, sha256, fileSizeBytes } = track;
    return { id, title, artist, durationMs, sha256, fileSizeBytes };
  });
}

// Work out the result without changing the room. The snapshot already shows
// where playback will be at the deadline. Nearby uses the same rules in Dart
// (mobile/lib/core/ride/group_playback.dart).
function planPlayback(projected: RideSnapshotDto, request: PlaybackRequestDto) {
  const { queue, currentTrackId } = projected;
  const index = queue.findIndex(track => track.id === currentTrackId);
  if (index < 0) throw new RoomError("empty_queue");
  let track = queue[index];
  let { positionMs, isPlaying } = projected;

  switch (request.action) {
    case "play":
      if (positionMs === track.durationMs) positionMs = 0;
      isPlaying = true;
      break;
    case "pause":
      isPlaying = false;
      break;
    case "seek":
      if (request.positionMs === undefined) throw new RoomError("invalid_request");
      positionMs = Math.min(request.positionMs, track.durationMs);
      break;
    case "next":
      // Remainder wraps the last song back to index zero.
      track = queue[(index + 1) % queue.length];
      positionMs = 0;
      break;
  }
  return { track, positionMs, isPlaying: isPlaying && positionMs < track.durationMs };
}

export class RoomManager {
  // Three ways to find a room: by its ID, by invite code, and by a rider's token.
  private rooms = new Map<string, Room>();
  private invites = new Map<string, string>();
  private bindings = new Map<string, { room: Room; participantId: string }>();

  constructor(private broadcast: (sessionId: string, event: RoomBroadcast) => void) {}

  createRoom(hostId: string, mode: RideMode, backupHostId?: string, tracks: unknown = [],
             proof: EntryProof = this.newProof(), address = "") {
    if (mode !== "online" || !isIdentifier(hostId) ||
        (backupHostId !== undefined && (!isIdentifier(backupHostId) || backupHostId === hostId))) {
      throw new RoomError("invalid_request");
    }
    const existing = this.bindings.get(proof.token);
    if (existing) {
      // The same token again means the phone never got our first answer and is
      // trying again. Give it the ride it already made instead of a second one.
      const { room, participantId } = existing;
      if (participantId !== hostId || room.creatorToken !== proof.token) throw new RoomError("forbidden");
      const frame = this.resumeRoom(room.state.sessionId, hostId, proof);
      return { ...frame, inviteCode: room.invite, backupClaimToken: room.backupClaim?.token };
    }
    if (this.rooms.size >= maxRooms ||
        [...this.rooms.values()].filter(room => room.address === address).length >= maxRoomsPerAddress) {
      throw new RoomError("server_busy");
    }
    const now = roomTimeMs();
    const sessionId = randomUUID();
    const invite = randomBytes(16).toString("base64url");
    const host = { ...proof, online: true, lastSeen: now, readyHashes: new Set<string>() };
    const queue = readQueue(tracks);
    const room: Room = {
      state: { sessionId, mode, hostId, epoch: 1, sequence: 0,
        queue, currentTrackId: queue[0]?.id ?? null, positionMs: 0, isPlaying: false, participantIds: [] },
      members: new Map([[hostId, host]]), anchorMs: now, invite, lastSnapshot: now,
      inviteUntil: now + inviteLifetimeMs, expires: now + roomLifetimeMs,
      creatorToken: proof.token, address,
      backupClaim: backupHostId ? { participantId: backupHostId, token: randomBytes(32).toString("base64url") } : undefined,
    };
    this.rooms.set(sessionId, room);
    this.invites.set(invite, sessionId);
    this.bindings.set(proof.token, { room, participantId: hostId });
    return { ...this.frame(room, now), inviteCode: invite, backupClaimToken: room.backupClaim?.token };
  }

  joinRoom(code: string, participantId: string, proof: EntryProof = this.newProof(),
           backupClaimToken?: string, expectedSessionId?: string) {
    const existing = this.bindings.get(proof.token);
    if (existing) {
      if (existing.participantId !== participantId || existing.room.invite !== code ||
          (expectedSessionId && existing.room.state.sessionId !== expectedSessionId)) throw new RoomError("forbidden");
      return this.resumeRoom(existing.room.state.sessionId, participantId, proof);
    }
    // Check everything first, and only then add the rider.
    const sessionId = this.invites.get(code);
    const room = sessionId && this.rooms.get(sessionId);
    const now = roomTimeMs();
    if (!room || now >= room.inviteUntil || now >= room.expires) throw new RoomError("invalid_invite");
    if (expectedSessionId && expectedSessionId !== sessionId) throw new RoomError("invalid_invite");
    if (!isIdentifier(participantId)) throw new RoomError("invalid_request");
    this.updatePresence(room, now);
    if (room.members.has(participantId)) throw new RoomError("participant_id_taken");
    const claimed = room.backupClaim?.participantId === participantId;
    if ((claimed || backupClaimToken !== undefined) &&
        (!claimed || !backupClaimToken || room.backupClaim?.token !== backupClaimToken)) {
      throw new RoomError("invalid_backup_claim");
    }
    // A ride holds 8. Keep one place free while the chosen backup has not joined.
    const capacity = room.backupClaim && !claimed ? 7 : 8;
    if (room.members.size >= capacity) throw new RoomError("room_full");
    const member = { ...proof, online: true, lastSeen: now, readyHashes: new Set<string>() };
    room.members.set(participantId, member);
    this.bindings.set(proof.token, { room, participantId });
    this.broadcast(room.state.sessionId, { type: "participant_joined", participantId });
    if (claimed) {
      room.backupClaim = undefined;
      room.state.backupHostId = participantId;
      this.publishRoles(room);
    }
    this.updateRoles(room, now);
    this.publishSnapshot(room, now);
    return this.frame(room, now);
  }

  resumeRoom(sessionId: string, participantId: string, proof: EntryProof, automatic = false) {
    const room = this.room(sessionId);
    const member = room.members.get(participantId);
    if (!member || !proof.token || member.token !== proof.token) throw new RoomError("invalid_resume");
    if (automatic && member.clientId !== proof.clientId) throw new RoomError("superseded");
    const now = roomTimeMs();
    // Evaluate the heartbeat deadline before a late host can reclaim authority.
    this.updatePresence(room, now);
    if (!room.members.has(participantId)) throw new RoomError("invalid_resume");
    const wasOnline = member.online;
    member.readyHashes.clear();
    member.online = true;
    member.lastSeen = now;
    member.clientId = proof.clientId;
    if (!wasOnline) this.arrived(room, participantId, now);
    this.publishSnapshot(room, now);
    return this.frame(room, now);
  }

  // A lost leave acknowledgement can safely be retried even after another
  // rider has taken the old ID. A replaced transport cannot release its successor.
  releaseEntry(participantId: string, proof: EntryProof) {
    const binding = this.bindings.get(proof.token);
    if (!binding) return;
    if (binding.participantId !== participantId) throw new RoomError("forbidden");
    const member = binding.room.members.get(participantId);
    if (member?.clientId === proof.clientId) this.disconnect(binding.room.state.sessionId, participantId, true);
  }

  heartbeat(sessionId: string, participantId: string) {
    const room = this.room(sessionId);
    const now = roomTimeMs();
    this.updatePresence(room, now);
    this.active(room, participantId).lastSeen = now;
  }

  disconnect(sessionId: string, participantId: string, leave = false) {
    const room = this.rooms.get(sessionId);
    const member = room?.members.get(participantId);
    if (!room || !member) return;
    if (member.online) {
      member.online = false;
      member.readyHashes.clear();
      this.broadcast(sessionId, { type: "participant_left", participantId });
    }
    if (leave) {
      this.bindings.delete(member.token);
      member.token = ""; // A departed host's ID stays reserved until handoff.
    }
    this.updateRoles(room, roomTimeMs());
    if (leave && room.state.hostId !== participantId) room.members.delete(participantId);
    this.publishSnapshot(room, roomTimeMs());
  }

  reportTracks(sessionId: string, participantId: string, hashes: unknown) {
    const room = this.room(sessionId);
    this.updatePresence(room, roomTimeMs());
    const member = this.active(room, participantId);
    if (!Array.isArray(hashes) || hashes.length > 100 ||
        !hashes.every((hash: unknown) => typeof hash === "string" && /^[a-f0-9]{64}$/.test(hash))) {
      throw new RoomError("invalid_request");
    }
    const queued = new Set(room.state.queue.map(track => track.sha256));
    const ready = new Set<string>(hashes.filter(hash => queued.has(hash)));
    if (ready.size === member.readyHashes.size && [...ready].every(hash => member.readyHashes.has(hash))) return;
    member.readyHashes = ready;
    this.publishSnapshot(room, roomTimeMs());
  }

  // Runs one button press: check it, work out the new song and position, save that,
  // then tell every phone what to do and exactly when.
  submitCommand(sessionId: string, participantId: string, request: PlaybackRequestDto) {
    const room = this.room(sessionId);
    const now = roomTimeMs();
    this.updatePresence(room, now);
    this.active(room, participantId);
    const state = room.state;
    if (request.sessionId !== sessionId || request.actorId !== participantId) throw new RoomError("forbidden");
    if (request.epoch !== state.epoch) throw new RoomError("stale_epoch");
    if (!["play", "pause", "seek", "next"].includes(request.action) ||
        (request.positionMs !== undefined && !integer(request.positionMs)) ||
        (request.action === "seek" && request.positionMs === undefined)) throw new RoomError("invalid_request");
    if (state.currentTrackId === null) throw new RoomError("empty_queue");
    if (request.trackId !== undefined && request.trackId !== state.currentTrackId) throw new RoomError("track_changed");

    // Multiple requests can land in one millisecond. Socket order and sequence
    // break ties, without allowing bursts to push the timeline arbitrarily far ahead.
    const executeAtRoomMs = now + commandLeadMs;
    const projected = this.frame(room, executeAtRoomMs).snapshot;
    const plan = planPlayback(projected, request);

    // Check the destination before changing anything, even for a paused skip.
    if (request.action === "play" || request.action === "next") {
      for (const member of room.members.values()) {
        if (member.online && !member.readyHashes.has(plan.track.sha256)) throw new RoomError("track_not_ready");
      }
    }
    state.currentTrackId = plan.track.id;
    state.positionMs = plan.positionMs;
    state.isPlaying = plan.isPlaying;
    state.sequence++;
    room.anchorMs = executeAtRoomMs;
    const command: PlaybackCommandDto = {
      sessionId, actorId: participantId, action: request.action, epoch: state.epoch,
      sequence: state.sequence, trackId: plan.track.id, positionMs: plan.positionMs,
      executeAtRoomMs, isPlaying: plan.isPlaying,
    };
    this.broadcast(sessionId, { type: "command_accepted", command });
    return command;
  }

  // A parked removal must target the queue and playhead the host saw.
  removeQueueTrack(sessionId: string, participantId: string, epoch: number, sequence: number, trackId: string) {
    const room = this.authorize(sessionId, participantId, epoch);
    const now = roomTimeMs();
    if (room.state.sequence !== sequence || now < room.anchorMs || this.frame(room, now).snapshot.isPlaying ||
        room.state.currentTrackId === trackId || !room.state.queue.some(track => track.id === trackId)) {
      throw new RoomError("queue_busy");
    }
    room.state.queue = room.state.queue.filter(track => track.id !== trackId);
    room.state.sequence++;
    const hashes = new Set(room.state.queue.map(track => track.sha256));
    for (const member of room.members.values()) {
      member.readyHashes = new Set([...member.readyHashes].filter(hash => hashes.has(hash)));
    }
    this.publishSnapshot(room, now);
  }

  endRoom(sessionId: string, participantId: string, epoch: number) {
    this.close(this.authorize(sessionId, participantId, epoch));
  }

  // server.ts calls this four times a second. It notices riders who went silent, closes
  // finished rides and sends a fresh snapshot every 5 seconds.
  tick() {
    const now = roomTimeMs();
    for (const room of this.rooms.values()) {
      this.updatePresence(room, now);
      if (now >= room.expires || room.members.size === 0 ||
          [...room.members.values()].every(member => !member.online && now - member.lastSeen >= reconnectGraceMs)) {
        this.close(room);
        continue;
      }
      if (now >= room.inviteUntil) this.invites.delete(room.invite);
      if (now >= room.anchorMs && now - room.lastSnapshot >= 5000) {
        room.lastSnapshot = now;
        this.broadcast(room.state.sessionId, { type: "room_snapshot", ...this.frame(room, now) });
      }
    }
  }

  // For actions that only the host may do.
  private authorize(sessionId: string, id: string, epoch: number) {
    const room = this.room(sessionId);
    this.updatePresence(room, roomTimeMs());
    this.active(room, id);
    if (room.state.epoch !== epoch) throw new RoomError("stale_epoch");
    if (id !== room.state.hostId) throw new RoomError("forbidden");
    return room;
  }

  private publishSnapshot(room: Room, now: number) {
    this.broadcast(room.state.sessionId, { type: "room_snapshot", ...this.frame(room, now) });
  }

  // Marks a rider offline after 10 silent seconds. They can return within 2 minutes
  // before their place is given away (the host and backup are handled in updateRoles).
  private updatePresence(room: Room, now: number) {
    let changed = false;
    for (const [id, member] of room.members) {
      if (member.online && now - member.lastSeen >= hostTimeoutMs) {
        changed = true;
        member.online = false;
        member.readyHashes.clear();
        this.broadcast(room.state.sessionId, { type: "participant_left", participantId: id });
      }
    }
    const epoch = room.state.epoch;
    this.updateRoles(room, now);
    if (changed || epoch !== room.state.epoch) this.publishSnapshot(room, now);
    for (const [id, member] of room.members) {
      if (id !== room.state.hostId && id !== room.state.backupHostId &&
          !member.online && now - member.lastSeen >= reconnectGraceMs) {
        this.bindings.delete(member.token);
        room.members.delete(id);
      }
    }
  }

  // Picks a new host when the old one has been gone for 10 seconds: the backup if
  // they are online, otherwise the rider who joined earliest.
  private updateRoles(room: Room, now: number) {
    const state = room.state;
    const host = room.members.get(state.hostId);
    const activeIds = this.activeIds(room);
    const oldBackup = state.backupHostId;
    const oldHost = state.hostId;
    if ((!host || !host.online) && (!host || now - host.lastSeen >= hostTimeoutMs) && activeIds.length) {
      state.hostId = oldBackup && activeIds.includes(oldBackup) ? oldBackup : activeIds[0];
      if (host && !host.token) room.members.delete(oldHost);
      state.epoch++;
    }
    // A reserved, unclaimed designation carries no authority. Preserve the
    // membership of a verified backup through a dropout until handoff or leave.
    if (!room.backupClaim && (!oldBackup || oldBackup === state.hostId || oldHost !== state.hostId ||
        !room.members.get(oldBackup)?.token)) {
      state.backupHostId = activeIds.find(id => id !== state.hostId);
    }
    if (oldHost !== state.hostId || oldBackup !== state.backupHostId) {
      this.publishRoles(room);
    }
  }

  private publishRoles(room: Room) {
    const { sessionId, hostId, backupHostId, epoch } = room.state;
    this.broadcast(sessionId, { type: "host_changed", hostId, backupHostId, epoch });
  }

  private arrived(room: Room, participantId: string, now: number) {
    this.broadcast(room.state.sessionId, { type: "participant_joined", participantId });
    this.updateRoles(room, now);
  }

  private activeIds(room: Room) {
    return [...room.members].filter(([, member]) => member.online).map(([id]) => id);
  }

  // Builds the snapshot for a given moment. The position is not updated all the time.
  // It is worked out here: the last saved position + the time that has passed since.
  private frame(room: Room, now: number): SnapshotFrame {
    // A snapshot taken during the command lead time represents the last
    // accepted state at its exact deadline. Clients wait for that timestamp.
    const at = Math.max(room.anchorMs, now);
    const state = room.state;
    const duration = this.duration(room, state.currentTrackId);
    const position = Math.min(duration, state.positionMs + (state.isPlaying ? at - room.anchorMs : 0));
    const participantIds = this.activeIds(room);
    const readyTrackIndexes = Object.fromEntries(participantIds.map(id => {
      const hashes = room.members.get(id)!.readyHashes;
      return [id, state.queue.flatMap((track, index) => hashes.has(track.sha256) ? [index] : [])];
    }));
    return {
      snapshot: { ...state, positionMs: position, isPlaying: state.isPlaying && position < duration,
        queue: state.queue.map(track => ({ ...track })), participantIds, readyTrackIndexes },
      snapshotAtRoomMs: at,
    };
  }

  private duration(room: Room, id: string | null) {
    return room.state.queue.find(track => track.id === id)?.durationMs ?? 0;
  }

  private active(room: Room, id: string) {
    const member = room.members.get(id);
    if (!member?.online) throw new RoomError("not_connected");
    return member;
  }

  private newProof(): EntryProof {
    return { token: randomBytes(32).toString("base64url"), clientId: randomUUID() };
  }

  private room(sessionId: string) {
    const room = this.rooms.get(sessionId);
    if (!room || roomTimeMs() >= room.expires) throw new RoomError("room_closed");
    return room;
  }

  private close(room: Room) {
    for (const member of room.members.values()) this.bindings.delete(member.token);
    this.rooms.delete(room.state.sessionId);
    this.invites.delete(room.invite);
    this.broadcast(room.state.sessionId, { type: "room_closed", sessionId: room.state.sessionId });
  }
}
