// The shape of every message the server and the phones send each other.
// Dto means "data transfer object": plain data with no functions.
// Used by room_manager.ts and server.ts. The phone app has the same shapes in
// mobile/lib/core/models/, so change both sides together.

export type RideMode = "online" | "nearby";

export type PlaybackAction = "play" | "pause" | "seek" | "next";

// One song. The server only knows about the file; it never receives the audio.
// sha256 is the file's fingerprint: the same number means exactly the same file.
export interface TrackDto {
  id: string;
  title: string;
  artist: string;
  durationMs: number;
  sha256: string;
  fileSizeBytes: number;
}

// What the rider asks for. On Next, trackId identifies the song they saw.
export interface PlaybackRequestDto {
  sessionId: string;
  epoch: number;
  actorId: string;
  action: PlaybackAction;
  trackId?: string;
  positionMs?: number;
}

// What everyone will do. The server chooses the resulting song, position,
// play state, order and deadline. On Next, trackId now identifies the new song.
export interface PlaybackCommandDto extends PlaybackRequestDto {
  trackId: string;
  positionMs: number;
  isPlaying: boolean;
  sequence: number;
  executeAtRoomMs: number;
}

// A full picture of the ride at one moment. A phone that missed some messages
// only needs the latest snapshot to catch up.
export interface RideSnapshotDto {
  sessionId: string;
  mode: RideMode;
  hostId: string;
  backupHostId?: string;
  epoch: number;
  sequence: number;
  queue: TrackDto[];
  currentTrackId: string | null;
  positionMs: number;
  isPlaying: boolean;
  participantIds: string[];
  // For each rider, the positions in the queue of the songs they have.
  readyTrackIndexes?: Record<string, number[]>;
}

// Every message the server can send while a ride is open. "type" says which one.
export type RoomEventDto =
  | { type: "room_snapshot"; snapshot: RideSnapshotDto }
  | { type: "participant_joined"; participantId: string }
  | { type: "participant_left"; participantId: string }
  | { type: "command_accepted"; command: PlaybackCommandDto }
  | { type: "host_changed"; hostId: string; backupHostId?: string; epoch: number }
  | { type: "clock_probe"; clientSentAtMs: number }
  | { type: "clock_reply"; clientSentAtMs: number; roomReceivedAtMs: number }
  | { type: "heartbeat"; participantId: string }
  | { type: "room_closed"; sessionId: string };
