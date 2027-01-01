// Start here: "npm start" runs this file. It shows the finished website on this PC
// and, only on this PC, adds the Wi-Fi sharing from local-sharing.js.

import { installLocalSharing } from "./local-sharing.js";
import { mountSite } from "./static-site.js";
import express from "express";
import { existsSync } from "node:fs";
import { join } from "node:path";

const app = express();
const host = process.env.HOST || "127.0.0.1";
const port = Number(process.env.PORT || 4173);
const local = !process.argv.includes("--static") && host === "127.0.0.1";
const root = join(import.meta.dirname, local ? "dist.local" : "dist");

if (!existsSync(join(root, "index.html"))) {
  console.error("Run npm start for local sharing or npm run build before npm run preview.");
  process.exit(1);
}

app.disable("x-powered-by");
if (local) installLocalSharing(app, root, port);
mountSite(app, root);
app.listen(port, host, () => console.log("RideSync website running at http://" + host + ":" + port));
