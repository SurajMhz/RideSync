// Makes the three built-in songs with code, so no music files have to be shipped.
// Used by app.js, and by server/render-sessions.mjs for the phone app's copies.
// A digital sound is a long list of numbers, here 24,000 for each second.
// How it works: renderNote makes one note, drumKit makes the drums, renderSong adds
// them together in time, and encodeWav packs the numbers into a .wav file.

// Original four-bar phrases. Each chord starts with its bass note (MIDI).
// Melody pairs are sixteenth-note offsets and pitches within that bar.
const songs = [
  {
    title: "First Light", bpm: 100, swing: 0.08,
    chords: [[43, 54, 57, 59, 62], [38, 54, 57, 61, 64], [45, 52, 59, 61, 66], [35, 54, 57, 62, 66]],
    melody: [
      [2, 74, 5, 78, 9, 81, 14, 83], [0, 81, 6, 76, 10, 78],
      [2, 73, 5, 76, 8, 78, 11, 76, 14, 73], [1, 74, 6, 71, 12, 69],
    ],
    kicks: [0, 6, 8, 11], snares: [4, 12], bass: [0, 0, 6, 7, 10, 12],
  },
  {
    title: "Switchbacks", bpm: 112.5, swing: 0.03,
    chords: [[40, 55, 59, 62, 66], [36, 52, 55, 59, 62], [45, 55, 59, 60, 64], [38, 54, 57, 59, 64]],
    melody: [
      [0, 71, 3, 76, 6, 79, 10, 78, 13, 76], [2, 74, 4, 71, 7, 67, 10, 71, 14, 74],
      [0, 76, 3, 72, 6, 71, 10, 69, 13, 72], [2, 71, 6, 69, 9, 66, 12, 69, 15, 74],
    ],
    kicks: [0, 4, 8, 12], snares: [4, 12], bass: [0, 0, 3, 12, 6, 7, 10, 0, 14, 12],
  },
  {
    title: "Blue Hour", bpm: 90, swing: 0.19,
    chords: [[41, 53, 57, 60, 64], [40, 55, 59, 62, 64], [45, 55, 59, 60, 64], [43, 52, 57, 59, 62]],
    melody: [
      [0, 76, 7, 72, 10, 69], [3, 71, 6, 74, 13, 67],
      [0, 69, 5, 72, 8, 76, 14, 79], [1, 76, 4, 74, 10, 71, 15, 72],
    ],
    kicks: [0, 7, 10], snares: [8], bass: [0, 0, 7, 7, 11, 0],
  },
];

// Numbers for each second of sound.
const rate = 24000;
// The lowest octave, C to B, in hertz. Going up one octave doubles the number.
const frequencies = [16.3516, 17.3239, 18.354, 19.4454, 20.6017, 21.8268,
  23.1247, 24.4997, 25.9565, 27.5, 29.1352, 30.8677];

// Arithmetic-only oscillator and envelopes keep WAV hashes consistent across
// JavaScript engines, including platforms with different math libraries.
const wave = Float32Array.from({ length: 4096 }, (_, i) => {
  const x = (i < 2048 ? i : i - 4096) / 2048;
  const y = 4 * x * (1 - Math.abs(x));
  return y + 0.225 * (y * Math.abs(y) - y);
});
const sine = phase => wave[phase & 4095];

function renderNote(voice, note, step) {
  const frequency = frequencies[note % 12] * (1 << (Math.floor(note / 12) - 1));
  const speed = frequency * 4096 / rate;
  const length = { pad: 19, bass: 5, bell: 8 }[voice] * step;
  const data = new Float32Array(length);
  for (let i = 0; i < length; i++) {
    const phase = i * speed;
    const tail = 1 - i / length;
    if (voice === "pad") {
      const level = Math.min(1, i / 2600, tail * 4) * (0.6 + 0.4 * tail);
      data[i] = level * (0.5 * sine(phase) + 0.36 * sine(phase * 1.003) + 0.14 * sine(phase * 2));
    } else if (voice === "bass") {
      const level = Math.min(1, i / 190, tail * 2.5);
      data[i] = level * (0.74 * sine(phase) + tail * (0.22 * sine(2 * phase) + 0.12 * sine(3 * phase)));
    } else {
      const level = Math.min(1, i / 120) * tail * tail;
      const shimmer = 420 * level * sine(phase * 2.002);
      data[i] = level * (0.8 * sine(phase + shimmer) + 0.2 * sine(phase * 2.006));
    }
  }
  return data;
}

function drumKit() {
  const kick = new Float32Array(9600);
  const snare = new Float32Array(6600);
  const hat = new Float32Array(2400);
  let phase = 0, bits = 0x6a1d, previous = 0, filtered = 0;
  for (let i = 0; i < kick.length; i++) {
    const drop = Math.max(0, 1 - i / 1650);
    phase += (51 + 109 * drop * drop) * 4096 / rate;
    const tail = 1 - i / kick.length;
    kick[i] = Math.min(1, i / 30) * tail * tail * sine(phase);
    // A fixed shift register supplies the noise component of both drums.
    bits = (bits >>> 1) ^ (-(bits & 1) & 0xb400);
    const noise = 2 * (bits & 1) - 1;
    filtered += 0.38 * (noise - filtered);
    if (i < snare.length) {
      const decay = 1 - i / snare.length;
      snare[i] = decay * decay * (0.68 * filtered + 0.32 * decay * sine(i * 32));
    }
    if (i < hat.length) {
      const decay = 1 - i / hat.length;
      hat[i] = decay * decay * (noise - previous) * 0.5;
    }
    previous = noise;
  }
  return { kick, snare, hat };
}

// Every song has 24 bars, and every bar has 16 small steps.
async function renderSong(song, drums) {
  const step = Math.round(15 * rate / song.bpm);
  const mix = new Float32Array(24 * 16 * step);
  const cache = new Map();
  function tone(voice, pitch) {
    const key = voice + pitch;
    if (!cache.has(key)) cache.set(key, renderNote(voice, pitch, step));
    return cache.get(key);
  }
  for (let bar = 0; bar < 24; bar++) {
    // Share note buffers across all six phrases and let the UI run between them.
    if (bar % 4 === 0) {
      await (globalThis.scheduler?.yield?.() ?? new Promise(resolve => setTimeout(resolve, 0)));
    }
    const row = bar % 4;
    const [root, ...chord] = song.chords[row];
    const melody = song.melody[row];
    const breakdown = bar >= 12 && bar < 16;
    const groove = bar >= 2 && bar < 22 && !breakdown;
    function add(sample, tick, gain, offset = 0) {
      const start = (bar * 16 + tick) * step + offset + (tick % 2 ? Math.round(step * song.swing) : 0);
      const count = Math.min(mix.length - start, sample.length);
      for (let i = 0; i < count; i++) mix[start + i] += sample[i] * gain;
    }
    chord.forEach((pitch, index) => add(tone("pad", pitch), 0, 0.115, index * 320));
    if (groove) {
      for (const tick of song.kicks) add(drums.kick, tick, tick === 0 ? 0.68 : 0.55);
      for (const tick of song.snares) add(drums.snare, tick, 0.38, 150);
      for (let i = 0; i < song.bass.length; i += 2) {
        add(tone("bass", root + song.bass[i + 1]), song.bass[i], i === 0 ? 0.39 : 0.29, 340);
      }
      if (row === 3) add(drums.snare, 15, 0.14);
    } else {
      add(tone("bass", root), 0, 0.23);
    }
    if (bar >= 1 && bar < 22) {
      for (let tick = 0; tick < 16; tick += groove ? 2 : 4) {
        add(drums.hat, tick, tick % 4 === 2 ? 0.115 : 0.064);
      }
      if (row % 2) add(drums.hat, 13, 0.053);
    }
    for (let i = 0; i < melody.length; i += 2) {
      if ((bar < 3 || bar >= 21 || breakdown) && i % 4) continue;
      const tick = melody[i];
      const bell = tone("bell", melody[i + 1] - (breakdown || bar < 3 ? 12 : 0));
      const gain = i === 0 ? 0.27 : 0.22;
      add(bell, tick, gain);
      add(bell, tick + 3, gain * 0.24);
      add(bell, tick + 6, gain * 0.09);
    }
    if ((bar >= 8 && bar < 12) || (bar >= 16 && bar < 20)) {
      chord.forEach((pitch, index) => add(tone("bell", pitch + 12), 2 + index * 4, 0.08));
    }
  }
  return encodeWav(song.title, mix);
}

// A .wav file starts with 44 bytes that describe the sound. The numbers follow.
function encodeWav(title, mix) {
  const bytes = new ArrayBuffer(44 + mix.length * 2);
  const view = new DataView(bytes);
  const tag = (at, value) => new Uint8Array(bytes, at, 4).set(new TextEncoder().encode(value));
  tag(0, "RIFF");
  view.setUint32(4, bytes.byteLength - 8, true);
  tag(8, "WAVE");
  tag(12, "fmt ");
  view.setUint32(16, 16, true);
  view.setUint16(20, 1, true);
  view.setUint16(22, 1, true);
  view.setUint32(24, rate, true);
  view.setUint32(28, rate * 2, true);
  view.setUint16(32, 2, true);
  view.setUint16(34, 16, true);
  tag(36, "data");
  view.setUint32(40, mix.length * 2, true);

  const peaks = Array(100).fill(0);
  for (let i = 0; i < mix.length; i++) {
    const fade = Math.min(1, i / 1800, (mix.length - i) / (4 * rate));
    mix[i] *= fade;
    const bin = Math.floor(100 * i / mix.length);
    peaks[bin] = Math.max(peaks[bin], Math.abs(mix[i]));
  }
  const peak = Math.max(...peaks);
  const gain = 28400 / peak;
  for (let i = 0; i < mix.length; i++) view.setInt16(44 + 2 * i, Math.round(mix[i] * gain), true);
  return {
    title, artist: "RideSync Sessions", durationMs: Math.round(mix.length * 1000 / rate),
    blob: new Blob([bytes], { type: "audio/wav" }), peaks: peaks.map(value => value / peak),
  };
}

export async function starterTracks() {
  const drums = drumKit();
  const tracks = [];
  for (const song of songs) tracks.push(await renderSong(song, drums));
  return tracks;
}
