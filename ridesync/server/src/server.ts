// Start here: this is the program that runs when you start the server. It does two jobs:
// 1. sends the browser player (the files in web/) to anyone who opens the address
// 2. keeps a WebSocket open to each phone. That is a connection that stays open, so
// both sides can send a message at any time.
// The rules of a ride are in room_manager.ts. tests/server.test.js checks this file.

import { WebSocket, WebSocketServer } from "ws";
import { createServer, type IncomingMessage } from "node:http";
import { readFile } from "node:fs/promises";
import { roomTimeMs } from "./clock_sync.js";
import type { PlaybackRequestDto } from "./protocol.js";
import { integer, isIdentifier, RoomError, RoomManager, type EntryProof } from "./room_manager.js";

type Message = Record<string, unknown>;
// Which rider a connection belongs to. "peers" is ride ID -> rider ID -> connection.
type Peer = { sessionId: string; participantId: string };
const peers = new Map<string, Map<string, WebSocket>>();

// A rider sends about one message a second. These limits leave ample room for
// a whole group, but stop one device from overloading the server.
// shortcut: behind a reverse proxy every rider shares the proxy's address;
// read the real address from the proxy before hosting this publicly.
const maxConnections = 256;
const maxConnectionsPerAddress = 32;
const messageBurst = 200;
const messagesPerSecond = 20;
const connections = new Map<string, number>();
const addressOf = (req: IncomingMessage) => req.socket.remoteAddress ?? "";

function send(socket: WebSocket, data: object) {
  if (socket.readyState !== WebSocket.OPEN) return;
  // Too much is waiting to be sent, so this phone is not keeping up. Let it reconnect.
  if (socket.bufferedAmount > 512 * 1024) return socket.terminate();
  socket.send(JSON.stringify(data));
}

// RoomManager calls this function when something happens in a ride. We pass the
// event on to every phone in that ride.
const rooms = new RoomManager((sessionId, event) => {
  const members = peers.get(sessionId);
  if (!members) return;
  for (const [id, socket] of members) {
    send(socket, event);
    if (event.type === "room_closed") socket.close(1000, "room_closed");
    if (event.type === "participant_left" && event.participantId === id) {
      // This also retires half-open sockets on heartbeat expiry.
      socket.close(1001, "disconnected");
    }
  }
});

// These three check one value from a message. A wrong value throws an error, which
// becomes a "request_error" reply further down.
function record(value: unknown): Message {
  if (!value || typeof value !== "object" || Array.isArray(value)) throw new RoomError("invalid_request");
  return value as Message;
}

function id(value: unknown): string {
  if (!isIdentifier(value)) throw new RoomError("invalid_request");
  return value;
}

function numberField(value: unknown): number {
  if (!integer(value)) throw new RoomError("invalid_request");
  return value;
}

function entryProof(message: Message): EntryProof {
  const token = message.resumeToken;
  if (typeof token !== "string" || !/^[a-zA-Z0-9_-]{43}$/.test(token)) throw new RoomError("invalid_request");
  return { token, clientId: id(message.clientId) };
}

// Only the actor bound to this socket can request a command. The manager
// ignores client sequence/timing and stamps the accepted command itself.
function playbackRequestFrom(value: unknown): PlaybackRequestDto {
  const command = record(value);
  const action = command.action;
  if (action !== "play" && action !== "pause" && action !== "seek" && action !== "next") {
    throw new RoomError("invalid_request");
  }
  return {
    sessionId: id(command.sessionId), actorId: id(command.actorId), epoch: numberField(command.epoch),
    action,
    trackId: command.trackId === undefined ? undefined : id(command.trackId),
    positionMs: command.positionMs === undefined ? undefined : numberField(command.positionMs),
  };
}

// Only these bundled, public UI files are reachable. Imported music, room
// data, source code and environment files have no HTTP route.
const assets = new Map([
  ["/", "text/html"], ["/app.css", "text/css"], ["/app.js", "text/javascript"],
  ["/room.js", "text/javascript"], ["/music.js", "text/javascript"],
  ["/invites.js", "text/javascript"], ["/qrcode.mjs", "text/javascript"],
  ["/art.js", "text/javascript"], ["/files.js", "text/javascript"], ["/icon.svg", "image/svg+xml"],
]);
// 127.0.0.1 means "this computer only". The Wi-Fi launcher sets HOST so phones can connect.
const host = process.env.HOST || "127.0.0.1";
const port = Number(process.env.PORT || 8080);
const http = createServer(async (req, res) => {
  const path = req.url?.split("?")[0] ?? "";
  const type = assets.get(path);
  if (!type || (req.method !== "GET" && req.method !== "HEAD")) {
    res.writeHead(404).end();
    return;
  }
  try {
    const asset = path === "/qrcode.mjs"
      ? "../node_modules/qrcode-generator/dist/qrcode.mjs"
      : "../web" + (path === "/" ? "/index.html" : path);
    const file = await readFile(new URL(asset, import.meta.url));
    res.writeHead(200, {
      "Content-Type": type + "; charset=utf-8",
      "Content-Length": file.length,
      "Cache-Control": "no-store",
      "Referrer-Policy": "no-referrer",
      "X-Content-Type-Options": "nosniff",
      "Content-Security-Policy": "default-src 'self'; connect-src 'self' ws: wss:; media-src 'self' blob:; img-src 'self' blob: data:; frame-ancestors 'none'; object-src 'none'; base-uri 'none'; form-action 'none'",
    });
    res.end(req.method === "GET" ? file : undefined);
  } catch {
    res.writeHead(404).end();
  }
});
const server = new WebSocketServer({
  server: http,
  // Native clients send no Origin. Browsers must use the page served here.
  verifyClient: ({ req }: { req: IncomingMessage }, accept: (ok: boolean, status?: number) => void) => {
    const { origin, host } = req.headers;
    if (origin && origin !== "http://" + host && origin !== "https://" + host) return accept(false, 401);
    const full = server.clients.size >= maxConnections ||
      (connections.get(addressOf(req)) ?? 0) >= maxConnectionsPerAddress;
    accept(!full, 429);
  },
  maxPayload: 128 * 1024,
  perMessageDeflate: false,
});
http.listen(port, host, () => console.log(`RideSync is listening on http://${host}:${port}/`));
// Check all rides every quarter of a second.
const maintenance = setInterval(() => rooms.tick(), 250);
server.on("close", () => clearInterval(maintenance));

server.on("connection", (socket, req) => {
  const address = addressOf(req);
  connections.set(address, (connections.get(address) ?? 0) + 1);
  // Works like a bucket: each message takes one out, and time puts 20 a second back.
  // An empty bucket means this device sends far too much.
  let allowance = messageBurst;
  let refilledAt = roomTimeMs();
  let peer: Peer | undefined;
  // A new connection has 12 seconds to say which ride it wants.
  const deadline = setTimeout(() => socket.close(1008, "handshake_timeout"), 12_000);

  // Handles the first message: create a ride, join one, or come back to one.
  function enter(message: Message, received: number) {
    const participantId = id(message.participantId);
    const proof = entryProof(message);
    if (message.type === "release_entry") {
      rooms.releaseEntry(participantId, proof);
      send(socket, { type: "entry_released" });
      socket.close(1000);
      return;
    }
    const clientSentAtMs = numberField(message.clientSentAtMs);
    let result;
    switch (message.type) {
      case "create_room":
        if (message.mode !== "online") throw new RoomError("invalid_request");
        result = rooms.createRoom(participantId, "online",
          message.backupHostId === undefined ? undefined : id(message.backupHostId),
          message.queue ?? [], proof, address);
        break;
      case "join_room":
        result = rooms.joinRoom(id(message.inviteCode), participantId, proof,
          message.backupClaimToken === undefined ? undefined : id(message.backupClaimToken),
          message.expectedSessionId === undefined ? undefined : id(message.expectedSessionId));
        break;
      case "resume_room":
        result = rooms.resumeRoom(id(message.sessionId), participantId, proof, message.automatic === true);
        break;
      default:
        throw new RoomError("invalid_request");
    }
    const sessionId = result.snapshot.sessionId;
    let members = peers.get(sessionId);
    if (!members) peers.set(sessionId, members = new Map());
    // One connection per rider. The newest one wins.
    const oldSocket = members.get(participantId);
    members.set(participantId, socket);
    oldSocket?.close(1000, "superseded");
    peer = { sessionId, participantId };
    clearTimeout(deadline);
    send(socket, { type: "room_entered", ...result, clientSentAtMs, roomReceivedAtMs: received });
  }

  // Runs for every message from this phone. The first goes to enter() above.
  // After that, the message type decides which RoomManager method to call.
  socket.on("message", (raw, binary) => {
    if (socket.readyState !== WebSocket.OPEN) return; // Already being disconnected.
    const received = roomTimeMs();
    allowance = Math.min(messageBurst, allowance + (received - refilledAt) * messagesPerSecond / 1000) - 1;
    refilledAt = received;
    if (allowance < 0) return socket.close(1008, "rate_limited");
    if (binary) return socket.close(1003, "metadata_only");
    let requestId: string | undefined;
    try {
      const message = record(JSON.parse(raw.toString()));
      if (!peer) return enter(message, received);
      const { sessionId, participantId } = peer;
      if (peers.get(sessionId)?.get(participantId) !== socket) return socket.close(1000, "superseded");
      if (message.type === "heartbeat") {
        if (message.participantId !== participantId) throw new RoomError("forbidden");
        rooms.heartbeat(sessionId, participantId);
        return;
      }
      if (message.type === "clock_probe") {
        send(socket, { type: "clock_reply", clientSentAtMs: numberField(message.clientSentAtMs), roomReceivedAtMs: received });
        return;
      }
      // The phone puts a number on each request, and we repeat it in the answer.
      // That is how the phone knows which request the answer is for.
      requestId = id(message.requestId);
      switch (message.type) {
        case "leave_room": {
          const members = peers.get(sessionId)!;
          members.delete(participantId);
          if (!members.size) peers.delete(sessionId);
          rooms.disconnect(sessionId, participantId, true);
          send(socket, { type: "request_ok", requestId });
          return socket.close(1000, "left");
        }
        case "submit_command":
          rooms.submitCommand(sessionId, participantId, playbackRequestFrom(message.command));
          break;
        case "report_tracks":
          rooms.reportTracks(sessionId, participantId, message.hashes);
          break;
        case "remove_queue_track":
          rooms.removeQueueTrack(sessionId, participantId, numberField(message.epoch),
            numberField(message.sequence), id(message.trackId));
          break;
        case "end_room":
          rooms.endRoom(sessionId, participantId, numberField(message.epoch));
          return; // room_closed confirms completion to every rider, including the requester.
        default:
          throw new RoomError("invalid_request");
      }
      send(socket, { type: "request_ok", requestId });
    } catch (error) {
      const code = error instanceof RoomError ? error.code : "invalid_request";
      send(socket, { type: "request_error", requestId, code });
      if (!peer || code === "not_connected") socket.close(1008, code);
    }
  });
  socket.on("error", () => socket.terminate());
  socket.on("close", () => {
    clearTimeout(deadline);
    const left = connections.get(address)! - 1;
    if (left) connections.set(address, left);
    else connections.delete(address);
    if (!peer) return;
    const members = peers.get(peer.sessionId);
    if (members?.get(peer.participantId) !== socket) return;
    members.delete(peer.participantId);
    if (!members.size) peers.delete(peer.sessionId);
    rooms.disconnect(peer.sessionId, peer.participantId);
  });
});
