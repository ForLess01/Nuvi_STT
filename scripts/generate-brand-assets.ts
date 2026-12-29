#!/usr/bin/env bun
// Derives the SVG files of the app from the shapes of the official logo. The logo stays as
// it is: only its paths are used, always with the colors of the palette.
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";

const root = resolve(import.meta.dir, "..");
const source = join(root, "Resources/Nuvi_Logo.svg");
const output = join(root, "Sources/Nuvi/Presentation/Brand/Assets");

const softWhite = "#F4F5F7";
const charcoal = "#0F1116";
const lavender = "#B89BFF";

const paths = [...readFileSync(source, "utf8").matchAll(/<path\b[^>]*?\bd="([^"]+)"/g)].map((match) => match[1]);
if (paths.length !== 9) throw new Error(`Expected 9 paths in ${source}, found ${paths.length}`);
const [, outline, hole, ...rest] = paths;
const letters = rest.slice(0, 4);
const dots = rest.slice(4);

const shape = (path: string | undefined, fill: string) => `<path d="${path}" fill="${fill}"/>`;
const ring = (fill: string) => `<path d="${outline} ${hole}" fill="${fill}" fill-rule="evenodd"/>`;

function svg(viewBox: string, shapes: string[]): string {
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="${viewBox}">\n  ${shapes.join("\n  ")}\n</svg>\n`;
}

const symbol = (fill: string) => svg("145 463 315 300", [ring(fill), shape(dots[0], lavender)]);
const wordmark = svg("145 463 970 300", [
  ring(softWhite),
  ...letters.map((letter) => shape(letter, softWhite)),
  ...dots.map((dot) => shape(dot, lavender)),
]);

mkdirSync(output, { recursive: true });
writeFileSync(join(output, "NuviIsologoDark.svg"), symbol(softWhite));
writeFileSync(join(output, "NuviIsologoLight.svg"), symbol(charcoal));
writeFileSync(join(output, "NuviWordmarkDark.svg"), wordmark);
console.log(`Generated the brand assets in ${output}`);
