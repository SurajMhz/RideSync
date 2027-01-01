// Chooses the page for the address and puts the header and footer around it.
// Used by main.jsx in the browser and by render.jsx during the build.

import { Header } from "./components/Header";
import { Footer } from "./components/Footer";
import { usePlayer } from "./player/usePlayer";
import { Hero } from "./sections/Hero";
import { Features } from "./sections/Features";
import { Screens } from "./sections/Screens";
import { RideGuide } from "./sections/RideGuide";
import { Faq } from "./sections/Faq";
import { Compare } from "./sections/Compare";
import { About } from "./sections/About";
import { SyncDemo } from "./sections/SyncDemo";
import { SharePage } from "./sharing/SharePage";
import { Privacy, Terms, NotFound } from "./sections/Information";
import "./styles/sections.css";

// The home page, from top to bottom. All parts share one music player.
// The song's position changes about four times a second. These sections don't
// use it, so keeping the same elements lets React skip them each time.
const features = <Features />;
const details = <><Compare /><RideGuide /><Faq /><About /></>;

function Home() {
  const player = usePlayer();
  return (
    <>
      <Hero player={player} />
      {features}
      <SyncDemo player={player} />
      <Screens player={player} />
      {details}
    </>
  );
}

const screens = { "/": Home, "/share/": SharePage, "/privacy/": Privacy, "/terms/": Terms };

export function App({ path }) {
  const Page = screens[path] ?? NotFound;
  return (
    <>
      <a className="skip-link" href="#main">Skip to content</a>
      <Header home={path === "/"} />
      <main id="main" tabIndex={-1}>
        <Page />
      </main>
      <Footer />
    </>
  );
}
