// Copies the screenshots and the trailer poster from ../docs/images into public/images, so docs/ stays the one
// source for product images. Runs before `next dev` and `next build`.
import { copyFileSync, existsSync, mkdirSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const from = join(here, "..", "..", "docs", "images");
const to = join(here, "..", "public", "images");
const files = ["notch-home.png", "notch-agents.png", "notch-thinking.png", "notch-wings.png", "welcome-hello.png",
  "trailer.jpg"];

mkdirSync(to, { recursive: true });
let n = 0;
for (const f of files) {
  if (!existsSync(join(from, f))) { console.warn(`sync-assets: ${f} is missing in docs/images, skipped`); continue; }
  copyFileSync(join(from, f), join(to, f));
  n++;
}
console.log(`sync-assets: ${n} images → public/images`);
