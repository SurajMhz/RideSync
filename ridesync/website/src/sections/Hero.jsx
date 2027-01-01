// The first thing visitors see: the title, download button, player and mountains.

import { ArrowDown } from "lucide-react";
import { DownloadButton } from "../components/Download";
import { SessionPlayer } from "../player/SessionPlayer";
import { Landscape } from "./Landscape";
import "../styles/hero.css";

export function Hero({ player }) {
  return (
    <section id="overview" className="hero" aria-labelledby="headline">
      <Landscape player={player} />
      <div className="container hero-layout">
        <div className="hero-copy">
          <h1 id="headline">Ride together.<br />Listen in sync<span>.</span></h1>
          <p>Play the same song on every bike at the same moment. No intercom, no splitter and no signal needed. Each rider listens through their own earphones.</p>
          <div className="hero-actions">
            <DownloadButton />
            <a className="guide-link" href="#how-it-works">
              How it works <ArrowDown size={18} aria-hidden="true" />
            </a>
          </div>
        </div>
        <div className="hero-player"><SessionPlayer player={player} /></div>
      </div>
    </section>
  );
}
