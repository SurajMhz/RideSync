// The list of what RideSync can do. To change a text, edit the list below.

import { AudioLines, WifiOff, LockKeyhole, Headphones, Files, UsersRound } from "lucide-react";

const features = [
  [AudioLines, "One play button", "The host starts, pauses and skips tracks for the whole group."],
  [WifiOff, "Off the grid", "Phones talk to each other over Bluetooth, so the music stays in time on mountain roads with no signal."],
  [Headphones, "Your own volume", "Turn the music down on your phone without changing anyone else’s volume."],
  [LockKeyhole, "Invite only", "Join with a private QR code. You don’t need an account or a public profile."],
  [Files, "Share a missing track", "Someone missing a song? The host can send it straight to their phone, no internet needed."],
  [UsersRound, "A backup host", "Pick a second rider before you set off. If the host drops out, they can take over and keep the ride going."],
];

// Moves the light in sections.css to the pointer, measured from each card, so it
// passes from one card to the next.
function followPointer({ currentTarget, clientX, clientY }) {
  for (const card of currentTarget.children) {
    const { x, y } = card.getBoundingClientRect();
    card.style.setProperty("--x", clientX - x + "px");
    card.style.setProperty("--y", clientY - y + "px");
  }
}

export function Features() {
  return (
    <section id="features" className="features" aria-labelledby="features-title">
      <h2 id="features-title" className="visually-hidden">Features</h2>
      <ul className="container feature-list" onPointerMove={followPointer}>
        {features.map(([Icon, title, description]) => (
          <li key={title}>
            <Icon size={30} strokeWidth={1.65} aria-hidden="true" />
            <div>
              <h3>{title}</h3>
              <p>{description}</p>
            </div>
          </li>
        ))}
      </ul>
    </section>
  );
}
