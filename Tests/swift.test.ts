// The Swift tests, as one more test, so that `bun test` runs everything. To choose:
// `bun test swift`, `bun test distribution` or `swift test --filter PillViewTests`.
import { expect, test } from "bun:test";
import { resolve } from "node:path";

test("swift test", async () => {
  const suite = Bun.spawn(["swift", "test"], { cwd: resolve(import.meta.dir, ".."), stdout: "pipe", stderr: "pipe" });
  const output = await Promise.all([new Response(suite.stdout).text(), new Response(suite.stderr).text()]);
  const log = output.join("\n");
  const passed = (await suite.exited) === 0;
  // The last count is the one of the whole suite.
  console.log(passed ? log.match(/Executed \d+ tests.*/g)?.at(-1) : log);
  expect(passed, "swift test failed").toBe(true);
}, 1_800_000);
