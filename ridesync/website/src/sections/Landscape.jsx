// The hero's mountains: three ridges of bars shaped by the song's waveform, like
// the bars in the logo. They rise under the pointer and move with the music,
// while three riders' lights cross below in step. The canvas only draws dark
// bars and lights. Sky, sun and colours are CSS (hero.css), so the scene is
// already there before this script runs. Used by Hero.jsx.
import { useEffect, useRef } from "react";
import { animate } from "../player/animate";
import { energyAt } from "../player/energy";

// Back to front. Heights are shares of the scene. `peaks` is how many samples of
// the waveform span the width: fewer make broad, distant mountains.
const ridges = [
  { peaks: 7, from: 2, base: .24, range: .5, music: .2, shade: .36 },
  { peaks: 11, from: 12, base: .16, range: .36, music: .24, shade: .66 },
  { peaks: 16, from: 20, base: .1, range: .2, music: .16, shade: .94 },
];
const silence = Array(8).fill(0);

const clamp = (value) => Math.min(Math.max(value, 0), 1);
const smooth = (value) => value * value * (3 - 2 * value);
const mix = (a, b, amount) => a + (b - a) * amount;

// The waveform at a point between two samples, from 0 to 1. Straight lines
// between samples give peaks rather than waves.
function levelAt(levels, at) {
  const index = Math.floor(at);
  return mix(levels[index % levels.length], levels[(index + 1) % levels.length], at - index) / 28;
}

// Broad peaks with smaller ones on their slopes, all from the same song.
function ridgeAt(levels, at) {
  return .76 * levelAt(levels, at) + .24 * levelAt(levels, at * 3.3);
}

export function Landscape({ player }) {
  const { audio, track, playing } = player;
  const canvas = useRef(null);
  const heights = useRef(ridges.map(() => []));
  const pointer = useRef({ x: 0, over: false, strength: 0 });

  // The hero's text sits above the canvas, so listen on the whole section.
  useEffect(() => {
    const hero = canvas.current.closest(".hero");
    const move = (event) => Object.assign(pointer.current, { x: event.clientX - hero.getBoundingClientRect().x, over: true });
    const leave = () => { pointer.current.over = false; };
    hero.addEventListener("pointermove", move);
    hero.addEventListener("pointerdown", move);
    hero.addEventListener("pointerleave", leave);
    hero.addEventListener("pointercancel", leave);
    return () => {
      hero.removeEventListener("pointermove", move);
      hero.removeEventListener("pointerdown", move);
      hero.removeEventListener("pointerleave", leave);
      hero.removeEventListener("pointercancel", leave);
    };
  }, []);

  useEffect(() => {
    const element = canvas.current;
    const sun = element.previousElementSibling;
    const context = element.getContext("2d");

    return animate(element, (time, step) => {
      const { clientWidth: width, clientHeight: height } = element;
      const scale = Math.min(devicePixelRatio, 2);
      if (element.width !== Math.round(width * scale) || element.height !== Math.round(height * scale)) {
        element.width = Math.round(width * scale);
        element.height = Math.round(height * scale);
      }
      context.setTransform(scale, 0, 0, scale, 0, 0);
      context.clearRect(0, 0, width, height);

      const wide = width > 840;
      // On narrow screens the player covers the foot of the scene, so start above it.
      const foot = wide ? 0 : 150;
      const tallest = wide ? height : height * .54;
      const pitch = wide ? 11 : 8;
      const bar = pitch * .64;
      const sunX = sun.offsetLeft;
      const still = step === Infinity;
      const energy = playing && !still ? energyAt(track.energy, audio.current.currentTime) : silence;
      const beat = (energy[0] + energy[1]) / 2;
      const touch = pointer.current;
      touch.strength = mix(touch.strength, touch.over && !still ? 1 : 0, 1 - Math.exp(-step * 6));

      ridges.forEach((ridge, layer) => {
        const bars = heights.current[layer];
        context.beginPath();
        for (let index = 0, x = pitch / 2; x < width + pitch; index++, x += pitch) {
          // Low notes move the bars nearest the sun and high notes the far ones.
          const band = Math.min(Math.abs(x - sunX) / (width * .5), 1) * 6.99;
          const music = mix(energy[Math.floor(band)], energy[Math.floor(band) + 1], band % 1);
          const shape = ridgeAt(track.levels, ridge.from + (x / width) * ridge.peaks);
          const sway = still ? 0 : Math.sin(time * .8 + index * .32 + layer * 2) * .012;
          const lift = touch.strength * .13 * Math.exp(-(((x - touch.x) / 80) ** 2));
          // Keep the ridge low behind the headline.
          const room = wide ? .34 + .66 * smooth(clamp((x / width - .34) / .34)) : 1;
          const target = foot + tallest * ((ridge.base + ridge.range * shape + ridge.music * music * (.55 + .45 * shape)) * room + sway + lift);
          const speed = playing ? (target > bars[index] ? 26 : 9) : 4;
          bars[index] = mix(bars[index] ?? 0, target, 1 - Math.exp(-step * speed));
          context.roundRect(x - bar / 2, height - bars[index], bar, bars[index] + bar, bar / 2);
        }
        context.fillStyle = `rgb(9 9 10 / ${ridge.shade})`;
        context.fill();
      });

      // Solid ground and a road, so the riders' lights stand out from the bars.
      const ground = context.createLinearGradient(0, height - 130, 0, height - 30);
      ground.addColorStop(0, "rgb(9 9 10 / 0%)");
      ground.addColorStop(1, "rgb(9 9 10)");
      context.fillStyle = ground;
      context.fillRect(0, height - 130, width, 130);
      const road = height - 13;
      context.fillStyle = "rgb(255 255 255 / 14%)";
      context.fillRect(0, road - .5, width, 1);

      // One group of riders, evenly spaced, flashing together on the beat.
      for (let rider = 0; rider < 3; rider++) {
        const x = (width * .42 + rider * 54 + time * 64) % (width + 200) - 60;
        const trail = context.createLinearGradient(x - 44, 0, x, 0);
        trail.addColorStop(0, "transparent");
        trail.addColorStop(1, track.accent);
        context.fillStyle = trail;
        context.fillRect(x - 44, road - 1, 44, 2);
        const reach = 13 + beat * 18;
        const glow = context.createRadialGradient(x, road, 0, x, road, reach);
        glow.addColorStop(0, "rgb(255 248 232)");
        glow.addColorStop(.13, "rgb(255 248 232 / 90%)");
        glow.addColorStop(.24, "rgb(255 243 220 / 26%)");
        glow.addColorStop(1, "rgb(255 243 220 / 0%)");
        context.fillStyle = glow;
        context.fillRect(x - reach, road - reach, reach * 2, reach * 2);
      }
    });
  }, [track, playing, audio]);

  return (
    <div className="hero-scene" aria-hidden="true">
      <span className="hero-sun" />
      <canvas ref={canvas} />
    </div>
  );
}
