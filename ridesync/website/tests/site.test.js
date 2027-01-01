// Checks the finished website in dist/, so run "npm run build" first.

import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync, readdirSync, statSync } from "node:fs";
import { join } from "node:path";
import express from "express";
import { isLocal, readRideInvite } from "../src/sharing/qr.js";
import { mountSite } from "../static-site.js";

const root = join(import.meta.dirname, "../dist");
const read = file => readFileSync(join(root, file), "utf8");
const assets = readdirSync(join(root, "assets"));

test("ride QR accepts only complete invites and browser-safe links", () => {
  const code = "1234567890abcdefghijkl";
  for (const value of [code, "https://group.example/#ride=" + code, "http://192.168.1.10:38147/#ride=" + code]) {
    assert.equal(readRideInvite(value)?.value, value);
  }
  const key = "a".repeat(43) + "=";
  const nearby = "ridesync://nearby/v2#" + Buffer.from(JSON.stringify(["room", ["host", key], null, key])).toString("base64url");
  assert.equal(readRideInvite(nearby)?.value, nearby);
  for (const text of ["", code.slice(1), "ridesync://nearby/v2#oops", "http://group.example/#ride=" + code,
    "https://user@group.example/#ride=" + code, "http://127.0.0.1/#ride=" + code]) {
    assert.equal(readRideInvite(text), null);
  }
  assert.equal(isLocal("127.0.0.1"), true);
  assert.equal(isLocal("127.example.com"), false);
});

test("all routes ship real HTML, page metadata and links without JavaScript", () => {
  const titles = new Set();
  const pages = ["index.html", "share/index.html", "privacy/index.html", "terms/index.html", "404.html"];
  for (const page of pages) {
    const html = read(page);
    titles.add(html.match(/<title>(.+?)<\/title>/)[1]);
    assert.equal((html.match(/<h1[ >]/g) ?? []).length, 1);
    assert.match(html, /property="og:image" content="https:\/\/[^"]+\/og-image.png"/);
    assert.match(html, /name="twitter:card" content="summary_large_image"/);
    assert.match(html, /href="\/privacy\/"/);
    assert.match(html, /href="\/terms\/"/);
    assert.match(html, /href="mailto:/);
    if (page !== "404.html") assert.ok(html.includes('rel="canonical"'));
  }
  assert.equal(titles.size, pages.length);
  const home = read("index.html");
  assert.match(home, /Ride together\./);
  assert.match(home, /Is RideSync free/);
  assert.match(home, /Join the beta/);
  assert.match(home, /Android 10 or newer to send songs/);
  assert.doesNotMatch(home, /Coming soon|still pending|no public service/i);
  assert.match(read("privacy/index.html"), /Beta signup/);
  assert.match(home, /Why not just use an intercom?/);
  assert.match(home, /Made for riding together/);
  assert.match(home, /One tap plays it on every bike/);
  // Everything except the logo is drawn in code.
  assert.deepEqual([...new Set([...home.matchAll(/<img[^>]+src="([^"]+)"/g)].map(match => match[1]))], ["/mark.svg"]);
  assert.doesNotMatch(home, /\/images\//);
  for (const heading of ["Your rights", "Children", "Changes to this policy"]) assert.match(read("privacy/index.html"), new RegExp(heading));
  for (const heading of ["Limitation of liability", "Ending your use", "Beta software"]) assert.match(read("terms/index.html"), new RegExp(heading));
  assert.equal(home.split('href="/share/"').length - 1, 1);
  assert.doesNotMatch(home, /Connect &amp; share|>Overview<|aria-current="location"/);
  assert.ok(read("share/index.html").includes("Private ride invite"));
  assert.ok(read("robots.txt").includes("Sitemap: https://"));
  assert.ok(read("sitemap.xml").includes("/privacy/</loc>"));
});

test("release stays independent of the local Wi-Fi controls and raw music", () => {
  const scripts = assets.filter(file => file.endsWith(".js")).map(file => read("assets/" + file)).join("");
  assert.doesNotMatch(scripts, /\/api\/local-sharing|Share website on Wi-Fi|X-RideSync/);
  assert.ok(!assets.some(file => /\.(wav|apk)$/.test(file)));
  const audio = assets.filter(file => file.endsWith(".m4a"));
  assert.equal(audio.length, 3);
  for (const name of audio) {
    const bytes = readFileSync(join(root, "assets", name));
    assert.ok(bytes.length < 1000000);
    assert.ok(bytes.indexOf("moov") > 0 && bytes.indexOf("moov") < bytes.indexOf("mdat"));
  }
  for (const name of ["lobby", "invite", "player"]) {
    assert.ok(statSync(join(root, "images", name + ".webp")).size < 150000);
  }
  for (const [name, width, height] of [["og-image", 1200, 630], ["apple-touch-icon", 180, 180], ["favicon-32", 32, 32]]) {
    const png = readFileSync(join(root, name + ".png"));
    assert.equal(png.readUInt32BE(16), width);
    assert.equal(png.readUInt32BE(20), height);
    assert.ok(png.length < 300000);
  }
});

test("static preview sends headers and a real 404 for missing pages and local tools", async t => {
  const app = express();
  mountSite(app, root);
  const server = await new Promise(resolve => {
    const listener = app.listen(0, "127.0.0.1", () => resolve(listener));
  });
  t.after(() => server.close());
  const url = "http://127.0.0.1:" + server.address().port;
  for (const path of ["/", "/privacy", "/terms", "/share"]) {
    const res = await fetch(url + path);
    assert.equal(res.status, 200);
    assert.match(res.headers.get("content-security-policy"), /frame-ancestors 'none'/);
    assert.equal(res.headers.get("x-content-type-options"), "nosniff");
    await res.text();
  }
  for (const path of ["/does-not-exist", "/api/local-sharing"]) {
    const res = await fetch(url + path);
    assert.equal(res.status, 404);
    assert.match(await res.text(), /Page not found/);
  }
});
