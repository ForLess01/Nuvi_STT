// Build, verification and installation, with disposable apps and simulated signing tools.
import { expect, test } from "bun:test";
import { chmodSync, existsSync, readdirSync, rmSync, statSync, symlinkSync, unlinkSync, utimesSync } from "node:fs";
import { dirname, join } from "node:path";
import { executableOf, Fixture, identity, type Result } from "./fixture";

/** Each test has its own folder and processes, so they can run at the same time. */
function distribution(name: string, body: (fixture: Fixture) => Promise<void>) {
  test.concurrent(
    name,
    async () => {
      using fixture = new Fixture();
      await body(fixture);
    },
    120_000,
  );
}

function expectSuccess(result: Result) {
  expect(result.code, result.stdout + result.stderr).toBe(0);
}

function expectFailure(result: Result, reason?: string) {
  expect(result.code, reason).not.toBe(0);
}

const expectOriginal = (target: string) => expect(executableOf(target)).toBe("original");

function setAttribute(path: string, name: string, value: string) {
  expect(Bun.spawnSync(["/usr/bin/xattr", "-w", name, value, path]).exitCode).toBe(0);
}

function removeAttribute(path: string, name: string) {
  expect(Bun.spawnSync(["/usr/bin/xattr", "-d", name, path]).exitCode).toBe(0);
}

const markRollback = (folder: string) => setAttribute(folder, "com.nuvi.app.rollback", "1");

distribution("builds both configurations and refuses any other", async (fixture) => {
  expectSuccess(await fixture.run("build-app.sh", "debug"));
  expectSuccess(await fixture.run("build-app.sh", "release"));
  expect((await fixture.run("build-app.sh", "invalid")).code).toBe(2);
});

distribution("the verifier attaches the certificate prefix to its option", async (fixture) => {
  const { candidate } = fixture.makeApps();
  expectSuccess(await fixture.run("verify-app.sh", candidate, "--identity", identity));
  const calls = fixture.calls("codesign");
  expect(calls.flat().some((arg) => arg.startsWith("--extract-certificates="))).toBe(true);
  expect(calls.some((args) => args.join(" ").includes("--entitlements - --xml"))).toBe(true);
  expect(calls.flat()).not.toContain(":-");
});

distribution("comparing copies ignores only their provenance", async (fixture) => {
  const { candidate, target } = fixture.makeApps();
  fixture.write(join(target, "Contents/MacOS/Nuvi"), "candidate", 0o755);
  fixture.fake("xattr");
  for (const both of ["1", ""]) {
    fixture.env.PROVENANCE_BOTH = both;
    expectSuccess(await fixture.run("verify-app.sh", target, "--compare", candidate));
  }
  for (const attribute of ["com.apple.quarantine", "org.nuvi.fixture"]) {
    setAttribute(target, attribute, "fixture");
    expectFailure(await fixture.run("verify-app.sh", target, "--compare", candidate), attribute);
    removeAttribute(target, attribute);
  }
});

distribution("refuses to sign ad hoc or with an identity that is not there", async (fixture) => {
  for (const unavailable of ["-", "B".repeat(40)]) {
    fixture.env.NUVI_SIGN_IDENTITY = unavailable;
    expectFailure(await fixture.run("build-app.sh"), unavailable);
  }
  expect(fixture.calls("codesign")).toEqual([]);
});

distribution("a failed build keeps the previous one", async (fixture) => {
  const { candidate } = fixture.makeApps();
  fixture.makeApp(candidate, "original");
  fixture.env.FAIL_SIGN = "1";
  expectFailure(await fixture.run("build-app.sh"));
  expectOriginal(candidate);
});

distribution("checks the signature, entitlement, runtime, identity, version and build", async (fixture) => {
  const { candidate } = fixture.makeApps();
  for (const mark of ["invalid", "missing-entitlement", "missing-runtime"]) {
    fixture.write(join(candidate, mark), "");
    expectFailure(await fixture.run("verify-app.sh", candidate), mark);
    unlinkSync(join(candidate, mark));
  }
  for (const option of [
    ["--identity", "B".repeat(40)],
    ["--version", "9.9.9"],
    ["--build", "9"],
  ]) {
    expectFailure(await fixture.run("verify-app.sh", candidate, ...option), option[0]);
  }
  expectSuccess(await fixture.run("verify-app.sh", candidate));
});

distribution("an invalid candidate leaves the original", async (fixture) => {
  const { candidate, target } = fixture.makeApps();
  fixture.write(join(candidate, "invalid"), "");
  expectFailure(await fixture.install(candidate, target));
  expectOriginal(target);
});

distribution("does not install while Nuvi is open", async (fixture) => {
  const { candidate, target } = fixture.makeApps();
  fixture.env.APP_RUNNING = "1";
  expectFailure(await fixture.install(candidate, target));
  expectOriginal(target);
  expect(fixture.calls("codesign")).toEqual([]);
});

distribution("an installation keeps a verified rollback and the metadata", async (fixture) => {
  const { candidate, target } = fixture.makeApps();
  symlinkSync("ModelsCatalog.json", join(candidate, "Contents/Resources/link"));
  setAttribute(candidate, "org.nuvi.fixture", "metadata");
  expectSuccess(await fixture.install(candidate, target));
  expect(executableOf(target)).toBe("candidate");
  const [rollback = "", ...others] = readdirSync(fixture.backups);
  expect(rollback).toStartWith("rollback.");
  expect(others).toEqual([]);
  expectOriginal(join(fixture.backups, rollback, "Nuvi.app"));
  expectSuccess(await fixture.run("verify-app.sh", target, "--compare", candidate));
});

distribution("comparing copies notices modes, links and attributes", async (fixture) => {
  const { candidate, target } = fixture.makeApps();
  const executable = join(target, "Contents/MacOS/Nuvi");
  const link = join(target, "Contents/Resources/link");
  const compare = () => fixture.run("verify-app.sh", target, "--compare", candidate);
  fixture.write(executable, "candidate", 0o755);
  expectSuccess(await compare());

  chmodSync(executable, 0o700);
  expectFailure(await compare(), "mode");
  chmodSync(executable, 0o755);

  symlinkSync("ModelsCatalog.json", link);
  expectFailure(await compare(), "link");
  unlinkSync(link);

  setAttribute(target, "org.nuvi.fixture", "metadata");
  expectFailure(await compare(), "attribute");
});

distribution("an app of another team is not replaced", async (fixture) => {
  const { candidate, target } = fixture.makeApps();
  fixture.write(join(target, "other-team"), "");
  expectFailure(await fixture.install(candidate, target));
  expectOriginal(target);
});

distribution("a renewed certificate of the same team installs", async (fixture) => {
  const { candidate, target } = fixture.makeApps();
  fixture.write(join(target, "wrong-signer"), ""); // The installed app has the old certificate.
  expectSuccess(await fixture.install(candidate, target));
  expect(executableOf(target)).toBe("candidate");
});

distribution("the name of the team is not enough without a certificate of Apple", async (fixture) => {
  const { candidate, target } = fixture.makeApps();
  fixture.write(join(candidate, "not-apple"), "");
  expectFailure(await fixture.install(candidate, target));
  expectOriginal(target);
});

distribution("only the last three rollbacks of the installer stay", async (fixture) => {
  const { candidate, target } = fixture.makeApps();
  const byHand = ["rollback.backup", "rollback.v250", "saved-by-hand"];
  // From the newest to the oldest.
  const names = [
    "rollback.aaaaaa",
    "rollback.selfupdate.0AB1",
    "rollback.cccccc",
    "rollback.dddddd",
    "rollback.withfile",
    ...byHand,
  ];
  for (const [index, name] of names.toReversed().entries()) {
    const folder = join(fixture.backups, name);
    fixture.makeApp(join(folder, "Nuvi.app"), name);
    if (name === "rollback.withfile") fixture.write(join(folder, "notes.txt"), "mine");
    if (!byHand.includes(name)) markRollback(folder);
    // Later than the new copy, which must stay all the same.
    const time = 1_000_000 + index + (name === "rollback.aaaaaa" ? 4_000_000_000 : 0);
    utimesSync(folder, time, time);
  }
  symlinkSync(join(fixture.backups, "saved-by-hand"), join(fixture.backups, "rollback.linked"));

  expectSuccess(await fixture.install(candidate, target));
  const left = readdirSync(fixture.backups);
  const added = left.filter((name) => ![...names, "rollback.linked"].includes(name));
  expect(added).toHaveLength(1);
  expectOriginal(join(fixture.backups, added[0] ?? "", "Nuvi.app"));
  expect(left.filter((name) => !added.includes(name)).toSorted()).toEqual(
    ["rollback.aaaaaa", "rollback.selfupdate.0AB1", "rollback.withfile", "rollback.linked", ...byHand].toSorted(),
  );
});

distribution("repeated installations keep three rollbacks", async (fixture) => {
  const { candidate, target } = fixture.makeApps();
  for (let round = 0; round < 5; round++) {
    const result = await fixture.install(candidate, target);
    expectSuccess(result);
    const newest = /^Rollback: (.+)$/m.exec(result.stdout)?.[1] ?? "";
    expect(statSync(newest).isDirectory()).toBe(true);
  }
  expect(readdirSync(fixture.backups)).toHaveLength(3);
});

distribution("a failed installation keeps every rollback", async (fixture) => {
  const { candidate, target } = fixture.makeApps();
  const names = [0, 1, 2, 3, 4].map((index) => `rollback.old${index}00`);
  for (const name of names) {
    fixture.makeApp(join(fixture.backups, name, "Nuvi.app"));
    markRollback(join(fixture.backups, name));
  }
  fixture.env.FAIL_POSTCHECK = "1";
  expectFailure(await fixture.install(candidate, target));
  const left = readdirSync(fixture.backups);
  expect(names.filter((name) => !left.includes(name))).toEqual([]);
});

distribution("a damaged rollback or staged copy leaves the original", async (fixture) => {
  const { candidate, target } = fixture.makeApps();
  fixture.fake("ditto");
  for (const copy of ["rollback.", ".Nuvi-install."]) {
    fixture.env.CORRUPT_COPY = copy;
    expectFailure(await fixture.install(candidate, target), copy);
    expectOriginal(target);
  }
});

distribution("installs where there was no app, but not from a link", async (fixture) => {
  const { candidate, target } = fixture.makeApps();
  rmSync(target, { recursive: true });
  expectSuccess(await fixture.install(candidate, target));
  const link = join(fixture.root, "candidate-link");
  symlinkSync(candidate, link);
  expectFailure(await fixture.install(link, target));
});

distribution("a failure to stage the new app leaves the original", async (fixture) => {
  const { candidate, target } = fixture.makeApps();
  fixture.fake("ditto");
  fixture.env.FAIL_COPY = ".Nuvi-install.";
  expectFailure(await fixture.install(candidate, target));
  expectOriginal(target);
});

distribution("a failure to copy anything leaves the original", async (fixture) => {
  const { candidate, target } = fixture.makeApps();
  fixture.fake("cp", "ditto");
  fixture.env.FAIL_COPY = "/";
  expectFailure(await fixture.install(candidate, target));
  expectOriginal(target);
});

distribution("a failure to move puts the original back", async (fixture) => {
  const { candidate, target } = fixture.makeApps();
  fixture.fake("mv");
  for (const move of ["original", "candidate"]) {
    fixture.env.FAIL_MOVE = move;
    expectFailure(await fixture.install(candidate, target), move);
    expectOriginal(target);
  }
});

distribution("refuses to keep the rollbacks inside an app", async (fixture) => {
  const { candidate, target } = fixture.makeApps();
  const unsafe = join(candidate, "new-backup");
  expectFailure(await fixture.install(candidate, target, unsafe));
  expect(existsSync(unsafe)).toBe(false);
  expectOriginal(target);
});

distribution("says where the original is when it cannot be put back", async (fixture) => {
  const { candidate, target } = fixture.makeApps();
  fixture.fake("mv");
  fixture.env.FAIL_MOVE = "staged";
  const result = await fixture.install(candidate, target);
  expectFailure(result);
  const applications = dirname(target);
  const originals = readdirSync(applications)
    .filter((name) => name.startsWith(".Nuvi-install."))
    .map((name) => join(applications, name, "previous-Nuvi.app"))
    .filter(existsSync);
  expect(originals).toHaveLength(1);
  expectOriginal(originals[0] ?? "");
  expect(result.stderr).toContain("Recovery required");
});

distribution("rejects an app without resources or with another identifier", async (fixture) => {
  const { candidate, target } = fixture.makeApps();
  const resources = join(candidate, "Contents/Resources/Nuvi_Nuvi.bundle");
  rmSync(resources, { recursive: true });
  expectFailure(await fixture.install(candidate, target), "resources");
  expectOriginal(target);

  fixture.info.CFBundleIdentifier = "other.app";
  fixture.makeApp(candidate);
  expectFailure(await fixture.install(candidate, target), "identifier");
  expectOriginal(target);
});

distribution("a failed check after installing puts the original back", async (fixture) => {
  const { candidate, target } = fixture.makeApps();
  fixture.env.FAIL_POSTCHECK = "1";
  const result = await fixture.install(candidate, target);
  expectFailure(result);
  expectOriginal(target);
  expect(result.stdout).not.toContain("Installed and verified");
});

distribution("a failed signature is not tried again without entitlements", async (fixture) => {
  fixture.env.FAIL_SIGN = "1";
  const result = await fixture.run("build-app.sh", "release");
  expectFailure(result);
  expect(fixture.calls("codesign").filter((args) => args.includes("--force"))).toHaveLength(1);
  expect(result.stdout).not.toContain("==> Done.");
});
