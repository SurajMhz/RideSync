// The download button. Until there is a public release it opens a sign-up window
// instead. Used by Header.jsx and Hero.jsx.

import { record } from "../analytics";
import { useRef, useState } from "react";
import { Check, Download, Github, Mail, X } from "lucide-react";
import "../styles/download.css";

import { apkUrl, hasRelease, signupUrl } from "../release";
import { email } from "../site";

export function DownloadButton({ compact = false }) {
  const dialog = useRef(null);
  const style = compact ? "button button-outline" : "button button-primary";
  const titleId = compact ? "beta-title-header" : "beta-title";

  if (hasRelease) {
    const label = compact
      ? <><Download size={17} aria-hidden="true" /> Get the app</>
      : <><Github size={21} aria-hidden="true" /> Download APK</>;
    return <a className={style} href={apkUrl} onClick={() => record("Download click")}>{label}</a>;
  }

  return (
    <>
      <button type="button" className={style} aria-haspopup="dialog" onClick={() => { dialog.current.showModal(); record("Download click"); }}>
        {compact ? "Join the beta" : <><Mail size={19} aria-hidden="true" /> Join the beta</>}
      </button>
      <dialog
        ref={dialog}
        className="release-dialog"
        aria-labelledby={titleId}
        onClick={(event) => {
          if (event.target === event.currentTarget) dialog.current.close();
        }}
      >
        <div className="release-body">
          <button type="button" className="release-close" aria-label="Close" onClick={() => dialog.current.close()}>
            <X size={23} />
          </button>
          <img src="/mark.svg" width="48" height="40" alt="" />
          <h2 id={titleId}>Join the RideSync beta</h2>
          <p>RideSync for Android is in beta. Leave your email and we’ll send you the download as soon as a spot opens.</p>
          {signupUrl ? <SignupForm id={titleId + "-email"} /> : (
            <a className="button button-primary beta-submit beta-mail" href={"mailto:" + email + "?subject=" + encodeURIComponent("RideSync beta")}>
              <Mail size={18} aria-hidden="true" /> Email us to join
            </a>
          )}
          <small className="beta-note">One email when your invite is ready. No spam. <a href="/privacy/">Privacy policy</a></small>
        </div>
      </dialog>
    </>
  );
}

function SignupForm({ id }) {
  const [status, setStatus] = useState("idle");

  async function submit(event) {
    event.preventDefault();
    setStatus("sending");
    try {
      const response = await fetch(signupUrl, {
        method: "POST",
        headers: { "Content-Type": "application/json", Accept: "application/json" },
        body: JSON.stringify({ email: event.currentTarget.elements.email.value.trim() }),
        credentials: "omit",
        referrerPolicy: "no-referrer",
      });
      if (!response.ok) throw new Error("Signup failed");
      setStatus("done");
      record("Beta signup");
    } catch {
      setStatus("error");
    }
  }

  if (status === "done") {
    return <p className="beta-done" role="status"><Check size={20} aria-hidden="true" /> You’re on the list. Watch your inbox.</p>;
  }

  return (
    <form className="beta-form" onSubmit={submit}>
      <label className="visually-hidden" htmlFor={id}>Email address</label>
      <input id={id} name="email" type="email" required autoComplete="email" maxLength={254} placeholder="you@example.com" />
      <button className="button button-primary beta-submit" type="submit" disabled={status === "sending"}>
        {status === "sending" ? "Joining…" : "Join"}
      </button>
      {status === "error" && (
        <p className="beta-error" role="alert">
          That didn’t go through. Try again or email <a href={"mailto:" + email}>{email}</a>.
        </p>
      )}
    </form>
  );
}
