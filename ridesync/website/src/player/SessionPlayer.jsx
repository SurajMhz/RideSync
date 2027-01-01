// The hero's music player: play, next, seek and pick a song. It holds the page's
// only <audio> element. The state behind it lives in usePlayer.js.
import { Pause, Play, SkipForward } from "lucide-react";
import { SessionCover } from "./SessionCover";
import { sessions } from "./sessions";
import "./player.css";

function Waveform({ track, position, onSeek }) {
  const played = (position / track.duration) * track.levels.length;
  return (
    <div className="session-wave">
      {track.levels.map((level, index) => (
        <span
          key={index}
          aria-hidden="true"
          className={index <= played ? "session-played" : undefined}
          style={{ height: `${(level / 28) * 100}%` }}
        />
      ))}
      <input
        type="range"
        aria-label={`Seek through ${track.title}`}
        aria-valuetext={`${Math.round(position)} of ${Math.round(track.duration)} seconds`}
        min="0"
        max={track.duration}
        step="0.1"
        value={position}
        onChange={(event) => onSeek(event.target.valueAsNumber)}
      />
    </div>
  );
}

export function SessionPlayer({ player }) {
  const { audio, events, track, position, active, failed } = player;
  const PlaybackIcon = active ? Pause : Play;

  return (
    <section className="session-player" aria-label="RideSync music preview">
      <audio ref={audio} {...events} />
      <div className="session-now">
        <SessionCover track={track} />
        <div className="session-details">
          <div className="session-label" aria-live="polite" aria-atomic="true">
            <strong>{track.title}</strong>
            <span>{failed ? "Can't play. Try again." : "RideSync Sessions"}</span>
          </div>
          <Waveform track={track} position={position} onSeek={player.seek} />
        </div>
        <div className="session-controls">
          <button
            type="button"
            className="session-toggle"
            aria-label={`${active ? "Pause" : "Play"} ${track.title}`}
            onClick={() => active ? player.pause() : player.play()}
          >
            <PlaybackIcon size={18} fill="currentColor" aria-hidden="true" />
          </button>
          <button type="button" aria-label="Next track" onClick={player.next}>
            <SkipForward size={18} fill="currentColor" aria-hidden="true" />
          </button>
        </div>
      </div>
      <div className="session-songs" role="group" aria-label="Choose a song">
        {sessions.map((song, index) => (
          <button key={song.title} type="button" aria-pressed={song === track} onClick={() => player.choose(index)}>
            <i style={{ background: `linear-gradient(${song.sky})` }} aria-hidden="true" />
            {song.title}
          </button>
        ))}
      </div>
    </section>
  );
}
