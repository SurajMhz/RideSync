// Facts about the site: its address, contact email and the list of pages.
// The import.meta.env values come from settings files or the build computer.

export const origin = import.meta.env.VITE_SITE_ORIGIN?.trim() || "https://ridesync.example.com";
export const email = import.meta.env.VITE_CONTACT_EMAIL?.trim() || "hello@ridesync.example.com";

if (!/^https:\/\/[a-z0-9.-]+$/.test(origin) || new URL(origin).origin !== origin) {
  throw new Error("Set VITE_SITE_ORIGIN to an HTTPS origin without a path or trailing slash.");
}
if (!/^[a-z0-9._+-]+@[a-z0-9.-]+\.[a-z]{2,}$/i.test(email)) {
  throw new Error("Set VITE_CONTACT_EMAIL to a dedicated email address.");
}

export const analyticsEnabled = import.meta.env.VITE_PLAUSIBLE_ENABLED === "true"
  && !origin.endsWith(".example.com") && import.meta.env.MODE === "production";

export const pages = {
  "/": {
    title: "Music for group rides — RideSync",
    description: "Play the same music with friends on a group ride. RideSync keeps Android phones in sync over Bluetooth, even without signal, with your own earphones and volume on every bike.",
  },
  "/share/": {
    title: "Show a ride QR code — RideSync",
    description: "Display a RideSync invitation on a larger screen or save a QR image to send to your group. Your browser creates the code on this device.",
  },
  "/privacy/": {
    title: "Privacy policy — RideSync",
    description: "See what stays on your phone, what riders share with each other, how long online ride details last and how to contact RideSync about your data.",
  },
  "/terms/": {
    title: "Terms of use — RideSync",
    description: "Read the terms for using RideSync, sharing music with your group, protecting ride invitations and setting up your earphones before you ride.",
  },
  "/404.html": { title: "Page not found — RideSync", description: "This page is unavailable. Return to RideSync to find the app and ride setup guide." },
};

export function pagePath(path) {
  const clean = path.replace(/\/index\.html$/, "/").replace(/\/?$/, "/");
  return Object.hasOwn(pages, clean) ? clean : "/404.html";
}

// Who publishes RideSync. Leave empty until confirmed; sentences that depend
// on these values are left out rather than shown with a placeholder.
export const publisher = import.meta.env.VITE_PUBLISHER_NAME?.trim() ?? "";
export const jurisdiction = import.meta.env.VITE_PUBLISHER_COUNTRY?.trim() ?? "";
