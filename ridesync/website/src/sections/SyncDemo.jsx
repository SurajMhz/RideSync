// A working picture of a ride, with the visitor as host. Their phone starts all
// three on schedule, and a rider who falls behind is brought back into step.
// It plays the page's shared song (player/usePlayer.js). Used by App.jsx.
import { useEffect, useRef, useState } from "react";
import { Pause, Play } from "lucide-react";
import { SessionCover } from "../player/SessionCover";
import { animate } from "../player/animate";
import { energyAt } from "../player/energy";
import "../styles/sync-demo.css";

const LAG = 1.2; // seconds a rider falls behind

function Phone({ role, name, track, position, playing, state, badge, action, disabled, onPress }) {
  return (
    <div className={"sync-phone" + (role === "Host" ? " sync-host" : "")} data-state={state}>
      <div className="sync-screen" aria-hidden="true">
        <div className="sync-top">
          <span>{role}</span>
          <span>{name}</span>
        </div>
        <SessionCover track={track} />
        <strong>{track.title}</strong>
        <span className="sync-artist">RideSync Sessions</span>
        <div className="sync-bars">
          {Array.from({ length: 7 }, (_, index) => <i key={index} />)}
        </div>
        <div className="sync-progress"><span style={{ transform: `scaleX(${position / track.duration})` }} /></div>
        <div className="sync-button">
          {playing ? <Pause size={16} fill="currentColor" /> : <Play size={16} fill="currentColor" />}
        </div>
        <span className="sync-badge">{badge}</span>
      </div>
      {/* Covers the whole phone, so it is easy to tap on small screens. */}
      <button type="button" className="sync-hit" aria-label={action} aria-disabled={disabled} onClick={onPress} />
    </div>
  );
}

export function SyncDemo({ player }) {
  const { audio, track, position, playing, starting, active, failed } = player;
  const stage = useRef(null);
  const lags = useRef([0, 0, 0]);
  const [late, setLate] = useState(null);
  const behind = playing ? late : null;

  // A late rider moves on by itself: behind, then catching up, then in step.
  useEffect(() => {
    if (!late) return;
    const timer = setTimeout(() => setLate(late.catching ? null : { ...late, catching: true }), 1300);
    return () => clearTimeout(timer);
  }, [late]);

  // Each phone shows the song at its own moment, so a late one is really out of step.
  useEffect(() => {
    const phones = [...stage.current.querySelectorAll(".sync-bars")].map((bars) => [...bars.children]);
    return animate(stage.current, (_time, step) => {
      phones.forEach((bars, index) => {
        const lag = playing && late?.index === index && !late.catching ? LAG : 0;
        lags.current[index] += (lag - lags.current[index]) * (1 - Math.exp(-step * 5));
        const energy = playing ? energyAt(track.energy, audio.current.currentTime - lags.current[index]) : [];
        bars.forEach((bar, band) => { bar.style.transform = `scaleY(${.1 + .9 * (energy[band] ?? 0)})`; });
      });
    });
  }, [audio, track, playing, late]);

  function rider(name, index) {
    const own = behind?.index === index ? behind : null;
    return {
      role: "Rider", name, track, playing,
      position: own && !own.catching ? Math.max(position - LAG, 0) : position,
      state: own ? (own.catching ? "catching" : "behind") : undefined,
      badge: own ? (own.catching ? "Catching up" : `${LAG} s behind`) : "In sync",
      action: `Make ${name} fall behind`,
      disabled: !playing || !!behind,
      onPress: () => { if (playing && !behind) setLate({ index, name, catching: false }); },
    };
  }

  function link(index) {
    if (starting || (behind?.index === index && behind.catching)) return "send";
    return playing && behind?.index !== index ? "check" : undefined;
  }

  let status = "You’re the host. Tap your phone to play.";
  if (failed) status = "This song can’t play right now. Tap your phone to try again.";
  else if (starting) status = "Telling Maya and Leo when to start…";
  else if (behind?.catching) status = `RideSync is bringing ${behind.name} back in step…`;
  else if (behind) status = `${behind.name} fell behind.`;
  else if (playing) status = "Every phone is on the same beat. Tap Maya or Leo to make them fall behind.";

  return (
    <section id="sync" className="container sync-demo" aria-labelledby="sync-title">
      <div className="sync-copy">
        <h2 id="sync-title">One tap plays it on every bike</h2>
        <p>The host presses play. RideSync schedules the start a moment ahead, so every phone begins on the same beat. It keeps checking during the ride and nudges any phone that starts to drift.</p>
      </div>
      <div className="sync-stage" ref={stage} data-playing={playing} data-starting={starting}>
        <Phone {...rider("Maya", 0)} />
        <div className="sync-link sync-link-left" data-pulse={link(0)}><span /></div>
        <Phone
          role="Host" name="You" track={track} position={position} playing={playing} badge="In sync"
          action={active ? "Pause for everyone" : "Play for everyone"}
          onPress={() => active ? player.pause() : player.play(700)}
        />
        <div className="sync-link sync-link-right" data-pulse={link(2)}><span /></div>
        <Phone {...rider("Leo", 2)} />
        <p className="sync-status" role="status">{status}</p>
      </div>
    </section>
  );
}
