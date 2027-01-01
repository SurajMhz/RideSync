// "npm run build" runs this file. It builds the website into dist/ (or dist.local/).
// React normally draws a page in the browser. Here src/render.jsx draws every page
// once in advance, so visitors and search engines see the text right away.

import { existsSync } from "node:fs";
import { build, createServer } from "vite";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { dirname, join } from "node:path";
import { securityHeaders } from "../security.js";

const local = process.argv.includes("--local");
const mode = local ? "localtools" : "production";
const outDir = local ? "dist.local" : "dist";
const config = { mode, configLoader: "native" };

// Reuse an existing local preview when starting it from a read-only shell.
if (local && process.argv.includes("--if-missing") && existsSync(join(outDir, "index.html"))) {
  process.exit(0);
}

await build({ ...config, build: { outDir } });

// Use Vite's module loader for the same JSX, imports and environment as the client.
// Middleware mode renders locally without opening a listening socket.
const renderer = await createServer({
  ...config, appType: "custom", server: { middlewareMode: true, ws: false, hmr: false, watch: null },
  optimizeDeps: { noDiscovery: true },
});

async function output(file, text) {
  const target = join(outDir, file);
  await mkdir(dirname(target), { recursive: true });
  await writeFile(target, text + "\n");
}

try {
  const { render, pages, origin, analyticsEnabled, signupOrigin } = await renderer.ssrLoadModule("/src/render.jsx");
  const shell = await readFile(join(outDir, "index.html"), "utf8");
  for (const path of Object.keys(pages)) {
    const { head, body } = render(path);
    const html = shell
      .replace(/<title>.*?<\/title>/, () => head)
      .replace('<div id="root"></div>', () => '<div id="root">' + body + "</div>");
    await output(path.slice(1) + (path.endsWith("/") ? "index.html" : ""), html);
  }

  const urls = Object.keys(pages).filter(path => path.endsWith("/"))
    .map(path => "  <url><loc>" + origin + path + "</loc></url>").join("\n");
  await output("sitemap.xml", '<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n' + urls + "\n</urlset>");
  await output("robots.txt", "User-agent: *\nAllow: /\nSitemap: " + origin + "/sitemap.xml");
  const policies = Object.entries(securityHeaders({ analytics: analyticsEnabled, signup: signupOrigin }))
    .map(([header, value]) => "  " + header + ": " + value).join("\n");
  await output("_headers", "/*\n" + policies + "\n/assets/*\n  Cache-Control: public, max-age=31536000, immutable");
  console.log("Rendered " + Object.keys(pages).length + " pages into " + outDir + " for " + origin);
} finally {
  await renderer.close();
}
