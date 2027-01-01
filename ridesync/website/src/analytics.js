// Counts visits and button clicks, only when this is turned on in the settings.
// Used by main.jsx, Download.jsx and usePlayer.js.

import { analyticsEnabled, origin } from "./site";

// Send only known page paths and explicit actions. Never send ride inputs,
// query strings, fragments or the referring page, even in request headers.
export function record(name) {
  if (!analyticsEnabled || location.origin !== origin || navigator.globalPrivacyControl) return;
  if (location.pathname !== "/" || !["pageview", "Download click", "Demo play", "Beta signup"].includes(name)) return;
  fetch("https://plausible.io/api/event", {
    method: "POST",
    body: JSON.stringify({ name, url: origin + "/", domain: location.hostname }),
    headers: { "Content-Type": "text/plain" },
    credentials: "omit",
    referrerPolicy: "no-referrer",
    keepalive: true,
  }).catch(() => {}); // Metrics must never interrupt listening or navigation.
}
