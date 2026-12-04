import assert from "node:assert/strict";
import { test } from "node:test";
import { createCheckpoints } from "./index.ts";

test("coalesces idle events to the latest session", async () => {
  const calls: string[] = [];
  const checkpoints = createCheckpoints({ run: async (id) => { calls.push(id); }, warn: () => {} });
  checkpoints.idle("first");
  checkpoints.idle("second");
  await checkpoints.flush();
  checkpoints.stop();
  assert.deepEqual(calls, ["second"]);
});

test("retains failed uploads for retry", async () => {
  const calls: string[] = [];
  let failures = 1;
  let warnings = 0;
  const checkpoints = createCheckpoints({
    run: async (id) => {
      calls.push(id);
      if (failures-- > 0) throw new Error("offline");
    },
    warn: () => { warnings += 1; },
  });
  checkpoints.idle("session");
  await checkpoints.flush();
  await checkpoints.flush();
  checkpoints.stop();
  assert.deepEqual(calls, ["session", "session"]);
  assert.equal(warnings, 1);
});

test("does not overlap uploads or replace a newer pending checkpoint with a failed older one", async () => {
  const calls: string[] = [];
  let reject: (error: Error) => void = () => {};
  const checkpoints = createCheckpoints({
    run: async (id) => {
      calls.push(id);
      if (id === "first") await new Promise<void>((_, rejectPromise) => { reject = rejectPromise; });
    },
    warn: () => {},
  });
  checkpoints.idle("first");
  const pending = checkpoints.flush();
  checkpoints.idle("second");
  await checkpoints.flush();
  assert.deepEqual(calls, ["first"]);
  reject(new Error("offline"));
  await pending;
  await checkpoints.flush();
  checkpoints.stop();
  assert.deepEqual(calls, ["first", "second"]);
});

test("cleanup never starts another upload", async () => {
  let calls = 0;
  const checkpoints = createCheckpoints({ run: async () => { calls += 1; }, warn: () => {} });
  checkpoints.idle("session");
  checkpoints.stop();
  await checkpoints.flush();
  assert.equal(calls, 0);
});
