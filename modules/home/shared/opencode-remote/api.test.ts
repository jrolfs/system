import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdtemp, mkdir, open, readFile, rm } from "node:fs/promises";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { test } from "node:test";

interface SessionInformation {
  id: string;
  location: { directory: string };
  parentID?: string;
  permissions?: unknown;
  revert?: unknown;
}

interface SessionTransfer {
  info: SessionInformation;
  messages: readonly unknown[];
  location?: { directory: string };
}

interface ApiResponse<T> {
  data: T;
}

interface ShellInformation {
  readonly id: string;
  readonly status: string;
  readonly exit?: number;
}

test("native transfers import into a new directory without running a model", {
  skip: process.env.OPENCODE_REMOTE_API_TEST !== "1",
  timeout: 60_000,
}, async () => {
  const directory = await mkdtemp(join(tmpdir(), "opencode-remote-api-"));
  const server = createServer();
  await new Promise<void>((resolve) => { server.listen(0, "127.0.0.1", resolve); });
  const address = server.address();
  assert(address && typeof address !== "string");
  const port = address.port;
  await new Promise<void>((resolve) => { server.close(() => { resolve(); }); });
  const source = join(directory, "source");
  const destination = join(directory, "destination");
  const targetHome = join(directory, "target-home");
  await Promise.all([mkdir(source), mkdir(destination), mkdir(targetHome)]);
  const child = spawn("opencode", ["serve", "--hostname", "127.0.0.1", "--port", String(port)], {
    cwd: directory,
    env: {
      ...process.env,
      HOME: directory,
      XDG_CONFIG_HOME: join(directory, "config"),
      XDG_DATA_HOME: join(directory, "data"),
      XDG_STATE_HOME: join(directory, "state"),
      XDG_CACHE_HOME: join(directory, "cache"),
      OPENCODE_DB: join(directory, "test.db"),
      OPENCODE_PASSWORD: "disposable-api-test",
    },
    stdio: "ignore",
  });
  const targetListener = createServer();
  await new Promise<void>((resolve) => { targetListener.listen(0, "127.0.0.1", resolve); });
  const targetAddress = targetListener.address();
  assert(targetAddress && typeof targetAddress !== "string");
  const targetPort = targetAddress.port;
  await new Promise<void>((resolve) => { targetListener.close(() => { resolve(); }); });
  const target = spawn("opencode", ["serve", "--hostname", "127.0.0.1", "--port", String(targetPort)], {
    cwd: targetHome,
    env: {
      ...process.env,
      HOME: targetHome,
      XDG_CONFIG_HOME: join(targetHome, "config"),
      XDG_DATA_HOME: join(targetHome, "data"),
      XDG_STATE_HOME: join(targetHome, "state"),
      XDG_CACHE_HOME: join(targetHome, "cache"),
      OPENCODE_DB: join(targetHome, "test.db"),
      OPENCODE_PASSWORD: "disposable-api-test",
    },
    stdio: "ignore",
  });
  const request = async <T = unknown>(path: string, body?: unknown, requestPort = port): Promise<T> => {
    const response = await fetch(`http://127.0.0.1:${requestPort}${path}`, {
      method: body === undefined ? "GET" : "POST",
      headers: {
        authorization: `Basic ${Buffer.from("opencode:disposable-api-test").toString("base64")}`,
        "content-type": "application/json",
      },
      body: body === undefined ? undefined : JSON.stringify(body),
      signal: AbortSignal.timeout(5_000),
    });
    assert(response.ok, `${path}: ${response.status} ${await response.clone().text()}`);
    return response.json() as Promise<T>;
  };
  try {
    const healthy = await (async (): Promise<boolean> => {
      for (let attempt = 0; attempt < 100; attempt += 1) {
        try { await request("/api/info"); await request("/api/info", undefined, targetPort); return true; } catch { await delay(200); }
      }
      return false;
    })();
    assert(healthy, "disposable OpenCode server did not start");
    const created = await request<ApiResponse<SessionInformation>>("/api/session", { location: { directory: source }, title: "transfer test" });
    const empty = await request<ApiResponse<SessionTransfer>>(`/api/experimental/session/${created.data.id}/export`);
    const fixture = `Remember the fixture, without running a model. ${"x".repeat(512 * 1024)}`;
    await request("/api/experimental/session/import", {
      ...empty.data,
      info: { ...empty.data.info, id: "ses_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" },
      messages: [{ id: "msg_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", type: "user", time: { created: Date.now() }, text: fixture }],
      location: { directory: source },
    });
    const exported = await request<ApiResponse<SessionTransfer>>("/api/experimental/session/ses_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/export");
    const file = await open(join(directory, "export.json"), "wx", 0o600);
    try {
      const cli = spawn("opencode", ["session", "export", "--server", `http://127.0.0.1:${port}`, "ses_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"], {
        env: { ...process.env, OPENCODE_PASSWORD: "disposable-api-test" },
        stdio: ["ignore", file.fd, "ignore"],
      });
      const status = await new Promise<number | null>((resolve, reject) => {
        cli.once("error", reject);
        cli.once("exit", resolve);
      });
      assert.equal(status, 0);
    } finally {
      await file.close();
    }
    const transfer: SessionTransfer = JSON.parse(await readFile(join(directory, "export.json"), "utf8"));
    assert(JSON.stringify(transfer.messages) === JSON.stringify(exported.data.messages), "native CLI export must retain the complete large transcript");
    transfer.info.id = "ses_0123456789abcdef0123456789abcdef01234567";
    delete transfer.info.parentID;
    delete transfer.info.permissions;
    delete transfer.info.revert;
    transfer.info.location = { directory: destination };
    transfer.location = { directory: destination };
    const imported = await request<ApiResponse<SessionInformation>>("/api/experimental/session/import", transfer, targetPort);
    assert.equal(imported.data.location.directory, destination);
    assert.equal(imported.data.id, transfer.info.id);
    const messages = await request(`/api/session/${imported.data.id}/message`, undefined, targetPort);
    assert(JSON.stringify(messages).includes(fixture));
    const active = await request<ApiResponse<Readonly<Record<string, unknown>>>>("/api/session/active", undefined, targetPort);
    assert.deepEqual(active.data, {});
    const shell = await request<ApiResponse<ShellInformation>>("/api/shell", { command: "true", cwd: destination, timeout: 5_000 }, targetPort);
    const finished = await (async (): Promise<ShellInformation> => {
      for (let attempt = 0; attempt < 100; attempt += 1) {
        const information = await request<ApiResponse<ShellInformation>>(`/api/shell/${shell.data.id}`, undefined, targetPort);
        if (information.data.status !== "running") return information.data;
        await delay(20);
      }
      throw new Error("disposable shell did not exit");
    })();
    assert.equal(finished.exit, 0);
  } finally {
    await Promise.all([child, target].map(async (process) => {
      process.kill("SIGTERM");
      await new Promise<void>((resolve) => { if (process.exitCode !== null) resolve(); else process.once("exit", () => { resolve(); }); });
    }));
    await rm(directory, { recursive: true, force: true });
  }
});
