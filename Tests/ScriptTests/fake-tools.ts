// Stand-ins for the macOS tools that the scripts call. `Fixture` puts them first in the
// PATH, so no test signs, asks the keychain or sees the real processes.
import { appendFileSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import { basename, join } from "node:path";
import { plist } from "./plist";

type Tool = (args: string[]) => number;

const env = (name: string): string => process.env[name] ?? "";

function real(command: string, args: string[]) {
  const { stdout, exitCode } = Bun.spawnSync([command, ...args], { stderr: "inherit" });
  return { stdout, code: exitCode ?? 1 };
}

function fail(message: string): number {
  console.error(message);
  return 1;
}

const executable = (app: string) => join(app, "Contents/MacOS/Nuvi");

/** The app says what is wrong with its signature with an empty file, such as `other-team`. */
const codesign: Tool = (args) => {
  if (args.includes("--force")) return env("FAIL_SIGN") && args.includes("--entitlements") ? 12 : 0;

  const app = args.at(-1) ?? "";
  const marked = (name: string) => existsSync(join(app, name));
  const team = marked("other-team") ? "OTHERTEAM1" : "TEAM123456";

  if (args.includes("--verify")) {
    if (marked("invalid")) return 3;
    const requirements = args.filter((arg) => arg.startsWith("-R="));
    if (requirements.some((arg) => arg.startsWith("-R=="))) return fail("codesign rejects a second =");
    // A requirement only holds for the team that signed the app.
    if (requirements.some((arg) => !arg.includes(`"${team}"`) || marked("not-apple"))) return 3;
    const isInstalled = app === env("TARGET") && readFileSync(executable(app), "utf8") === "candidate";
    return env("FAIL_POSTCHECK") && isInstalled ? 4 : 0;
  }

  const entitlements = args.indexOf("--entitlements");
  if (entitlements >= 0) {
    if (args[entitlements + 1]?.startsWith(":")) return fail("deprecated ':' entitlements syntax is rejected");
    if (!args.includes("--xml")) return fail("expected --xml when extracting entitlements");
    process.stdout.write(plist(marked("missing-entitlement") ? {} : { "com.apple.security.device.audio-input": true }));
    return 0;
  }

  const certificates = args.find((arg) => arg.startsWith("--extract-certificates"));
  if (certificates) {
    // The prefix must be attached to the option. codesign reads a separate argument as
    // a code path, not as the prefix of the certificates.
    if (!certificates.includes("=")) return fail("certificate prefix must use --extract-certificates=PREFIX");
    const prefix = certificates.slice(certificates.indexOf("=") + 1);
    writeFileSync(`${prefix}0`, marked("wrong-signer") ? "BB" : "AA");
    return 0;
  }

  console.error("Identifier=com.nuvi.app");
  console.error("Authority=Apple Development: Fixture (TEAM123456)");
  console.error(`TeamIdentifier=${team}`);
  if (!marked("missing-runtime")) console.error("CodeDirectory flags=0x10000(runtime)");
  return 0;
};

/** Gives each copy its own provenance. Every other attribute comes from the real command. */
const xattr: Tool = (args) => {
  const isTarget = (args.at(-1) ?? "").startsWith(env("TARGET"));
  if (args[0] === "-spx" && args[1] === "com.apple.provenance") {
    console.log(isTarget ? "01 02 AA" : "01 02 BB");
    return 0;
  }
  const result = real("/usr/bin/xattr", args);
  process.stdout.write(result.stdout);
  if (args[0] === "-s" && (isTarget || env("PROVENANCE_BOTH"))) console.log("com.apple.provenance");
  return result.code;
};

const ditto: Tool = (args) => {
  const destination = args.at(-1) ?? "";
  if (env("FAIL_COPY") && destination.includes(env("FAIL_COPY"))) return 8;
  const { code } = real("/usr/bin/ditto", args);
  if (env("CORRUPT_COPY") && destination.includes(env("CORRUPT_COPY"))) {
    writeFileSync(executable(destination), "corrupt");
  }
  return code;
};

const mv: Tool = (args) => {
  const source = args.at(-2) ?? "";
  const isStaged = source.includes(".Nuvi-install.");
  const fails: Record<string, boolean> = {
    original: source === env("TARGET"),
    candidate: isStaged && source.endsWith("/Nuvi.app"),
    // Also the move that would put the original back.
    staged: isStaged,
  };
  return fails[env("FAIL_MOVE")] ? 8 : real("/bin/mv", args).code;
};

const tools: Record<string, Tool> = {
  codesign,
  ditto,
  mv,
  xattr,
  cp: () => 9,
  lipo: () => {
    console.log("arm64");
    return 0;
  },
  openssl: (args) => {
    const certificate = readFileSync(args[args.indexOf("-in") + 1] ?? "", "utf8");
    console.log(`sha1 Fingerprint=${Array(20).fill(certificate).join(":")}`);
    return 0;
  },
  pgrep: () => (env("APP_RUNNING") ? 0 : 1),
  security: () => {
    console.log(`  1) ${env("FIXTURE_IDENTITY")} "Apple Development: Fixture (TEAM123456)"`);
    console.log("  1 valid identities found");
    return 0;
  },
  swift: (args) => {
    if (args.includes("--show-bin-path")) console.log(env("FIXTURE_PRODUCT"));
    return 0;
  },
};

const [path = "", ...args] = process.argv.slice(2);
const name = basename(path);
appendFileSync(env("FIXTURE_LOG"), `${JSON.stringify([name, ...args])}\n`);
process.exitCode = tools[name]?.(args) ?? 127;
