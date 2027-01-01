// "How it works": the steps for a Nearby or an Online ride, with the map in
// RideMap.jsx.

import { useState } from "react";
import { Bluetooth, Globe, QrCode } from "lucide-react";
import { RideMap } from "./RideMap";

const modes = [
  {
    name: "Nearby",
    icon: Bluetooth,
    steps: [
      ["Choose your music", "Connect your earphones and turn on Bluetooth. Pick one of the included songs or add your own from your phone."],
      ["Bring friends in", "Tap Create ride, then Nearby ride, and show your ride QR. Friends scan it in RideSync and they’re in."],
      ["Press play together", "When everyone shows as ready, tap Start ride. The music starts on every phone at once. Stay within Bluetooth range of the group."],
    ],
  },
  {
    name: "Online",
    icon: Globe,
    steps: [
      ["Get the group address", "Online rides connect through a ride server your group runs. Ask your organizer for its address and enter it under Ride server. A hosted RideSync service is on the way."],
      ["Start an online ride", "Connect over mobile data or Wi-Fi. Tap Create ride, then Online ride, pick a song everyone has and show your ride QR."],
      ["Check in and play", "Friends scan the QR to join. When everyone shows as ready, tap Start ride."],
    ],
  },
];

export function RideGuide() {
  const [mode, setMode] = useState(modes[0]);
  const [step, setStep] = useState(2); // start with the whole group playing
  return (
    <section id="how-it-works" className="container guide" aria-labelledby="guide-title">
      <RideMap mode={mode.name} step={step} />
      <div>
        <h2 id="guide-title">How it works</h2>
        <div className="mode-switch" role="group" aria-label="Connection mode">
          {modes.map((option) => (
            <button
              key={option.name} type="button" aria-pressed={option === mode}
              onClick={() => setMode(option)}
            >
              <option.icon size={17} aria-hidden="true" /> {option.name}
            </button>
          ))}
        </div>
        <ol className="steps" aria-live="polite" aria-label={mode.name + " ride setup"}>
          {mode.steps.map(([title, detail], index) => (
            <li
              key={title} data-reached={index <= step} data-passed={index < step}
              onPointerEnter={(event) => { if (event.pointerType === "mouse") setStep(index); }}
            >
              <h3><button type="button" aria-pressed={index === step} onClick={() => setStep(index)}>{title}</button></h3>
              <p>{detail}</p>
            </li>
          ))}
        </ol>
        <a className="qr-link" href="/share/"><QrCode size={20} aria-hidden="true" />Show your ride QR on a bigger screen</a>
      </div>
      <p className="safety"><strong>Ride safely.</strong> Set up while parked. Follow local laws on earphone use and keep the volume low enough to hear traffic.</p>
    </section>
  );
}
