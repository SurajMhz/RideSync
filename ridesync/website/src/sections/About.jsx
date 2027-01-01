// The short text about who makes RideSync, with a feedback button.

import { Mail } from "lucide-react";
import { email, publisher } from "../site";

export function About() {
  return (
    <section id="about" className="container about" aria-labelledby="about-title">
      <h2 id="about-title">Made for riding together</h2>
      <div>
        <p>Listening to the same song as a group shouldn’t be hard. Intercoms usually share music with one other rider, and pressing play at the same time soon drifts apart. RideSync puts one play button in charge of every phone in the group.</p>
        <p>RideSync is an independent app{publisher ? <> made by {publisher}</> : null}. It’s in beta, and we shape it around feedback from riders. Tell us what works on your rides and what doesn’t.</p>
        <a className="button button-outline" href={"mailto:" + email + "?subject=" + encodeURIComponent("RideSync feedback")}>
          <Mail size={18} aria-hidden="true" /> Send feedback
        </a>
      </div>
    </section>
  );
}
