// Lets friends on the same Wi-Fi open the website for 15 minutes. Used by server.js.
// The page talks to it from src/sharing/WifiShare.jsx.

import { mountSite } from "./static-site.js";
import { networkInterfaces } from "node:os";
import express from "express";

// This control exists only on the PC's loopback server. The temporary Wi-Fi
// listener serves the built website and never exposes this API or the APK.
export function installLocalSharing(app, root, port) {
  let active;
  const interfaces = () => Object.entries(networkInterfaces()).flatMap(([name, entries]) =>
    entries.filter(({ family, internal, address }) =>
      family === "IPv4" && !internal && /^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)/.test(address)
    ).map(({ address }) => ({ name, address }))
  );

  function stop() {
    if (!active) return;
    clearTimeout(active.timer);
    active.listener.close();
    active.listener.closeAllConnections();
    active = undefined;
  }

  const api = express.Router();
  api.use((req, res, next) => {
    const host = req.get("host");
    // Only our own page on this PC may use this. Everyone else gets 403 (forbidden).
    const local = ["localhost", "127.0.0.1"].some(name => host === name + ":" + port);
    if (!local || req.socket.remoteAddress !== "127.0.0.1" ||
        req.get("x-ridesync") !== "local" ||
        (req.method === "POST" && req.get("origin") !== "http://" + host)) {
      return res.sendStatus(403);
    }
    res.set("Cache-Control", "no-store");
    next();
  });

  function status(res) {
    res.json({ interfaces: interfaces(), url: active?.url, expires: active?.expires });
  }

  api.get("/", (_, res) => status(res));
  api.post("/", express.json({ limit: "1kb" }), (req, res) => {
    const { action, address } = req.body ?? {};
    if (action === "stop") {
      stop();
      return status(res);
    }
    if (action !== "start" || !interfaces().some(item => item.address === address)) {
      return res.sendStatus(400);
    }
    if (active) return status(res);

    const site = express();
    mountSite(site, root);
    const listener = site.listen(port, address, error => {
      if (error) return res.sendStatus(409);
      if (active) {
        listener.close();
        return status(res);
      }
      const lifetime = 15 * 60 * 1000;
      active = {
        listener,
        url: "http://" + address + ":" + port + "/",
        expires: Date.now() + lifetime,
        timer: setTimeout(stop, lifetime),
      };
      status(res);
    });
  });
  app.use("/api/local-sharing", api);
}
