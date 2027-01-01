// The links at the bottom of every page. Used by App.jsx.

import { Brand } from "./Brand";
import { email, publisher } from "../site";

export function Footer() {
  return (
    <footer className="container footer">
      <div>
        <Brand />
        <p>Synced music for group rides.</p>
      </div>
      <nav aria-label="Footer">
        <a href="/#about">About</a>
        <a href="/privacy/">Privacy</a>
        <a href="/terms/">Terms</a>
        <a href={"mailto:" + email}>Contact</a>
      </nav>
      <small>© 2026 {publisher || "RideSync"}. All rights reserved.</small>
    </footer>
  );
}
