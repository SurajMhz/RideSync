// The /share/ page: shows a ride invite or the app link as a big QR code.
// qr.js makes the code and WifiShare.jsx shares the site on the local Wi-Fi.

import { useEffect, useMemo, useRef, useState } from "react";
import { Download, QrCode, Share2 } from "lucide-react";
import { apkUrl, hasRelease } from "../release";
import { isLocal, makeQr, readRideInvite } from "./qr";
import { WifiShare } from "./WifiShare";
import "./sharing.css";

export function SharePage() {
  const [mode, setMode] = useState("invite");
  const [revision, setRevision] = useState(0);
  useEffect(() => {
    // Clear private data when restored from the browser's back-forward cache.
    const reset = () => setRevision(n => n + 1);
    window.addEventListener("pagehide", reset);
    return () => window.removeEventListener("pagehide", reset);
  }, []);

  return (
    <section className="container share-content" aria-labelledby="share-title">
      <h1 id="share-title">Share a QR code</h1>
      <div className="mode-switch" role="group" aria-label="What to share">
        <button type="button" aria-pressed={mode === "invite"} onClick={() => setMode("invite")}>Ride invite</button>
        <button type="button" aria-pressed={mode === "app"} onClick={() => setMode("app")}>Share app</button>
      </div>
      {mode === "invite" ? <InviteForm key={revision} /> : <AppCode />}
    </section>
  );
}

function InviteForm() {
  const input = useRef(null);
  const [invite, setInvite] = useState(null);
  const [error, setError] = useState("");

  function generate(event) {
    event.preventDefault();
    const result = readRideInvite(event.currentTarget.elements.invite.value);
    if (!result) {
      setError("Use the full Nearby invite, a 22-character ride code or a RideSync invite link.");
      return;
    }
    setError("");
    setInvite(result);
  }

  if (invite) {
    return (
      <>
        <QrImage value={invite.value} hint={invite.hint} />
        <button className="share-secondary" type="button" onClick={() => { setInvite(null); requestAnimationFrame(() => input.current?.focus()); }}>Clear invite</button>
      </>
    );
  }

  return (
    <form onSubmit={generate}>
      <p>Copy the invitation from your RideSync lobby. Paste it here so friends can scan it on this screen.</p>
      <label htmlFor="ride-invite">Private ride invite</label>
      <textarea ref={input} aria-invalid={!!error} aria-describedby={error ? "invite-error" : undefined} id="ride-invite" name="invite" rows="2" maxLength={2048} autoComplete="off"
        autoCorrect="off" autoCapitalize="none" spellCheck={false} required
        placeholder="Paste an invite, code or link" onChange={() => setError("")} />
      {error && <p className="share-error" id="invite-error" role="alert">{error}</p>}
      <button className="button button-primary" type="submit"><QrCode size={19} /> Create QR</button>
      <small>Generated on this device. Only show the QR to your group.</small>
    </form>
  );
}

function AppCode() {
  if (hasRelease) return <QrImage value={apkUrl} hint="Scan to get the Android APK from GitHub Releases." />;
  if (!isLocal(location.hostname)) {
    return <QrImage value={location.origin + "/"} hint="Scan to visit the RideSync website." />;
  }
  if (import.meta.env.MODE === "localtools") {
    return <WifiShare renderCode={(url, hint) => <QrImage value={url} hint={hint} />} />;
  }
  return <p>This preview is available only on this device. Open the published site to share its link.</p>;
}

function QrImage({ value, hint }) {
  const [error, setError] = useState("");
  const { url: image, grid } = useMemo(() => makeQr(value), [value]);
  const name = "RideSync-QR.png";
  const result = useRef(null);
  useEffect(() => { result.current?.focus(); }, []);

  async function share() {
    try {
      const bytes = Uint8Array.from(atob(image.split(",")[1]), char => char.charCodeAt(0));
      const files = [new File([bytes], name, { type: "image/png" })];
      if (navigator.canShare?.({ files })) await navigator.share({ files });
      else await navigator.share({ title: "RideSync", text: value });
    } catch (error) {
      if (error.name !== "AbortError") setError("Save the QR image to share it manually.");
    }
  }

  return (
    <div className="qr-result" role="region" aria-label="Your QR code" tabIndex={-1} ref={result}>
      <p>{hint}</p>
      <img width="244" height="244" style={{ "--grid": grid + "px" }} src={image} alt="RideSync QR code" />
      <div className="share-actions">
        <a className="button button-primary" href={image} download={name}><Download size={18} /> Save QR</a>
        {navigator.share && <button type="button" className="button button-outline" onClick={share}>
          <Share2 size={17} /> Share
        </button>}
      </div>
      {error && <p className="share-error" role="alert">{error}</p>}
    </div>
  );
}
