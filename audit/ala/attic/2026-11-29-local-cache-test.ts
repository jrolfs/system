// Test a disposable Attic server without changing the user's daemon or client
// configuration. Credentials and the destination store stay in a temp folder.
import { spawn, spawnSync } from "node:child_process";
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, realpathSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const serverDirectory = process.env.ATTIC_SERVER_BIN;
const clientDirectory = process.env.ATTIC_CLIENT_BIN;
if (!serverDirectory || !clientDirectory) throw new Error("Set ATTIC_SERVER_BIN and ATTIC_CLIENT_BIN");
if (!process.argv.includes("--apply")) {
  console.log("Would start a loopback Attic server, push a unique path and restore it into an isolated Nix store.");
  process.exit(0);
}

interface CommandOptions {
  readonly environment?: NodeJS.ProcessEnv;
  readonly includeStderr?: boolean;
}

const run = (command: string, arguments_: readonly string[], options: CommandOptions = {}): string => {
  const result = spawnSync(command, arguments_, { encoding: "utf8", env: options.environment ?? process.env });
  if (result.status !== 0) throw new Error(`${command} failed: ${result.stderr}`);
  return (result.stdout + (options.includeStderr ? result.stderr : "")).trim();
};

const directory = realpathSync(mkdtempSync(join(tmpdir(), "opencode", "attic-test-")));
const endpoint = "http://127.0.0.1:18090/";
const configuration = join(directory, "server.toml");
mkdirSync(join(directory, "storage"));
writeFileSync(configuration, `
listen = "127.0.0.1:18090"
allowed-hosts = ["127.0.0.1:18090"]
api-endpoint = "${endpoint}"
[database]
url = "sqlite://${directory}/server.db?mode=rwc"
[storage]
type = "local"
path = "${directory}/storage"
[chunking]
nar-size-threshold = 65536
min-size = 16384
avg-size = 65536
max-size = 262144
[compression]
type = "zstd"
[garbage-collection]
interval = "12 hours"
default-retention-period = "30 days"
`);
const environment = {
  ...process.env,
  ATTIC_SERVER_TOKEN_RS256_SECRET_BASE64: Buffer.from(run("openssl", ["genrsa", "-traditional", "2048"])).toString("base64"),
};
run(join(serverDirectory, "atticd"), ["-f", configuration, "--mode", "check-config"], { environment });
const token = run(join(serverDirectory, "atticadm"), ["-f", configuration, "make-token", "--sub", "test", "--validity", "1h", "--pull", "system", "--push", "system", "--create-cache", "system", "--configure-cache", "system"], { environment });
const clientEnvironment = { ...process.env, XDG_CONFIG_HOME: join(directory, "config") };
mkdirSync(join(clientEnvironment.XDG_CONFIG_HOME, "attic"), { recursive: true });
writeFileSync(join(directory, "token"), token, { mode: 0o600 });
writeFileSync(join(clientEnvironment.XDG_CONFIG_HOME, "attic/config.toml"), `default-server = "test"\n[servers.test]\nendpoint = "${endpoint}"\ntoken-file = "${directory}/token"\n`);
const server = spawn(join(serverDirectory, "atticd"), ["-f", configuration], { env: environment, stdio: "ignore" });
try {
  const ready = await (async (): Promise<boolean> => {
    for (const attempt of Array.from({ length: 50 }, (_, index) => index)) {
      try {
        await fetch(`${endpoint}nix-cache-info`);
        return true;
      } catch {
        await new Promise(resolve => setTimeout(resolve, 100 + attempt * 10));
      }
    }
    return false;
  })();
  if (!ready) throw new Error("Attic did not start");
  const client = (arguments_: readonly string[]): string => run(join(clientDirectory, "attic"), arguments_, { environment: clientEnvironment });
  client(["cache", "create", "system", "--public"]);
  const fixture = join(directory, "attic-roundtrip");
  writeFileSync(fixture, `Attic round-trip test ${directory}\n`);
  const path = run("nix-store", ["--add", fixture]);
  client(["push", "system", path]);
  const info = await fetch(`${endpoint}system/${path.split("/").at(-1)?.slice(0, 32)}.narinfo`).then(response => response.text());
  if (!info.includes(`StorePath: ${path}`) || !info.includes("Sig: system:")) throw new Error("Missing signed narinfo");
  const publicKey = run(join(clientDirectory, "attic"), ["cache", "info", "system"], { environment: clientEnvironment, includeStderr: true }).match(/system:[A-Za-z0-9+/=]+/)?.[0];
  if (!publicKey) throw new Error("Could not read cache public key");
  const destination = join(directory, "destination");
  run("nix", ["copy", "--from", `${endpoint}system`, "--to", `local?root=${destination}`, "--option", "trusted-public-keys", publicKey, path]);
  if (readFileSync(`${destination}${path}`, "utf8") !== readFileSync(path, "utf8")) throw new Error("Restored content differs");
  console.log("PASS: config validation, token-file auth, signed push, trusted-key Nix download and identical restored content.");
  console.log(`Test state retained at ${directory}`);
} finally {
  server.kill("SIGTERM");
}
