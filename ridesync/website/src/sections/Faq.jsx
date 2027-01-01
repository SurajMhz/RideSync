// Questions and answers. Each line in the list is one question with its answer.

import { Plus } from "lucide-react";

const questions = [
  ["Is RideSync free?", "Yes. RideSync is free during the beta, with no ads and no account needed."],
  ["Is there an iPhone app?", "Not yet. RideSync is on Android today and an iPhone version is in development. Join the beta and we’ll let you know when it’s ready."],
  ["How many riders can join?", "Up to eight phones per ride, including the host."],
  ["Do we need a phone signal?", "No. Nearby rides run over Bluetooth directly between phones, so they work where there’s no coverage. Keep the group within Bluetooth range. Range depends on the phones and what’s between the bikes."],
  ["Does everyone need the same song?", "Yes. Use one of the included songs or the same MP3, AAC, M4A or WAV file on each phone. If someone is missing a song, the host can send it to them on Android 10 or newer, once they accept."],
  ["Can I play songs saved in a streaming app?", "No. RideSync plays local audio files and can’t open protected downloads from streaming services. Only share music you have permission to distribute."],
  ["Can we use different earphones?", "Yes. Each rider uses their own earphones and volume without a splitter or group call. Different headsets may add a little playback delay."],
  ["Can we reconnect after losing contact?", "Yes. Get back within range or back online while the ride is open and RideSync reconnects you. If the host drops out, a connected backup host can take over."],
  ["What about Online rides?", "Online rides connect phones over the internet instead of Bluetooth, so the group can spread out. For now they need a ride server run by your group. A hosted service is coming."],
  ["Does RideSync include a voice intercom?", "No. RideSync is for music only and doesn’t include voice chat."],
];

export function Faq() {
  return (
    <section id="faq" className="faq" aria-labelledby="faq-title">
      <div className="container faq-layout">
        <h2 id="faq-title">Frequently asked<br />questions</h2>
        <div>
          {questions.map(([question, answer]) => (
            <details key={question}>
              <summary>{question}<Plus size={21} aria-hidden="true" /></summary>
              <p>{answer}</p>
            </details>
          ))}
        </div>
      </div>
    </section>
  );
}
