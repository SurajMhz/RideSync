// Sends the built files to the browser, with the safety headers from security.js.
// Used by server.js and local-sharing.js.

import express from "express";
import { join } from "node:path";
import { readFileSync } from "node:fs";
import { parseHeaders } from "./security.js";

export function mountSite(app, root) {
  const headers = parseHeaders(readFileSync(join(root, "_headers"), "utf8"));
  app.disable("x-powered-by");
  app.use((_req, res, next) => {
    res.set(headers);
    next();
  });
  app.use("/assets", express.static(join(root, "assets"), { immutable: true, maxAge: "1y" }));
  app.use(express.static(root));
  app.use((_req, res) => res.status(404).sendFile(join(root, "404.html")));
}
