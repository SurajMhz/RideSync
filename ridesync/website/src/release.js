// The link to the app's download. Used by Download.jsx, SharePage.jsx and others.

// A blank or incomplete setting must never lead visitors to a broken download.
export const apkUrl = import.meta.env.VITE_GITHUB_APK_URL?.trim() ?? "";
export const hasRelease = /^https:\/\/github\.com\/[\w.-]+\/[\w.-]+\/releases\/(?:latest\/download|download\/[^/\s]+)\/[^/\s]+\.apk$/i.test(apkUrl);

// Optional beta signup endpoint that accepts a JSON POST with an `email`
// field, such as a Formspree form. Without one, visitors email the team.
const signup = import.meta.env.VITE_SIGNUP_URL?.trim() ?? "";
export const signupUrl = /^https:\/\/[a-z0-9.-]+(?:\/[\w./-]*)?$/i.test(signup) ? signup : "";
export const signupOrigin = signupUrl ? new URL(signupUrl).origin : "";
