// The form that starts and stops Wi-Fi sharing. It calls local-sharing.js, so it
// only works when the site runs on your own PC. Used by SharePage.jsx.

import { useEffect, useState } from "react";
import { Wifi } from "lucide-react";

async function localSharing(action, address) {
  const response = await fetch("/api/local-sharing", {
    method: action ? "POST" : "GET",
    headers: { "X-RideSync": "local", "Content-Type": "application/json" },
    body: action ? JSON.stringify({ action, address }) : undefined,
    cache: "no-store",
  });
  if (!response.ok) throw new Error("Wi-Fi sharing could not start.");
  return response.json();
}

export function WifiShare({ renderCode }) {
  const [state, setState] = useState(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  useEffect(() => {
    let current = true;
    localSharing().then(result => {
      if (current) setState(result);
    }).catch(() => {
      if (current) setError("Open the local website with npm start to share over Wi-Fi.");
    });
    return () => { current = false; };
  }, []);

  useEffect(() => {
    if (!state?.expires) return;
    const timer = setTimeout(() => {
      setState(previous => ({ interfaces: previous.interfaces }));
    }, Math.max(0, state.expires - Date.now()));
    return () => clearTimeout(timer);
  }, [state]);

  async function update(action, address) {
    setBusy(true);
    setError("");
    try {
      setState(await localSharing(action, address));
    } catch {
      setError("Could not change Wi-Fi sharing. Check the connection and try again.");
    } finally {
      setBusy(false);
    }
  }

  if (!state) return <p role="status">{error || "Checking Wi-Fi connections…"}</p>;
  if (state.url) {
    const until = new Date(state.expires).toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
    return (
      <>
        {renderCode(state.url, "Scan on the same Wi-Fi to open the RideSync website. Sharing stops at " + until + ".")}
        <button className="share-secondary" type="button" disabled={busy} onClick={() => update("stop")}>
          Stop sharing
        </button>
        {error && <p className="share-error" role="alert">{error}</p>}
      </>
    );
  }

  if (!state.interfaces.length) {
    return <p>Connect this PC to a trusted Wi-Fi network or hotspot, then reopen Share app.</p>;
  }

  return (
    <form onSubmit={event => {
      event.preventDefault();
      update("start", event.currentTarget.elements.address.value);
    }}>
      <p>Let friends open this website on your Wi-Fi for 15 minutes. Anyone on the selected network can view the page. Your rides and APK stay private.</p>
      <label htmlFor="share-network">Trusted connection</label>
      <select name="address" id="share-network">
        {state.interfaces.map(({ name, address }) =>
          <option key={address} value={address}>{name} ({address})</option>)}
      </select>
      {error && <p className="share-error" role="alert">{error}</p>}
      <button className="button button-primary" disabled={busy} type="submit">
        <Wifi size={18} /> Share website on Wi-Fi
      </button>
    </form>
  );
}
