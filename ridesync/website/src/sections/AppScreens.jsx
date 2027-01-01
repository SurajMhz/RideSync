// The Android app's lobby and player, redrawn in code with the labels and
// colours from mobile/lib/features/. Showing the QR, playback, seek and volume
// work, and follow the page's shared song. Other labels are only pictures of
// the app, so they are plain text rather than buttons. Used by Screens.jsx.
import { useState } from "react";
import { ChevronDown, Copy, Headphones, Pause, Play, QrCode, Share2, SkipForward, Volume1, Volume2, X } from "lucide-react";
import { sessions } from "../player/sessions";
import { qrPath } from "../sharing/qr";
import "../styles/app-screens.css";

const qr = qrPath("Sample RideSync invite for the website preview. It cannot join a ride.");
const riders = ["You · Rider A87DC1", "Rider 2CF459", "Rider EE74B2"];
const minutes = (seconds) => `${Math.floor(seconds / 60)}:${String(Math.floor(seconds % 60)).padStart(2, "0")}`;

export function LobbyScreen({ label, showQr = false }) {
  const [open, setOpen] = useState(showQr);
  return (
    <div className="app-screen" role="group" aria-label={label}>
      <div className="app-bar"><strong>Nearby ride</strong><Share2 aria-hidden="true" /><span>End ride</span></div>
      <div className="app-body">
        <p className="app-status">Connected · 3 riders</p>
        <strong className="app-heading">Private nearby invite</strong>
        <p>Show the QR only to your group while parked.</p>
        <div className="app-actions">
          <button type="button" className="app-outline" aria-expanded={open} onClick={() => setOpen(!open)}>
            <QrCode aria-hidden="true" /> {open ? "Hide ride QR" : "Show ride QR"}
          </button>
          <span><Copy aria-hidden="true" /> Copy invite</span>
        </div>
        <div className="app-qr" data-open={open}>
          <div>
            <svg viewBox={`-4 -4 ${qr.size + 8} ${qr.size + 8}`} role="img" aria-label="Sample QR code">
              <path d={qr.path} shapeRendering="crispEdges" />
            </svg>
            <p>Friends choose Scan ride QR in RideSync while nearby.</p>
            <span className="app-filled"><Share2 aria-hidden="true" /> Share QR</span>
          </div>
        </div>
        <p className="app-more">View full invite <ChevronDown aria-hidden="true" /></p>
        <strong className="app-heading">Riders</strong>
        <ul className="app-riders">
          {riders.map((name) => <li key={name}>{name}<small>Ready</small></li>)}
        </ul>
        <strong className="app-heading">Shared tracks</strong>
        <ul className="app-tracks">
          {sessions.map(({ title }) => <li key={title}>{title}<small>3 of 3 ready</small></li>)}
        </ul>
      </div>
    </div>
  );
}

function Slider({ label, value, max, step, text, onChange }) {
  return (
    <input
      className="app-slider" type="range" aria-label={label} aria-valuetext={text}
      min="0" max={max} step={step} value={value} style={{ "--fill": `${(value / max) * 100}%` }}
      onChange={(event) => onChange(event.target.valueAsNumber)}
    />
  );
}

export function PlayerScreen({ label, player }) {
  const { audio, track, position, active } = player;
  const [volume, setVolume] = useState(1);

  function changeVolume(value) {
    audio.current.volume = value;
    // iPhones ignore this and keep the hardware volume, so show what was really set.
    setVolume(audio.current.volume);
  }

  return (
    <div className="app-screen app-player" role="group" aria-label={label}>
      <div className="app-body">
        <p className="app-status">CONNECTED · Nearby · 3 RIDERS <X aria-hidden="true" /></p>
        <strong className="app-title">{track.title}</strong>
        <p>RideSync Sessions</p>
        <Slider
          label={`Seek through ${track.title} in the app`} value={position} max={track.duration} step="0.1"
          text={`${Math.round(position)} of ${Math.round(track.duration)} seconds`} onChange={player.seek}
        />
        <p className="app-times"><span>{minutes(position)}</span><span>{minutes(track.duration)}</span></p>
        <div className="app-actions">
          <button type="button" className="app-filled" onClick={() => active ? player.pause() : player.play()}>
            {active ? <Pause fill="currentColor" aria-hidden="true" /> : <Play fill="currentColor" aria-hidden="true" />}
            {active ? "Pause for everyone" : "Play for everyone"}
          </button>
          <button type="button" className="app-outline" onClick={player.next}>
            <SkipForward fill="currentColor" aria-hidden="true" /> Next
          </button>
        </div>
        <strong className="app-heading">Your volume</strong>
        <div className="app-volume">
          <Volume1 aria-hidden="true" />
          <Slider label="Your volume" value={volume} max={1} step="0.01" text={`${Math.round(volume * 100)}%`} onChange={changeVolume} />
          <Volume2 aria-hidden="true" />
        </div>
        <p className="app-output"><Headphones aria-hidden="true" /> Bluetooth earphones</p>
        <small>Use earbud or lock-screen controls while moving.</small>
        <span className="app-return">Return to parked setup</span>
      </div>
    </div>
  );
}
