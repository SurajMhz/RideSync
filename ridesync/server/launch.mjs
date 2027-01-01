// Windows shortcuts launch the same app on loopback or one chosen LAN adapter.
import { spawn, spawnSync } from "node:child_process";
import { existsSync, readdirSync, statSync } from "node:fs";
import { networkInterfaces } from "node:os";
import { createInterface } from "node:readline/promises";
import { fileURLToPath } from "node:url";

process.chdir(fileURLToPath(new URL(".", import.meta.url)));
const port = 38147;
const wifi = process.argv.includes("--wifi");
const isPrivate = ip => /^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)/.test(ip);

async function lanAddress() {
  const options = Object.entries(networkInterfaces()).flatMap(([name, addresses]) =>
    addresses.filter(item => !item.internal && item.family === "IPv4" && isPrivate(item.address))
      .map(item => ({ name, ip: item.address })));
  if (!options.length) throw new Error("Connect to a private Wi-Fi network or hotspot first.");
  console.log("Use a trusted Wi-Fi network. People on it can open the player. Share your ride code privately.\n");
  options.forEach(({ name, ip }, i) => console.log(`  ${i + 1}. ${name} (${ip})`));
  const prompt = createInterface({ input: process.stdin, output: process.stdout });
  try {
    const n = await prompt.question("\nChoose the connection shared with your friends, or press Enter to cancel: ");
    if (!n.trim()) return null;
    const chosen = options[Number(n) - 1];
    if (!chosen) throw new Error("Choose a connection from the list.");
    return chosen.ip;
  } finally {
    prompt.close();
  }
}

async function launch() {
  const host = wifi ? await lanAddress() : "127.0.0.1";
  if (!host) return;
  const url = `http://${host}:${port}/`;
  const open = () => {
    console.log(wifi ? "\nOpen this address on each phone, or enter it under Ride server in the app." : "\nThis player is private to this PC.");
    console.log(url);
    spawn("explorer.exe", [url], { windowsHide: true, stdio: "ignore" }).unref();
  };
  const response = await fetch(url, { redirect: "error", signal: AbortSignal.timeout(1400) }).catch(() => null);
  if (response) {
    if (!response.ok || !(await response.text()).includes("<title>RideSync ·")) {
      throw new Error("Another app is already using the RideSync port.");
    }
    return open();
  }
  if (!existsSync("node_modules/ws/package.json") || !existsSync("node_modules/typescript/bin/tsc")) {
    throw new Error("From the server folder, run npm ci --ignore-scripts before opening RideSync.");
  }
  const outdated = readdirSync("src").filter(f => f.endsWith(".ts")).some(file => {
    const out = "dist/" + file.replace(/\.ts$/, ".js");
    return !existsSync(out) || statSync("src/" + file).mtimeMs > statSync(out).mtimeMs;
  });
  if (outdated) {
    const result = spawnSync(process.execPath, ["node_modules/typescript/bin/tsc", "-p", "tsconfig.json"], { stdio: "inherit" });
    if (result.status !== 0) throw new Error("Could not build the RideSync server.");
  }
  process.env.HOST = host;
  process.env.PORT = String(port);
  await import("./dist/server.js");
  console.log("Keep this window open during your ride. Press Ctrl+C to stop the server.");
  open();
}

launch().catch(error => {
  console.error(error.message);
  process.exitCode = 1;
});
