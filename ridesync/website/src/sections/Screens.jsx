// "Inside RideSync": two app screens, drawn by AppScreens.jsx.

import { LobbyScreen, PlayerScreen } from "./AppScreens";

export function Screens({ player }) {
  return (
    <section className="container screens" id="screens" aria-labelledby="screens-title">
      <h2 id="screens-title">Inside RideSync</h2>
      <div className="phone-strip" role="group" aria-label="RideSync app screens" tabIndex={0}>
        <figure>
          <div className="app-frame">
            <LobbyScreen label="RideSync lobby with three nearby riders ready and three songs in the queue" />
          </div>
          <figcaption>Check the group</figcaption>
        </figure>
        <figure>
          <div className="app-frame">
            <LobbyScreen showQr label="A sample Nearby ride invitation with a QR code" />
          </div>
          <figcaption>Share an invite</figcaption>
        </figure>
        <figure>
          <div className="app-frame">
            <PlayerScreen player={player} label="RideSync player with controls for everyone and your own volume" />
          </div>
          <figcaption>Play for everyone</figcaption>
        </figure>
      </div>
      <div className="requirements">
        <h3>What you’ll need</h3>
        <p>An Android phone for each rider running Android 7 or newer (Android 10 or newer to send songs to each other), plus wired or Bluetooth earphones. An iPhone app is in development.</p>
      </div>
    </section>
  );
}
