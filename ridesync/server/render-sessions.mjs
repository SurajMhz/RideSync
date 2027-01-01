// Rebuild the bundled mobile recordings from the browser's local synthesizer.
// Both clients need byte-identical copies to join the same ride.
import { mkdir, writeFile } from "node:fs/promises";
import { starterTracks } from "./web/music.js";

const assets = new URL("../mobile/assets/sessions/", import.meta.url);
await mkdir(assets, { recursive: true });
for (const { title, blob } of await starterTracks()) {
  const file = title.toLowerCase().replaceAll(" ", "-") + ".wav";
  await writeFile(new URL(file, assets), new Uint8Array(await blob.arrayBuffer()));
  console.log(file, blob.size);
}
