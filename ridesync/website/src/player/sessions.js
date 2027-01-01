// The three songs on the website: file, length, colours and loudness.
// Used by usePlayer.js, SessionPlayer.jsx and AppScreens.jsx.

import firstLight from "../assets/sessions/first-light.m4a";
import switchbacks from "../assets/sessions/switchbacks.m4a";
import blueHour from "../assets/sessions/blue-hour.m4a";
import * as energy from "./energy";

// Sampled levels and durations from the original WAVs keep the preview
// seekable without downloading any audio until someone interacts with it.
// The colours and sun position set the look of the whole page (usePlayer.js).
export const sessions = [
  {
    title: "First Light",
    src: firstLight,
    duration: 57.6,
    levels: [9, 14, 7, 24, 26, 13, 28, 15, 13, 26, 23, 12, 26, 16, 15, 14, 8, 9, 10, 20, 10, 17, 21, 17, 20, 23, 24, 8, 15, 7, 4],
    energy: energy.firstLight,
    accent: "#ff4e3b",
    accentLight: "#ff9b90",
    sky: ["#ed3728", "#ff9760"],
    sunX: 54,
  },
  {
    title: "Switchbacks",
    src: switchbacks,
    duration: 51.2,
    levels: [12, 15, 9, 16, 22, 25, 27, 17, 14, 17, 19, 15, 17, 17, 26, 22, 9, 11, 6, 15, 8, 17, 18, 20, 22, 28, 22, 19, 19, 8, 4],
    energy: energy.switchbacks,
    accent: "#ff9f43",
    accentLight: "#ffc88f",
    sky: ["#9b412e", "#ffbd77"],
    sunX: 32,
  },
  {
    title: "Blue Hour",
    src: blueHour,
    duration: 64,
    levels: [8, 12, 9, 16, 22, 8, 27, 17, 16, 10, 20, 12, 16, 28, 15, 22, 9, 8, 8, 20, 9, 26, 22, 17, 18, 17, 20, 11, 18, 5, 4],
    energy: energy.blueHour,
    accent: "#6aa9ff",
    accentLight: "#a9ccff",
    sky: ["#3a5472", "#c1d3ed"],
    sunX: 70,
  },
];
