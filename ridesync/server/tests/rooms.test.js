// Rules for joining, rejoining, hosting and ending a ride. These tests drive
// RoomManager (src/room_manager.ts) directly, without any network.
import { test } from "node:test";
import assert from "node:assert/strict";
import { RoomManager } from "../dist/room_manager.js";

const song = n => ({
  id: "song" + n, title: "Song " + n, artist: "Test", durationMs: 60_000,
  sha256: String(n).repeat(64), fileSizeBytes: 1000,
});
const proof = name => ({ token: name + "-token", clientId: name + "-client" });
const code = expected => error => error.code === expected;

// A clock the test controls, so ten-second host timeouts need no waiting.
function setup(t) {
  let now = 1000;
  t.mock.method(performance, "now", () => now);
  const events = [];
  const rooms = new RoomManager((_, event) => events.push(event));
  const ride = rooms.createRoom("host", "online", undefined, [song(1), song(2), song(3)], proof("host"));
  const id = ride.snapshot.sessionId;
  return {
    rooms, events, id, invite: ride.inviteCode,
    join: name => rooms.joinRoom(ride.inviteCode, name, proof(name)),
    wait: ms => { now += ms; },
    latest: () => events.findLast(event => event.type === "room_snapshot").snapshot,
    command: (actorId, action, epoch = 1) =>
      rooms.submitCommand(id, actorId, { sessionId: id, actorId, action, epoch }),
  };
}

test("only a valid, unexpired invite admits a rider", t => {
  const ride = setup(t);
  assert.throws(() => ride.rooms.joinRoom("wrong-code", "guest", proof("guest")), code("invalid_invite"));
  assert.deepEqual(ride.join("guest").snapshot.participantIds, ["host", "guest"]);
  ride.wait(60 * 60_000);
  assert.throws(() => ride.join("late"), code("invalid_invite"));
});

test("a ride holds eight riders", t => {
  const ride = setup(t);
  for (let n = 1; n <= 7; n++) ride.join("guest" + n);
  assert.throws(() => ride.join("guest8"), code("room_full"));
});

test("a rider's place cannot be taken without their secret token", t => {
  const ride = setup(t);
  ride.join("guest");
  assert.throws(() => ride.rooms.joinRoom(ride.invite, "guest", proof("thief")), code("participant_id_taken"));
  assert.throws(() => ride.rooms.resumeRoom(ride.id, "host", proof("thief")), code("invalid_resume"));
  assert.equal(ride.rooms.resumeRoom(ride.id, "host", proof("host")).snapshot.hostId, "host");
});

test("a rider cannot send a command in another rider's name", t => {
  const ride = setup(t);
  ride.join("guest");
  assert.throws(() => ride.rooms.submitCommand(ride.id, "guest",
    { sessionId: ride.id, actorId: "host", action: "pause", epoch: 1 }), code("forbidden"));
});

test("music starts only when every rider has the song", t => {
  const ride = setup(t);
  ride.join("guest");
  ride.rooms.reportTracks(ride.id, "host", [song(1).sha256]);
  assert.throws(() => ride.command("host", "play"), code("track_not_ready"));
  ride.rooms.reportTracks(ride.id, "guest", [song(1).sha256]);
  assert.equal(ride.command("host", "play").isPlaying, true);
});

test("Next checks the destination song before changing the queue position", t => {
  const ride = setup(t);
  ride.join("guest");
  const both = [song(1).sha256, song(2).sha256];
  ride.rooms.reportTracks(ride.id, "host", both);
  ride.rooms.reportTracks(ride.id, "guest", [song(1).sha256]);
  ride.command("host", "play");

  assert.throws(() => ride.command("guest", "next"), code("track_not_ready"));
  ride.rooms.reportTracks(ride.id, "guest", both);
  assert.equal(ride.latest().currentTrackId, "song1");
  assert.equal(ride.latest().sequence, 1);

  const next = ride.command("guest", "next");
  assert.equal(next.trackId, "song2");
  assert.equal(next.positionMs, 0);
  assert.equal(next.isPlaying, true);
  assert.equal(next.sequence, 2);
  assert.deepEqual(ride.events.at(-1), { type: "command_accepted", command: next });
});

test("Next wraps to the first song and keeps a paused ride paused", t => {
  const ride = setup(t);
  ride.rooms.reportTracks(ride.id, "host", [1, 2, 3].map(n => song(n).sha256));
  assert.equal(ride.command("host", "next").trackId, "song2");
  assert.equal(ride.command("host", "next").trackId, "song3");
  const first = ride.command("host", "next");
  assert.equal(first.trackId, "song1");
  assert.equal(first.isPlaying, false);
});

test("Pause uses room time, Seek stops at the end and Play restarts", t => {
  const ride = setup(t);
  ride.rooms.reportTracks(ride.id, "host", [song(1).sha256]);
  const play = ride.command("host", "play");
  assert.equal(play.executeAtRoomMs, 1_400);
  ride.wait(2_000);
  const pause = ride.command("host", "pause");
  assert.equal(pause.executeAtRoomMs, 3_400);
  assert.equal(pause.positionMs, 2_000);
  assert.equal(pause.isPlaying, false);

  ride.command("host", "play");
  const end = ride.rooms.submitCommand(ride.id, "host", {
    sessionId: ride.id, actorId: "host", epoch: 1, action: "seek", positionMs: 90_000,
  });
  assert.equal(end.positionMs, 60_000);
  assert.equal(end.isPlaying, false);
  const restart = ride.command("host", "play");
  assert.equal(restart.positionMs, 0);
  assert.equal(restart.isPlaying, true);
});

test("a rider takes over after ten silent seconds, and the old host returns as a rider", t => {
  const ride = setup(t);
  ride.join("guest");
  ride.wait(9_000);
  ride.rooms.heartbeat(ride.id, "guest");
  assert.equal(ride.latest().hostId, "host");
  ride.wait(1_000);
  ride.rooms.heartbeat(ride.id, "guest");
  assert.equal(ride.latest().hostId, "guest");
  assert.equal(ride.latest().epoch, 2);

  ride.rooms.resumeRoom(ride.id, "host", proof("host"));
  assert.equal(ride.latest().hostId, "guest");
  assert.throws(() => ride.rooms.endRoom(ride.id, "host", 2), code("forbidden"));
  assert.throws(() => ride.command("host", "pause", 1), code("stale_epoch"));
});

test("only the host ends the ride, and nobody can rejoin it", t => {
  const ride = setup(t);
  ride.join("guest");
  assert.throws(() => ride.rooms.endRoom(ride.id, "guest", 1), code("forbidden"));
  ride.rooms.endRoom(ride.id, "host", 1);
  assert.equal(ride.events.at(-1).type, "room_closed");
  assert.throws(() => ride.rooms.resumeRoom(ride.id, "guest", proof("guest")), code("room_closed"));
  assert.throws(() => ride.join("late"), code("invalid_invite"));
});

test("only the host removes a song, and the others stay ready", t => {
  const ride = setup(t);
  ride.join("guest");
  ride.rooms.reportTracks(ride.id, "guest", [song(1).sha256, song(3).sha256]);
  assert.throws(() => ride.rooms.removeQueueTrack(ride.id, "guest", 1, 0, "song2"), code("forbidden"));
  assert.throws(() => ride.rooms.removeQueueTrack(ride.id, "host", 1, 0, "song1"), code("queue_busy"));
  ride.rooms.removeQueueTrack(ride.id, "host", 1, 0, "song2");
  assert.deepEqual(ride.latest().queue.map(track => track.id), ["song1", "song3"]);
  assert.equal(ride.latest().currentTrackId, "song1");
  assert.equal(ride.latest().sequence, 1);
  assert.deepEqual(ride.latest().readyTrackIndexes.guest, [0, 1]);
});

test("one address cannot use up every ride slot", t => {
  t.mock.method(performance, "now", () => 1000);
  const rooms = new RoomManager(() => {});
  const create = (n, address) => rooms.createRoom("host" + n, "online", undefined, [], proof("host" + n), address);
  let n = 0;
  for (; n < 8; n++) create(n, "10.0.0.1");
  assert.throws(() => create(n, "10.0.0.1"), code("server_busy"));
  const first = create(++n, "10.0.0.2");
  rooms.endRoom(first.snapshot.sessionId, "host" + n, 1);
  // Other addresses share the remaining slots, up to 100 rides in total.
  for (let rides = 8; rides < 100; rides++) create(++n, "10.0.1." + Math.floor(rides / 8));
  assert.throws(() => create(++n, "10.0.0.99"), code("server_busy"));
});
