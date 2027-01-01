// The one player behind the home page. The hero, sync demo and app screens all
// control this same song, so the page behaves like RideSync itself: any play
// button moves everything in step. App.jsx creates it and passes it down.
import { useEffect, useRef, useState } from "react";
import { record } from "../analytics";
import { sessions } from "./sessions";

export function usePlayer() {
  const audio = useRef(null);
  const pendingSeek = useRef(null);
  const requestedPlay = useRef(false);
  const schedule = useRef(null);
  const [index, setIndex] = useState(0);
  const [position, setPosition] = useState(0);
  const [playing, setPlaying] = useState(false); // the song can be heard
  const [starting, setStarting] = useState(false); // asked to play, not heard yet
  const [failed, setFailed] = useState(false);
  const track = sessions[index];

  // The whole page takes its colours from the song. base.css fades between them.
  useEffect(() => {
    const { style } = document.documentElement;
    style.setProperty("--accent", track.accent);
    style.setProperty("--accent-light", track.accentLight);
    style.setProperty("--sky-high", track.sky[0]);
    style.setProperty("--sky-low", track.sky[1]);
    style.setProperty("--sun", track.sunX);
  }, [track]);

  function load(song) {
    const player = audio.current;
    if (player.getAttribute("src") !== song.src || player.error) {
      player.src = song.src;
      player.load();
    }
    setFailed(false);
    return player;
  }

  function fail() {
    pause();
    setFailed(true);
  }

  // A delay in milliseconds gives every phone time to get ready, then starts on
  // schedule. The song loads right away because iPhones only allow a later
  // start if loading began inside the tap.
  function play(delay = 0, song = track) {
    const player = load(song);
    function begin() {
      requestedPlay.current = true;
      player.play().catch((error) => {
        // Pausing or skipping a still-loading track cancels its play request.
        if (error.name !== "AbortError") fail();
      });
    }
    clearTimeout(schedule.current);
    setStarting(true);
    if (delay) schedule.current = setTimeout(begin, delay);
    else begin();
  }

  function pause() {
    clearTimeout(schedule.current);
    setStarting(false);
    audio.current.pause();
  }

  function choose(next) {
    if (next === index) return;
    const resume = starting || !audio.current.paused;
    pause();
    audio.current.removeAttribute("src");
    audio.current.load();
    pendingSeek.current = null;
    setIndex(next);
    setPosition(0);
    setFailed(false);
    if (resume) play(0, sessions[next]);
  }

  function seek(time) {
    const player = load(track);
    if (player.readyState === 0) pendingSeek.current = time;
    else player.currentTime = time;
    setPosition(time);
  }

  // For the <audio> element, which SessionPlayer.jsx renders.
  const events = {
    onPlaying: () => {
      setStarting(false);
      setPlaying(true);
      if (requestedPlay.current) record("Demo play");
      requestedPlay.current = false;
    },
    onPause: () => setPlaying(false),
    onError: fail,
    onLoadedMetadata: ({ currentTarget }) => {
      if (pendingSeek.current !== null) {
        currentTarget.currentTime = pendingSeek.current;
        pendingSeek.current = null;
      }
    },
    onTimeUpdate: ({ currentTarget }) => {
      if (currentTarget.readyState > 0) setPosition(currentTarget.currentTime);
    },
  };

  return {
    audio, events, track, position, playing, starting, failed, play, pause, choose, seek,
    active: playing || starting, // what play and pause buttons should show
    next: () => choose((index + 1) % sessions.length),
  };
}
