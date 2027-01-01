// Reads songs from the listener's computer: the title, length, the picture of the
// sound wave and the SHA-256 fingerprint. app.js uses readSong and hashBlob.
// Two files with the same fingerprint are exactly the same file. That is how a
// ride checks that everyone has the same song without uploading it.

const MiB = 1024 * 1024;

// Keep imports bounded even if several files are selected together.
let pending = Promise.resolve();
function inSequence(work) {
  const result = pending.then(work);
  pending = result.then(() => {}, () => {});
  return result;
}

async function withTimeout(work, ms) {
  let timer;
  try {
    const timeout = new Promise((_, reject) => {
      timer = setTimeout(() => reject(new Error("File read timed out.")), ms);
    });
    return await Promise.race([work, timeout]);
  } finally {
    clearTimeout(timer);
  }
}

const readBytes = blob => withTimeout(blob.arrayBuffer(), 15_000);
const hex = words => Array.from(words, n => n.toString(16).padStart(2 * words.BYTES_PER_ELEMENT, "0")).join("");

// Web Crypto needs the entire input in memory. For larger files and HTTP
// LAN pages, compute the same SHA-256 fingerprint one chunk at a time.
export async function hashBlob(blob) {
  return inSequence(async () => {
    try {
      if (globalThis.crypto?.subtle && blob.size <= 16 * MiB) {
        const digest = await crypto.subtle.digest("SHA-256", await readBytes(blob));
        return hex(new Uint8Array(digest));
      }
      return await hashChunks(blob);
    } catch {
      throw new Error(`Could not read ${blob.name || "the song"}. Select the file again.`);
    }
  });
}

// From here to hashChunks is the standard SHA-256 recipe, with its fixed numbers.
// You can treat it as a box: bytes go in, a fingerprint comes out. It is only here
// because browsers turn off their built-in version on plain http:// pages.
const constants = new Uint32Array([
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
]);

const rotate = (word, bits) => (word >>> bits) | (word << (32 - bits));

function compress(data, state, w) {
  for (let at = 0; at < data.byteLength; at += 64) {
    for (let i = 0; i < 16; i++) w[i] = data.getUint32(at + i * 4);
    for (let i = 16; i < 64; i++) {
      const x = w[i - 15], y = w[i - 2];
      const s0 = rotate(x, 7) ^ rotate(x, 18) ^ (x >>> 3);
      const s1 = rotate(y, 17) ^ rotate(y, 19) ^ (y >>> 10);
      w[i] = w[i - 16] + s0 + w[i - 7] + s1;
    }
    let a = state[0], b = state[1], c = state[2], d = state[3];
    let e = state[4], f = state[5], g = state[6], h = state[7];
    for (let i = 0; i < 64; i++) {
      const sum1 = rotate(e, 6) ^ rotate(e, 11) ^ rotate(e, 25);
      const choice = (e & f) ^ (~e & g);
      const first = (h + sum1 + choice + constants[i] + w[i]) | 0;
      const sum0 = rotate(a, 2) ^ rotate(a, 13) ^ rotate(a, 22);
      const majority = (a & b) ^ (a & c) ^ (b & c);
      h = g; g = f; f = e; e = (d + first) | 0;
      d = c; c = b; b = a; a = (first + sum0 + majority) | 0;
    }
    state[0] += a; state[1] += b; state[2] += c; state[3] += d;
    state[4] += e; state[5] += f; state[6] += g; state[7] += h;
  }
}

async function hashChunks(blob) {
  const state = new Uint32Array([
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
  ]);
  const schedule = new Uint32Array(64);
  const chunkSize = 256 * 1024;
  const remaining = blob.size % 64;
  const tail = new Uint8Array(remaining < 56 ? 64 : 128);
  for (let offset = 0; offset < blob.size; offset += chunkSize) {
    const chunk = await readBytes(blob.slice(offset, offset + chunkSize));
    const full = chunk.byteLength - chunk.byteLength % 64;
    compress(new DataView(chunk, 0, full), state, schedule);
    if (full < chunk.byteLength) tail.set(new Uint8Array(chunk, full));
  }
  // Append a single set bit, zeros, then the original bit count in big endian.
  tail[remaining] = 0x80;
  const final = new DataView(tail.buffer);
  final.setUint32(tail.length - 8, Math.floor(blob.size / 0x20000000));
  final.setUint32(tail.length - 4, blob.size * 8);
  compress(final, state, schedule);
  return hex(state);
}

// Lets the browser open the file just far enough to learn how long it is.
async function durationOf(file) {
  const audio = new Audio();
  const url = URL.createObjectURL(file);
  try {
    const metadata = new Promise((resolve, reject) => {
      audio.onloadedmetadata = audio.ondurationchange = () => {
        const ms = Math.round(audio.duration * 1000);
        if (Number.isSafeInteger(ms) && ms > 0) resolve(ms);
      };
      audio.onerror = () => reject(new Error("Unsupported audio."));
      audio.preload = "metadata";
      audio.src = url;
      audio.load();
    });
    return await withTimeout(metadata, 12_000);
  } catch {
    throw new Error(`This browser could not read ${file.name}. Try a playable MP3 or WAV copy.`);
  } finally {
    audio.onerror = audio.onloadedmetadata = audio.ondurationchange = null;
    audio.removeAttribute("src");
    audio.load();
    URL.revokeObjectURL(url);
  }
}

// Finds the loudest point in each of 100 slices of the song, for the wave picture.
async function waveform(file, durationMs) {
  // Preview decoding expands compressed songs to PCM. Limit its size, and
  // keep the original playable file even if this optional decoder fails.
  if (!globalThis.OfflineAudioContext || file.size > 8 * MiB || durationMs > 240_000) return null;
  try {
    const context = new OfflineAudioContext(1, 1, 16000);
    const audio = await withTimeout(context.decodeAudioData(await readBytes(file)), 6000);
    const peaks = Array(100).fill(0);
    for (let channel = 0; channel < audio.numberOfChannels; channel++) {
      const data = audio.getChannelData(channel);
      for (let bin = 0; bin < peaks.length; bin++) {
        const end = Math.floor((bin + 1) * data.length / peaks.length);
        let value = peaks[bin];
        for (let i = Math.floor(bin * data.length / peaks.length); i < end; i++) {
          value = Math.max(value, Math.abs(data[i]));
        }
        peaks[bin] = value;
      }
    }
    const max = Math.max(...peaks) || 1;
    return peaks.map(value => value / max);
  } catch {
    return null;
  }
}

export async function readSong(file) {
  if (!file.size) throw new Error(`${file.name} is empty.`);
  if (!file.type.startsWith("audio/") && !/\.(mp3|m4a|aac|wav|flac|ogg|oga|opus)$/i.test(file.name)) {
    throw new Error(`Select an audio file instead of ${file.name}.`);
  }
  return inSequence(async () => {
    const stem = file.name.replace(/\.[^.]+$/, "").replaceAll("_", " ").trim();
    // "Artist - Title.mp3" becomes an artist and a title.
    const parts = stem.match(/^(.+?)\s+[-–—]\s+(.+)$/);
    const title = (parts?.[2] || stem || "Untitled song").slice(0, 256);
    const artist = (parts?.[1] || "Local file").slice(0, 256);
    const durationMs = await durationOf(file);
    const peaks = await waveform(file, durationMs);
    return { title, artist, durationMs, blob: file, peaks };
  });
}
