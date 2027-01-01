// Network checks against the real server (src/server.ts), started as its own
// process on a free loopback port.
import { after, before, test } from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { randomBytes } from "node:crypto";
import { once } from "node:events";
import { createServer } from "node:net";
import { fileURLToPath } from "node:url";
import { WebSocket } from "ws";

let port, server;
before(async () => {
  const probe = createServer().listen(0, "127.0.0.1");
  await once(probe, "listening");
  port = probe.address().port;
  await new Promise(resolve => probe.close(resolve));
  server = spawn(process.execPath, [fileURLToPath(new URL("../dist/server.js", import.meta.url))],
    { env: { ...process.env, HOST: "127.0.0.1", PORT: String(port) }, stdio: ["ignore", "pipe", "inherit"] });
  await once(server.stdout, "data");
});
after(() => server.kill());

const secret = bytes => randomBytes(bytes).toString("base64url");

async function connect(options) {
  const socket = new WebSocket(`ws://127.0.0.1:${port}/`, options);
  socket.inbox = [];
  socket.on("message", data => socket.inbox.push(JSON.parse(data)));
  await once(socket, "open");
  return socket;
}

// Send one message and wait for the first reply that matches.
async function ask(socket, message, matches) {
  socket.send(JSON.stringify(message));
  for (;;) {
    const at = socket.inbox.findIndex(matches);
    if (at >= 0) return socket.inbox.splice(at, 1)[0];
    await once(socket, "message", { signal: AbortSignal.timeout(3000) });
  }
}

const enter = (socket, message) => ask(socket, {
  participantId: secret(16), clientId: secret(16), resumeToken: secret(32), clientSentAtMs: 1, ...message,
}, reply => reply.type === "room_entered" || reply.type === "request_error");

test("other websites cannot connect, and private files have no address", async () => {
  await assert.rejects(connect({ origin: "https://other.example" }), /401/);
  assert.equal((await fetch(`http://127.0.0.1:${port}/`)).status, 200);
  for (const path of ["/.env", "/package.json", "/%2e%2e/src/server.ts"]) {
    assert.equal((await fetch(`http://127.0.0.1:${port}${path}`)).status, 404);
  }
});

test("the server chooses the order and timing of a playback request", async t => {
  const host = await connect();
  t.after(() => host.close());
  const song = { id: "s", title: "S", artist: "A", durationMs: 1000, sha256: "a".repeat(64), fileSizeBytes: 1 };
  const ride = await enter(host, { type: "create_room", mode: "online", queue: [song] });
  const { sessionId, hostId, epoch } = ride.snapshot;
  await ask(host, { type: "report_tracks", requestId: "ready", hashes: [song.sha256] },
    reply => reply.requestId === "ready");

  const reply = await ask(host, {
    type: "submit_command", requestId: "play",
    command: {
      sessionId, actorId: hostId, epoch, action: "play", trackId: song.id,
      sequence: 99, executeAtRoomMs: 0, isPlaying: false,
    },
  }, message => message.requestId === "play");
  assert.equal(reply.type, "request_ok");
  const accepted = host.inbox.find(message => message.type === "command_accepted");
  assert.equal(accepted.command.sequence, 1);
  assert.ok(accepted.command.executeAtRoomMs >= ride.roomReceivedAtMs + 400);
  assert.equal(accepted.command.isPlaying, true);
});

test("a guest cannot replace the host's queue", async t => {
  const host = await connect(), guest = await connect();
  t.after(() => { host.close(); guest.close(); });
  const song = { id: "s", title: "S", artist: "A", durationMs: 1000, sha256: "a".repeat(64), fileSizeBytes: 1 };
  const ride = await enter(host, { type: "create_room", mode: "online", queue: [song] });
  await enter(guest, { type: "join_room", inviteCode: ride.inviteCode });
  const reply = await ask(guest, { type: "replace_queue", requestId: "1", epoch: 1, queue: [] },
    message => message.requestId === "1");
  assert.equal(reply.type, "request_error");
});

test("a flooding rider is disconnected, while normal traffic is not", async t => {
  const calm = await connect(), flood = await connect();
  t.after(() => { calm.close(); flood.terminate(); });
  await enter(calm, { type: "create_room", mode: "online", queue: [] });
  await enter(flood, { type: "create_room", mode: "online", queue: [] });
  const probe = JSON.stringify({ type: "clock_probe", clientSentAtMs: 1 });
  for (let n = 0; n < 40; n++) calm.send(probe);
  for (let n = 0; n < 1000; n++) flood.send(probe);
  const [closeCode, reason] = await once(flood, "close", { signal: AbortSignal.timeout(3000) });
  assert.equal(closeCode, 1008);
  assert.equal(String(reason), "rate_limited");
  await ask(calm, { type: "clock_probe", clientSentAtMs: 7 }, message => message.clientSentAtMs === 7);
});

test("one address can hold 32 connections, and closing one frees its place", async t => {
  // Wait for sockets from earlier tests to finish closing on the server.
  await new Promise(resolve => setTimeout(resolve, 200));
  const sockets = await Promise.all(Array.from({ length: 32 }, () => connect()));
  t.after(() => sockets.forEach(socket => socket.terminate()));
  await assert.rejects(connect(), /429/);
  sockets[0].close();
  await once(sockets[0], "close");
  sockets.push(await connect());
});
