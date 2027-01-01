// Start here for the browser player. This file runs the page in index.html.
// It uses room.js (ride connection), files.js (reading songs), invites.js (links and
// QR), music.js (built-in songs) and art.js (covers).
// Two modes: alone, when "ride" is null and the buttons control the music directly,
// and in a ride, when the buttons only ask the server and applyTimeline() follows
// the answer.

import { RideRoom } from "./room.js";
import { readInvite, showShare, takeInvite } from "./invites.js";
import { starterTracks } from "./music.js";
import { sleeve, drawRoute } from "./art.js";
import { readSong, hashBlob } from "./files.js";

// $("play") is a short way to get the element with id="play" from index.html.
const $ = id => document.getElementById(id);
const audio = $("audio");
const modal = $("modal");
// library: the songs in this tab, by fingerprint (sha256). chosen: the ticked ones.
const library = new Map();
const covers = new Map();
const chosen = new Set();
// ride: the newest state from room.js. selected: the song chosen when listening alone.
// localSource: the song that is loaded in the <audio> element right now.
let ride = null;
let selected = null;
let localSource = null;
let pending, toastTimer, completed, playbackToken = 0;
let seeking = false, disabledByBrowser = false, loading = false, dialogMode = "";
let assignedArt = 0;
const room = new RideRoom({ onState: syncState, onNotice: notice, onClose: closeRide });
const current = () => ride ? ride.snapshot.queue.find(t => t.id === ride.snapshot.currentTrackId) : library.get(selected);
const queue = () => ride ? ride.snapshot.queue : [...library.values()];
const isHost = () => ride?.snapshot.hostId === ride?.participantId && !!ride;
// Changes with every new command, so we can tell "the same moment" from a new one.
const sequenceKey = () => ride ? [ride.snapshot.sessionId, ride.snapshot.epoch, ride.snapshot.sequence, ride.snapshot.currentTrackId].join("/") : null;
const time = ms => {
  const s = Math.floor(Math.max(0, ms) / 1000);
  return Math.floor(s / 60) + ":" + String(s % 60).padStart(2, "0");
};
const count = (n, unit) => n + " " + unit + (n === 1 ? "" : "s");

function icon(button, glyph, label) {
  button.querySelector("use").setAttribute("href", "#i-" + glyph);
  button.setAttribute("aria-label", label);
  button.title = label;
}

function notice(message) {
  clearTimeout(toastTimer);
  $("toast").textContent = message;
  $("toast").hidden = !message;
  toastTimer = setTimeout(() => $("toast").hidden = true, 5600);
}

function printFor(index) {
  if (!covers.has(index)) {
    const art = sleeve(index);
    const small = document.createElement("canvas");
    small.width = small.height = 112;
    small.getContext("2d").drawImage(art, 80, 0, 740, 740, 0, 0, 112, 112);
    covers.set(index, { art, thumb: small.toDataURL("image/jpeg", .91) });
  }
  return covers.get(index);
}

function showArt(index) {
  const cover = $("cover");
  if (cover.dataset.index === String(index)) return;
  cover.dataset.index = index;
  cover.getContext("2d").drawImage(printFor(index).art, 0, 0);
}

function paintWave(fraction) {
  const canvas = $("wave");
  const dpr = Math.min(2, window.devicePixelRatio);
  const width = Math.round(canvas.clientWidth * dpr);
  const height = Math.round(canvas.clientHeight * dpr);
  if (canvas.width !== width || canvas.height !== height) {
    canvas.width = width;
    canvas.height = height;
  }
  const peaks = library.get(current()?.sha256)?.peaks;
  const ctx = canvas.getContext("2d");
  ctx.clearRect(0, 0, width, height);
  if (!peaks?.length) {
    ctx.fillStyle = "#505050";
    ctx.fillRect(0, height / 2, width, dpr * 3);
    ctx.fillStyle = "#ffb25f";
    ctx.fillRect(0, height / 2, width * fraction, dpr * 3);
    return;
  }
  const pitch = width / peaks.length;
  ctx.lineWidth = Math.max(1, pitch * .54);
  ctx.lineCap = "round";
  peaks.forEach((peak, i) => {
    const x = pitch * (i + .5);
    const size = Math.max(.03, peak ** 2) * height * .44;
    ctx.strokeStyle = x <= width * fraction ? "#ffb25f" : "#797979";
    ctx.beginPath();
    ctx.moveTo(x, height / 2 - size);
    ctx.lineTo(x, height / 2 + size);
    ctx.stroke();
  });
}

function progress() {
  const track = current();
  const length = track?.durationMs ?? 0;
  const pos = track && localSource === track.sha256 ? Math.min(length, audio.currentTime * 1000) : 0;
  const part = seeking ? Number($("scrub").value) / 1000 : length ? pos / length : 0;
  if (!seeking) $("scrub").value = Math.round(part * 1000);
  const elapsed = time(length * part);
  $("elapsed").textContent = elapsed;
  $("duration").textContent = length ? time(length) : "—";
  $("scrub").setAttribute("aria-valuetext", elapsed + " of " + time(length));
  paintWave(part);
}

// The riders who have this song.
function matches(track) {
  const state = ride.snapshot;
  const index = state.queue.findIndex(item => track.id === item.id);
  return state.participantIds.filter(id => state.readyTrackIndexes?.[id]?.includes(index));
}

// Turns buttons on or off to fit the current state.
function controls() {
  const playing = ride ? ride.snapshot.isPlaying && completed !== sequenceKey() : !audio.paused;
  const track = current();
  const unavailable = !track || (ride && !ride.connected);
  const allReady = !ride || (track && matches(track).length === ride.snapshot.participantIds.length);
  icon($("play"), playing ? "pause" : "play", playing ? "Pause" : "Play");
  icon($("prev"), "back", ride ? "Restart current track" : "Previous track");
  $("play").disabled = unavailable || (!playing && !allReady);
  $("prev").disabled = unavailable;
  $("next").disabled = unavailable || queue().length < 2;
  $("scrub").disabled = unavailable || !library.has(track?.sha256);
  $("create").disabled = !library.size || loading;
  $("join").disabled = loading;
  $("add").disabled = loading;
  $("enable").hidden = !(disabledByBrowser && track && library.has(track.sha256));
  document.body.classList.toggle("playing", !audio.paused && !audio.ended);
}

function drawQueue() {
  const tracks = queue();
  $("queueTitle").textContent = ride ? "Ride queue" : "Your queue";
  $("stats").textContent = count(tracks.length, "track") + " · " + time(tracks.reduce((n,t) => n + t.durationMs, 0));
  $("empty").hidden = tracks.length > 0;
  const rows = tracks.map(track => {
    const local = library.get(track.sha256);
    const active = current()?.id === track.id;
    const row = document.createElement("li");
    row.classList.toggle("current", active);
    const song = document.createElement("button");
    song.className = "song";
    song.innerHTML = '<img alt=""><span class="songCopy"><strong></strong><small></small></span>';
    song.querySelector("img").src = printFor(local?.art ?? 3).thumb;
    song.querySelector("strong").textContent = track.title;
    song.querySelector("small").textContent = ride
      ? (local ? matches(track).length + " of " + ride.snapshot.participantIds.length + " ready" : "Add a matching file")
      : track.artist;
    song.title = track.title;
    song.disabled = !!ride && !!local && !active;
    song.onclick = () => {
      if (!local) return $("picker").click();
      if (active) return $("play").click();
      if (!ride) selectLocal(track.sha256, true);
    };
    if (active) song.setAttribute("aria-current", "true");
    row.append(song);
    if (active) {
      const eq = document.createElement("span");
      eq.className = "eq";
      eq.innerHTML = "<i></i><i></i><i></i><i></i>";
      eq.setAttribute("aria-hidden", "true");
      row.append(eq);
    }
    const duration = document.createElement("span");
    duration.className = "songTime";
    duration.textContent = time(track.durationMs);
    row.append(duration);
    if (!ride || (isHost() && ride.connected && !active && !ride.snapshot.isPlaying)) {
      const remove = document.createElement("button");
      remove.className = "icon";
      remove.innerHTML = '<svg><use href="#i-close"/></svg>';
      icon(remove, "close", "Remove " + track.title + " from queue");
      remove.onclick = () => {
        if (ride) room.remove(track.id);
        else {
          if (active) selectLocal(tracks.find(t => t.id !== track.id)?.sha256 ?? null, false);
          library.delete(track.sha256);
          chosen.delete(track.sha256);
          URL.revokeObjectURL(local.url);
          render();
        }
      };
      row.append(remove);
    }
    return row;
  });
  $("list").replaceChildren(...rows);
}

// Redraws the page from the current state. Call it after anything changes.
function render() {
  const track = current();
  $("song").textContent = track?.title ?? "Choose a track";
  $("song").title = track?.title ?? "";
  $("artist").textContent = track?.artist || (track ? "Local file" : "Add music to your queue");
  showArt(library.get(track?.sha256)?.art ?? 3);
  $("solo").hidden = !!ride;
  $("group").hidden = !ride;
  $("mode").classList.toggle("live", !!ride?.connected);
  $("modeText").textContent = !ride ? "Listening solo" : ride.connected ? "In a ride" : "Reconnecting…";
  if (ride) {
    const ids = ride.snapshot.participantIds;
    const ready = track ? matches(track) : [];
    $("groupTitle").textContent = count(ids.length, "rider");
    $("exit").textContent = isHost() && ride.connected ? "End ride" : "Leave ride";
    $("code").textContent = ride.inviteCode;
    $("shareRide").disabled = !ride.connected || !ride.inviteCode;
    if (!ride.connected) $("shareDialog").close();
    $("readiness").textContent = !ride.connected ? "Offline. Reconnecting to the ride…" :
      !track ? "The host hasn’t added music yet." :
      !library.has(track.sha256) ? "Add the same file to listen with the group." :
      ready.length === ids.length ? "Everyone has the current track." :
      "Waiting for " + count(ids.length - ready.length, "rider") + " to add this track.";
    $("members").replaceChildren(...ids.map(id => {
      const member = document.createElement("span");
      member.className = "member" + (ready.includes(id) ? " ready" : "");
      const name = id === ride.participantId ? "You" : "Rider " + id.slice(0, 4);
      member.textContent = name + (id === ride.snapshot.hostId ? " · Host" : "") + (ready.includes(id) ? "" : " · Waiting");
      return member;
    }));
  }
  drawQueue();
  controls();
  progress();
}

function source(hash) {
  const file = library.get(hash);
  if (localSource === (file?.sha256 ?? null)) return;
  audio.pause();
  localSource = file?.sha256 ?? null;
  if (file) audio.src = file.url;
  else audio.removeAttribute("src");
  audio.load();
}

// Browsers can refuse to play until the person taps something. Then we show the
// "enable" button. The token stops an old, slow play() from changing newer state.
async function playAudio() {
  const token = playbackToken;
  try {
    await audio.play();
    if (token === playbackToken) disabledByBrowser = false;
  } catch (e) {
    if (token !== playbackToken || e.name === "AbortError") return;
    disabledByBrowser = e.name === "NotAllowedError";
    if (!disabledByBrowser) notice("This browser couldn’t play that track. Try another file.");
  }
  controls();
}

function selectLocal(hash, play) {
  ++playbackToken;
  selected = hash;
  disabledByBrowser = false;
  source(hash);
  render();
  if (play && hash) playAudio();
}

function skip(delta) {
  if (ride) return delta > 0 ? room.command("next") : room.command("seek", 0);
  const tracks = queue();
  if (!tracks.length) return;
  if (delta < 0 && (audio.currentTime > 3 || tracks.length === 1)) {
    audio.currentTime = 0;
    return;
  }
  const index = tracks.findIndex(t => t.sha256 === selected);
  selectLocal(tracks[(index + delta + tracks.length) % tracks.length].sha256, !audio.paused || audio.ended);
}

// The heart of listening together: put this browser at the group's position.
// 1. If the command is for a later moment, wait until then.
// 2. Work out where the song should be now.
// 3. Jump there only if we are too far off, because a jump can be heard.
function applyTimeline() {
  if (!ride?.connected) return;
  clearTimeout(pending);
  const track = current();
  const {snapshot, anchorMs} = ride;
  const delay = anchorMs - room.now();
  if (delay > 0) {
    pending = setTimeout(applyTimeline, delay);
    return;
  }
  if (!track || !library.has(track.sha256)) {
    source(null);
    return;
  }
  source(track.sha256);
  // -delay is how long ago the command ran, so the song has moved on by that much.
  const target = Math.min(track.durationMs, snapshot.positionMs + (snapshot.isPlaying ? Math.max(0, -delay) : 0));
  const shouldPlay = snapshot.isPlaying && target < track.durationMs && completed !== sequenceKey();
  if (!shouldPlay) audio.pause();
  if (completed === sequenceKey() && snapshot.isPlaying) return;
  if (Math.abs(audio.currentTime * 1000 - target) > (shouldPlay ? 220 : 35)) {
    audio.currentTime = target / 1000;
  }
  if (shouldPlay && audio.paused && !disabledByBrowser) playAudio();
  progress();
}

// room.js calls this with every ride update.
function syncState(next) {
  const prev = sequenceKey();
  ride = next;
  if (prev !== sequenceKey()) ++playbackToken;
  clearTimeout(pending);
  if (next.connected) {
    room.report([...library.keys()]);
    applyTimeline();
  }
  render();
}

function closeRide(message) {
  ++playbackToken;
  clearTimeout(pending);
  selected = localSource ?? library.keys().next().value ?? null;
  ride = null;
  completed = null;
  disabledByBrowser = false;
  audio.pause();
  source(selected);
  if (modal.open) modal.close();
  $("shareDialog").close();
  $("code").textContent = "";
  render();
  notice(message);
}

// One window, four uses: create, join, exit and help.
function showDialog(mode, invite = "") {
  dialogMode = mode;
  const end = mode === "exit" && isHost() && ride.connected;
  const details = {
    create: ["Create a ride", "Choose what to play. Riders see the track names and need matching copies on their devices.", "Create ride"],
    join: ["Join a ride", invite
      ? "Your friend invited you to a ride on " + location.host + ". Join only if you trust the sender."
      : "Enter the code or link your friend shared. You can add missing songs after you join.", "Join ride"],
    exit: end ? ["End this ride?", "This closes the room for everyone.", "End ride"] :
      ["Leave this ride?", "This device will leave the group. Other riders may keep listening.", "Leave ride"],
    help: ["Listening with friends", "Choose Create ride and Share QR. Friends scan with their phone camera and confirm Join ride. You can also share a private code or link. For local rides, open RideSync Wi-Fi.cmd first and use the same trusted network.\n\nThe three RideSync Sessions tracks are built in. For your own songs, each rider adds the same file. Your browser keeps the music in this tab until you close or reload it.\n\nEach rider can play, pause, seek and skip for everyone. Volume only changes on your device.", "Got it"],
  }[mode];
  $("modalTitle").textContent = details[0];
  $("description").textContent = details[1];
  $("submit").textContent = details[2];
  $("submit").disabled = false;
  $("options").replaceChildren();
  $("formError").hidden = true;
  $("codeField").hidden = mode !== "join";
  $("invite").required = mode === "join";
  $("invite").value = invite;
  if (mode === "create") {
    const tracks = queue();
    const i = Math.max(0, tracks.findIndex(t => t.sha256 === selected));
    const ordered = tracks.slice(i).concat(tracks.slice(0, i));
    for (const track of ordered) {
      const label = document.createElement("label");
      const input = document.createElement("input");
      input.type = "checkbox";
      input.value = track.sha256;
      input.checked = chosen.has(input.value);
      label.append(input, track.title);
      $("options").append(label);
    }
  }
  modal.showModal();
  if (invite) $("submit").focus();
  else if (mode === "join") $("invite").focus();
}

$("form").onsubmit = async event => {
  event.preventDefault();
  if ($("submit").disabled) return;
  if (dialogMode === "help") return modal.close();
  if (dialogMode === "exit") {
    modal.close();
    if (!ride) return;
    if (isHost() && ride.connected && $("submit").textContent === "End ride") room.end();
    else room.leave();
    return;
  }
  $("submit").disabled = true;
  $("dismiss").disabled = true;
  $("formError").hidden = true;
  try {
    if (dialogMode === "create") {
      const hashes = [...$("options").querySelectorAll("input:checked")].map(node => node.value);
      if (!hashes.length) throw new Error("Choose at least one track.");
      if (hashes.length > 100) throw new Error("Choose up to 100 tracks.");
      chosen.clear();
      hashes.forEach(hash => chosen.add(hash));
      await room.create(hashes.map(hash => library.get(hash)));
    } else await room.join(readInvite($("invite").value));
    modal.close();
  } catch (e) {
    $("formError").hidden = false;
    $("formError").textContent = e.message;
  } finally {
    $("submit").disabled = false;
    $("dismiss").disabled = false;
  }
};
modal.oncancel = event => { if ($("submit").disabled) event.preventDefault(); };
modal.onclose = () => { $("invite").value = ""; };
$("dismiss").onclick = () => modal.close();
$("openPhone").onclick = () => showShare();
$("shareRide").onclick = () => {
  if (ride?.connected && ride.inviteCode) showShare(ride.inviteCode);
};
for (const mode of ["create", "join", "help", "exit"]) $(mode).onclick = () => showDialog(mode);
$("copy").onclick = async () => {
  try {
    await navigator.clipboard.writeText(ride.inviteCode);
    notice("Invite code copied.");
  } catch {
    const range = document.createRange();
    range.selectNodeContents($("code"));
    const selection = window.getSelection();
    selection.removeAllRanges();
    selection.addRange(range);
    notice("Invite selected. Use Copy to share it.");
  }
};

// Adds a song to the library, unless exactly the same file is already there.
async function register(song, original = false) {
  const sha256 = await hashBlob(song.blob);
  if (library.has(sha256)) return false;
  const track = {
    id: sha256, sha256, title: song.title.slice(0, 256), artist: song.artist.slice(0, 256),
    durationMs: song.durationMs, fileSizeBytes: song.blob.size, url: URL.createObjectURL(song.blob),
    peaks: song.peaks, art: original ? assignedArt++ : parseInt(sha256.slice(0, 2), 16) % 4,
  };
  library.set(sha256, track);
  chosen.add(sha256);
  return true;
}

async function importFiles(files) {
  if (loading || !files.length) return;
  loading = true;
  controls();
  let first;
  const failures = [];
  for (const file of files) {
    try {
      if (library.size >= 100) throw new Error("Your queue is full. Remove a track first.");
      notice("Opening " + file.name + "…");
      const song = await readSong(file);
      if (!await register(song)) throw new Error(file.name + " is already in your queue.");
      const hash = [...library.keys()].at(-1);
      first ??= hash;
      if (ride) {
        room.report([...library.keys()]);
        applyTimeline();
        render();
      }
    } catch (error) { failures.push(error.message); }
  }
  loading = false;
  if (!ride && first && audio.paused) selectLocal(first, false);
  else render();
  if (failures.length) notice(failures[0] + (failures.length > 1 ? " (" + failures.length + " skipped)" : ""));
  else if (ride && !ride.snapshot.queue.some(t => t.sha256 === first)) notice("Added locally. The first file doesn’t match a song in this ride.");
  else notice(count(files.length, "track") + " added on this device.");
}

$("add").onclick = () => $("picker").click();
$("picker").onchange = () => {
  const files = [...$("picker").files];
  $("picker").value = "";
  importFiles(files);
};
window.addEventListener("dragover", event => event.preventDefault());
window.addEventListener("drop", event => {
  event.preventDefault();
  if (!modal.open) importFiles([...event.dataTransfer.files]);
});
$("play").onclick = () => {
  if (ride) {
    const playing = ride.snapshot.isPlaying && completed !== sequenceKey();
    room.command(playing ? "pause" : "play");
  } else if (audio.paused) playAudio();
  else audio.pause();
};
$("enable").onclick = () => {
  disabledByBrowser = false;
  if (ride) applyTimeline();
  else playAudio();
  controls();
};
$("prev").onclick = () => skip(-1);
$("next").onclick = () => skip(1);
$("scrub").oninput = () => { seeking = true; progress(); };
$("scrub").onchange = () => {
  const ms = Math.round(current().durationMs * Number($("scrub").value) / 1000);
  seeking = false;
  if (ride) room.command("seek", ms);
  else audio.currentTime = ms / 1000;
};
$("scrub").onpointercancel = () => { seeking = false; progress(); };
$("volume").oninput = () => {
  audio.muted = false;
  audio.volume = Number($("volume").value) / 100;
};
$("mute").onclick = () => {
  if (audio.volume === 0) {
    audio.volume = .6;
    audio.muted = false;
  } else audio.muted = !audio.muted;
};
audio.onvolumechange = () => {
  const silent = audio.muted || audio.volume === 0;
  icon($("mute"), silent ? "muted" : "sound", silent ? "Unmute this device" : "Mute this device");
  $("volume").value = audio.muted ? 0 : Math.round(audio.volume * 100);
};
audio.volume = .6;
if (audio.volume === 1) $("volume").hidden = true;
audio.ontimeupdate = progress;
audio.onplay = audio.onpause = controls;
audio.onended = () => {
  if (ride) {
    if (localSource === current()?.sha256 && room.now() >= ride.anchorMs) completed = sequenceKey();
    controls();
  } else {
    const tracks = queue();
    const i = tracks.findIndex(t => t.sha256 === selected);
    if (i >= 0 && i < tracks.length - 1) selectLocal(tracks[i + 1].sha256, true);
    else controls();
  }
};
document.addEventListener("visibilitychange", () => { if (!document.hidden) applyTimeline(); });
document.addEventListener("keydown", event => {
  if (modal.open || $("shareDialog").open || event.target !== document.body || event.repeat || event.code !== "Space") return;
  event.preventDefault();
  $("play").click();
});
window.addEventListener("resize", progress);
setInterval(() => {
  if (ride?.connected && !seeking && room.now() >= ride.anchorMs && ride.snapshot.isPlaying) applyTimeline();
}, 2000);

function offerInvite(code) {
  if (code === null) return;
  if (!code) return notice("This invite link is incomplete. Ask your friend for a new one.");
  if (ride) return notice("Leave the current ride before opening another invite.");
  if (loading || modal.open || $("shareDialog").open) {
    return notice("Finish the current action, then open the invite again.");
  }
  showDialog("join", code);
}
window.addEventListener("hashchange", () => offerInvite(takeInvite()));

// Runs once when the page opens.
async function init() {
  const startupInvite = takeInvite();
  loading = true;
  $("add").disabled = $("join").disabled = true;
  drawRoute($("route"));
  showArt(0);
  try {
    for (const song of await starterTracks()) await register(song, true);
  } catch {
    notice("Built-in music is unavailable. You can still add your own songs.");
  } finally {
    loading = false;
    selectLocal(library.keys().next().value ?? null, false);
    offerInvite(startupInvite);
  }
}
init();
