#!/usr/bin/env bun
// What `bun fmt`, `bun lint` and `bun check` do here: the app with the tools of Xcode, and
// these scripts and their tests with Bun. Both always run, so one pass shows every problem.
import { resolve } from "node:path";

const root = resolve(import.meta.dir, "..");
const swiftFiles = ["--recursive", "--parallel", "Package.swift", "Sources", "Tests", "scripts"];

const [command, ...options] = process.argv.slice(2);
const swiftLint = ["swift", "format", "lint", "--strict", ...swiftFiles];

const steps: Record<string, string[][]> = {
  check: [
    ["swift", "build", "--build-tests"],
    ["bun", "check", "--no-script", ...options],
  ],
  fmt: [
    // Asking what is not formatted must not write anything.
    options.includes("--check") ? swiftLint : ["swift", "format", "--in-place", ...swiftFiles],
    ["bun", "fmt", "--no-script", ...options],
  ],
  lint: [swiftLint, ["bun", "lint", "--no-script", "--max-warnings=0", ...options]],
};

// An older Bun has no linter, formatter or type checker, and would run these scripts without end.
if (!Bun.semver.satisfies(Bun.version, ">=1.5.0")) {
  console.error(`Nuvi needs Bun 1.5 or later, and this is ${Bun.version}. Run: bun upgrade`);
  process.exit(1);
}

const chosen = steps[command ?? ""];
if (!chosen) {
  console.error(`Usage: bun scripts/dev.ts ${Object.keys(steps).join("|")}`);
  process.exit(2);
}

for (const [tool = "", ...args] of chosen) {
  const path = tool === "bun" ? process.execPath : tool;
  const { exitCode } = Bun.spawnSync([path, ...args], { cwd: root, stdio: ["inherit", "inherit", "inherit"] });
  if (exitCode !== 0) process.exitCode = 1;
}
