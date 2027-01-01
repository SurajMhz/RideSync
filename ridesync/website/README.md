# RideSync website

This React, Vite and Node.js project works on its own. It contains the three audio previews, logo and fonts it needs. The mountains, demo phones, app screens and connection map are drawn in code, and the page takes its colours from the song. The ride coordination service, installers and personal music library are separate.

**Development preview** The website uses a reserved example domain and mailbox. Until a release exists, the download buttons open a beta signup dialog.

## Run locally

Use Node.js 24 or later. From `ridesync/website`, run `npm ci` once on a fresh copy.

| Command | What it does |
| --- | --- |
| `npm run dev` | Live editing on [localhost port 5173](http://127.0.0.1:5173/), without the PC sharing API |
| `npm run build` | Generates a standalone static website in `dist/` |
| `npm test` | Checks the current static build, music levels, QR inputs, release assets, metadata, isolation and response headers |
| `npm run preview` | Serves `dist/` locally on [port 4173](http://127.0.0.1:4173/), without Wi-Fi controls |
| `npm run build:local` | Refreshes `dist.local/` after edits to the PC version |
| `npm start` | Builds `dist.local/` if missing and serves the PC version on [port 4173](http://127.0.0.1:4173/) with optional Wi-Fi sharing |

Run one server per port. Stop it with Ctrl+C. Set `PORT` to use a different port. Keep the default loopback host for private testing. Open the HTTP address rather than opening an HTML file directly.

You can also run the build and tests directly from PowerShell.

```powershell
node scripts/build.js
node --test tests/*.test.js
node scripts/build.js --local
node server.js
```

## Connect and share

Under **How it works**, select **Show your ride QR on a bigger screen**, or open [the QR tool](http://127.0.0.1:4173/share/).

- **Ride invite** accepts a 22-character Online code, an invite link or the complete Nearby invitation copied from RideSync. Choose **Create QR**. The browser draws the image locally. Use **Save QR** or the phone’s share sheet if supported. **Clear invite** removes it from the screen. Keep saved images private.
- **Share app** makes a QR for the site on its published host. When a valid release URL is configured it shares that URL instead.
- **Share website on Wi-Fi** appears only on the PC build started with `npm start` on loopback when no release is configured. Choose a trusted connection. Anyone on that network can open the website over plain HTTP for 15 minutes. Return to **Share app** and select **Stop sharing** to stop early. The temporary listener serves the site without exposing the management API, a private installer or any rides.
- To play together with a mixed group, use the separate **RideSync Wi-Fi.cmd** in the full RideSync project. On the PC, select a trusted connection and keep the window open. Phones on that Wi-Fi can use the printed address in their browsers. Android users can enter it under **Ride server** for an Online ride. There is no default public ride service.

## Static build

The production build renders HTML for `/`, `/share/`, `/privacy/`, `/terms/` and `/404.html` using React’s server renderer. The browser hydrates these pages. It generates the sitemap, crawler rules and static host headers from the same configuration. The public bundle leaves out the local Wi-Fi interface module. Only the static output in `dist/` belongs on a static host.

Configuration is read at build time. Copy `.env.example` to `.env.local` for local overrides. Vite makes all `VITE_` values public. Never put signing keys, access tokens or passwords in them.

| Variable | Use |
| --- | --- |
| `VITE_SITE_ORIGIN` | Lowercase HTTPS origin without trailing slash, path or query. Default `https://ridesync.example.com` |
| `VITE_CONTACT_EMAIL` | Dedicated public mailbox. Default `hello@ridesync.example.com` |
| `VITE_GITHUB_APK_URL` | Optional GitHub Releases APK asset link. Leave empty until release |
| `VITE_PUBLISHER_NAME` | Legal name of the person or company behind RideSync. Shown in the footer, About section, privacy policy and terms. Empty means “the RideSync team” |
| `VITE_PUBLISHER_COUNTRY` | Country whose law governs the terms, for example `India`. The governing law section is left out while empty |
| `VITE_SIGNUP_URL` | Optional HTTPS endpoint that accepts a JSON `POST` with an `email` field, such as a Formspree form. Until a release exists, **Join the beta** posts here. If it is empty, the dialog offers an email link to `VITE_CONTACT_EMAIL` |
| `VITE_PLAUSIBLE_ENABLED` | Optional cookie-free counts for the verified home page. Off unless explicitly enabled for a real production origin |

With analytics off, the website sends no events. With it enabled, the home page sends only page views, **Download click**, **Demo play** and **Beta signup** using the [Plausible Events API](https://plausible.io/docs/events-api). These are button presses and actual starts of playback. They do not establish a completed download. There is no tracking on the QR or policy pages. No query string, invitation, fragment or referrer is included. The build adjusts the privacy text and permitted network destinations automatically. Review [Plausible’s data policy](https://plausible.io/data-policy) before enabling.

## Where to edit

| Path | Responsibility |
| --- | --- |
| `src/App.jsx`, `src/site.js` | Page composition, routes, metadata and public settings |
| `src/components/` | Brand, navigation, download behavior and footer |
| `src/sections/` | Home page, ride setup, app screens, FAQ, policies and 404 |
| `src/player/usePlayer.js` | The one player behind the page: play, pause, song, seek and the page colours |
| `src/player/`, `src/assets/sessions/` | Hero player, song list and colours, loudness data (`energy.js`), drawing loop (`animate.js`) and compact AAC audio |
| `src/sections/Landscape.jsx` | The hero’s mountains and riders’ lights |
| `src/sections/SyncDemo.jsx`, `RideMap.jsx` | The demo ride and the Nearby and Online map |
| `src/sections/AppScreens.jsx` | The app’s lobby and player drawn in code. Update it when the app’s screens change |
| `src/sharing/` | QR page, invite checks and the PC-only Wi-Fi component |
| `src/styles/` | Shared tokens and responsive layout |
| `src/render.jsx`, `scripts/build.js` | Pre-rendered HTML, sitemap and host files |
| `server.js`, `static-site.js`, `security.js`, `local-sharing.js` | Local serving, headers and temporary Wi-Fi sharing |
| `tests/` | Checks runnable with the Node test runner |

## Media sources

- No page shows a photo or screenshot. The five files in `public/images/` are left from the earlier design. The social preview `og-image.png` still uses the mountain photo.
- **Mountain pass** and **ride gear** are WebP exports from OpenAI-generated artwork made for RideSync on 14 December 2026. The social preview reuses the mountain image. The [OpenAI terms on ownership of content](https://openai.com/policies/terms-of-use/) assign rights in output to the user to the extent permitted by law. They do not guarantee exclusivity or clear third-party rights.
- **Lobby, invite and player** are lossless 768 × 1448 WebP captures of the RideSync Flutter widgets from 14 December 2026, rendered with demonstration riders and the bundled songs. The pictured QR contains sample text and cannot join a ride. These are app previews, not field-test results.
- **First Light, Switchbacks and Blue Hour** are copies of the project’s bundled recordings encoded as fast-start AAC in M4A at 104 kbps. The mobile WAVs are unchanged. The levels in `energy.js` were measured from those WAVs, so a changed recording needs new ones. Audio loads on play or seek. The mark and music cover are RideSync SVG assets.
- **DM Sans** is bundled through Fontsource under the SIL Open Font License. Interface icons come from Lucide. Keep applicable license notices with releases.
