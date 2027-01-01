// Checks src/player/energy.js, which makes the page move with the music.

import { test } from "node:test";
import assert from "node:assert/strict";
import { blueHour, energyAt, firstLight, switchbacks } from "../src/player/energy.js";

test("music levels cover each whole song and blend between samples", () => {
  // Same durations as src/player/sessions.js, which Node can't import because of its audio files.
  for (const [samples, seconds] of [[firstLight, 57.6], [switchbacks, 51.2], [blueHour, 64]]) {
    assert.equal(samples.length, Math.round(seconds * 10) * 8);
    assert.match(samples, /^[0-9a-z]+$/);
  }

  const quietThenLoud = "0".repeat(8) + "z".repeat(8);
  assert.deepEqual(energyAt(quietThenLoud, 0), Array(8).fill(0));
  assert.deepEqual(energyAt(quietThenLoud, .05), Array(8).fill(.5));
  assert.deepEqual(energyAt(quietThenLoud, 99), Array(8).fill(1));
  assert.deepEqual(energyAt(quietThenLoud, -1), Array(8).fill(0));
});
