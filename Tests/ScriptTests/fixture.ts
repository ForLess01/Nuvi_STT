import { chmodSync, cpSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { plist } from "./plist";

export const identity = "A".repeat(40);

const repository = resolve(import.meta.dir, "../..");
const signingTools = ["swift", "security", "codesign", "openssl", "lipo", "pgrep"] as const;

export type Result = { code: number; stdout: string; stderr: string };
export type Apps = { candidate: string; target: string };

/** A disposable project, with its own apps and tools. Nothing outside its folder changes. */
export class Fixture implements Disposable {
  readonly root = mkdtempSync(join(realpathSync(tmpdir()), "nuvi-distribution-"));
  readonly project = join(this.root, "project");
  readonly backups = join(this.root, "backups");
  readonly info: Record<string, string> = {
    CFBundleIdentifier: "com.nuvi.app",
    CFBundleExecutable: "Nuvi",
    CFBundleShortVersionString: "2.2.2",
    CFBundleVersion: "7",
  };
  readonly env: Record<string, string>;
  private readonly bin = join(this.root, "bin");
  private readonly log = join(this.root, "calls.log");

  constructor() {
    const home = join(this.root, "home");
    const product = join(this.root, "product");
    this.env = {
      ...(process.env as Record<string, string>),
      PATH: `${this.bin}:/usr/bin:/bin:/usr/sbin:/sbin`,
      HOME: home,
      NUVI_SIGN_IDENTITY: identity,
      FIXTURE_IDENTITY: identity,
      FIXTURE_PRODUCT: product,
      FIXTURE_LOG: this.log,
      FIXTURE_BUN: process.execPath,
      FIXTURE_TOOLS: join(import.meta.dir, "fake-tools.ts"),
    };
    for (const folder of [home, this.bin]) mkdirSync(folder, { recursive: true });
    cpSync(join(repository, "scripts"), join(this.project, "scripts"), { recursive: true });
    this.write(join(this.project, "Resources/Info.plist"), plist(this.info));
    this.write(
      join(this.project, "Resources/Nuvi.entitlements"),
      plist({ "com.apple.security.device.audio-input": true }),
    );
    this.write(join(this.project, "Resources/Nuvi.icns"), "icon");
    this.write(join(this.project, "Sources/Nuvi/Infrastructure/Settings/ModelsCatalog.json"), "[]");
    this.write(join(product, "Nuvi"), "executable", 0o755);
    this.write(join(product, "Nuvi_Nuvi.bundle/resource"), "resource");
    this.write(this.log, "");
    this.fake(...signingTools);
  }

  [Symbol.dispose]() {
    rmSync(this.root, { recursive: true, force: true });
  }

  write(path: string, content: string, mode = 0o644) {
    mkdirSync(resolve(path, ".."), { recursive: true });
    writeFileSync(path, content);
    chmodSync(path, mode);
  }

  /** Replaces a command with the one in `fake-tools.ts`. */
  fake(...names: string[]) {
    for (const name of names) {
      this.write(join(this.bin, name), '#!/bin/sh\nexec "$FIXTURE_BUN" "$FIXTURE_TOOLS" "$0" "$@"\n', 0o755);
    }
  }

  calls(tool: string): string[][] {
    const lines = readFileSync(this.log, "utf8").split("\n").filter(Boolean);
    return lines
      .map((line) => JSON.parse(line) as string[])
      .filter(([name]) => name === tool)
      .map(([, ...args]) => args);
  }

  async run(script: string, ...args: string[]): Promise<Result> {
    const process = Bun.spawn(["/bin/bash", join(this.project, "scripts", script), ...args], {
      env: this.env,
      stdout: "pipe",
      stderr: "pipe",
    });
    const [stdout, stderr, code] = await Promise.all([
      new Response(process.stdout).text(),
      new Response(process.stderr).text(),
      process.exited,
    ]);
    return { code, stdout, stderr };
  }

  makeApp(path: string, content = "candidate") {
    this.write(join(path, "Contents/MacOS/Nuvi"), content, 0o755);
    this.write(join(path, "Contents/Info.plist"), plist(this.info));
    this.write(join(path, "Contents/Resources/ModelsCatalog.json"), "[]");
    this.write(join(path, "Contents/Resources/Nuvi_Nuvi.bundle/resource"), "resource");
  }

  /** An installed app and a newer one, ready to replace it. */
  makeApps(): Apps {
    const apps = {
      candidate: join(this.project, "build/Nuvi.app"),
      target: join(this.root, "Applications/Nuvi.app"),
    };
    this.makeApp(apps.target, "original");
    this.makeApp(apps.candidate);
    this.env.TARGET = apps.target;
    return apps;
  }

  install(candidate: string, target: string, backups = this.backups): Promise<Result> {
    return this.run("install-verified-app.sh", candidate, "--destination", target, "--backup-root", backups);
  }
}

export const executableOf = (app: string) => readFileSync(join(app, "Contents/MacOS/Nuvi"), "utf8");
