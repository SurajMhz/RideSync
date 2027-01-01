// Used by the build to generate the static host rules. The local server
// reads those generated rules back, so both always send the same policy.
export function securityHeaders({ analytics = false, signup = "" } = {}) {
  const connections = ["'self'", analytics && "https://plausible.io", signup].filter(Boolean).join(" ");
  return {
    "X-Content-Type-Options": "nosniff",
    "X-Frame-Options": "DENY",
    "Referrer-Policy": "strict-origin-when-cross-origin",
    "Permissions-Policy": "camera=(), microphone=(), geolocation=()",
    "Content-Security-Policy": [
      "default-src 'self'", "base-uri 'none'", "frame-ancestors 'none'", "object-src 'none'",
      "form-action 'self'", "img-src 'self' data:", "media-src 'self'", "font-src 'self'",
      "style-src 'self' 'unsafe-inline'", "script-src 'self'", "connect-src " + connections,
    ].join("; "),
  };
}

// Reads the headers for "/*" from a generated _headers file.
export function parseHeaders(rules) {
  const block = rules.split(/\r?\n(?=\S)/).find(section => section.startsWith("/*"));
  return Object.fromEntries((block ?? "").split(/\r?\n/).slice(1)
    .map(line => line.trim().match(/^([\w-]+):\s*(.+)$/)).filter(Boolean).map(([, name, value]) => [name, value]));
}
