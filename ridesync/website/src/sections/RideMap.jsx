// How the phones connect, drawn as a map. Nearby links every rider straight to
// the host. Online links every phone to the group's ride server. The chosen
// setup step decides what lights up. ride-map.css does all the movement.
// Used by RideGuide.jsx.
import { Server, Smartphone } from "lucide-react";
import "../styles/ride-map.css";

// Where riders sit around the middle, in degrees. Online leaves the bottom free for the host.
const angles = { Nearby: [-90, -18, 54, 126, 198], Online: [-90, -30, 30, 150, 210] };
const captions = {
  Nearby: "Every phone links straight to the host over Bluetooth.",
  Online: "Every phone connects through your group’s ride server.",
};

// Drawn pointing right, then turned into place. The phone turns back to stay upright.
function Spoke({ angle, order, host }) {
  return (
    <g className={host ? "map-spoke map-host" : "map-spoke"} style={{ "--angle": `${angle}deg`, "--order": order }}>
      <line className="map-link" x1="27" x2="106" pathLength="1" />
      <circle className="map-pulse" r="4.5" />
      <g className="map-phone">
        <circle className="map-ripple" r="25" />
        <circle className="map-node" r="25" />
        <Smartphone x="-12" y="-12" width="24" height="24" strokeWidth="1.6" />
        {host && <text y="44">You</text>}
      </g>
    </g>
  );
}

export function RideMap({ mode, step }) {
  return (
    <figure className="ride-map" data-mode={mode} data-step={step}>
      <svg viewBox="-190 -190 380 380" aria-hidden="true">
        <circle className="map-range" r="166" />
        {angles[mode].map((angle, index) => <Spoke key={index} angle={angle} order={index} />)}
        <g className="map-server">
          <circle className="map-node" r="29" />
          <Server x="-13" y="-13" width="26" height="26" strokeWidth="1.6" />
        </g>
        <Spoke host angle={90} order={5} />
      </svg>
      <figcaption>{captions[mode]}</figcaption>
    </figure>
  );
}
