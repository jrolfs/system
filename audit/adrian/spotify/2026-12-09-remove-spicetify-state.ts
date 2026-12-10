// Removes what the old spicetify setup left behind, once
// modules/darwin/spicetify.nix builds Spotify with spicetify-nix instead.
//
// The Homebrew cask plus a launchd agent (org.nixos.spicetify-watcher) used to
// run `spicetify backup apply` against /Applications/Spotify.app on every
// Spotify update. That left three directories nothing reads any more:
//
// - ~/.config/spicetify: the switch removes home-manager's links into it, but
//   the CustomApps/ and Extensions/ directories spicetify made stay behind.
// - ~/.local/share/spicetify: the agent's launchd.log, 157 MB on adrian after
//   3,306 failed runs once App Management refused its writes.
// - ~/.local/state/spicetify: spicetify's backup of the stock xpui.spa and its
//   extracted copies, for an app bundle that is gone.
//
// Spotify's own data in ~/Library/Application Support/Spotify is not touched.
//
// Run it after switching to the configuration that drops the agent. It refuses
// while the agent or home-manager's links are still in place, because either
// means the switch hasn't happened and the directories would come back. It
// applies to ala as much as adrian, and the output names the machine it ran on.
//
// Dry run by default. Pass --apply to make the change.

import { spawnSync } from "node:child_process";
import { existsSync, lstatSync, readdirSync, readlinkSync, rmSync } from "node:fs";
import { homedir, hostname, userInfo } from "node:os";
import { join } from "node:path";

const apply = process.argv.includes("--apply");
const home = homedir();

const agentLabel = "org.nixos.spicetify-watcher";
const agentPlist = join(home, "Library/LaunchAgents", `${agentLabel}.plist`);

const targets: readonly string[] = [
  join(home, ".config/spicetify"),
  join(home, ".local/share/spicetify"),
  join(home, ".local/state/spicetify"),
];

interface Entry {
  readonly path: string;
  readonly bytes: number;
  readonly symlinkTarget: string | null;
}

const walk = (path: string): readonly Entry[] => {
  const stat = lstatSync(path);
  if (stat.isSymbolicLink()) {
    return [{ path, bytes: 0, symlinkTarget: readlinkSync(path) }];
  }
  if (!stat.isDirectory()) {
    return [{ path, bytes: stat.size, symlinkTarget: null }];
  }
  return readdirSync(path).flatMap((name) => walk(join(path, name)));
};

const megabytes = (bytes: number): string => `${(bytes / 1024 / 1024).toFixed(1)} MB`;

const agentLoaded = (): boolean =>
  spawnSync("launchctl", ["print", `gui/${userInfo().uid}/${agentLabel}`], { stdio: "ignore" }).status === 0;

const main = (): void => {
  console.log(`${apply ? "applying" : "dry run, pass --apply to make changes"} on ${hostname()}`);

  if (existsSync(agentPlist) || agentLoaded()) {
    console.log(`${agentLabel} is still installed, so switch to the spicetify-nix configuration first`);
    process.exitCode = 1;
    return;
  }

  const present = targets.filter((target) => existsSync(target));
  const managed = present
    .flatMap(walk)
    .filter((entry) => entry.symlinkTarget?.startsWith("/nix/store/") ?? false);

  if (managed.length > 0) {
    managed.forEach((entry) => console.log(`still linked by home-manager: ${entry.path}`));
    console.log("switch to the spicetify-nix configuration first");
    process.exitCode = 1;
    return;
  }

  targets
    .filter((target) => !present.includes(target))
    .forEach((target) => console.log(`absent: ${target}`));

  present.forEach((target) => {
    const entries = walk(target);
    const bytes = entries.reduce((total, entry) => total + entry.bytes, 0);
    console.log(`${apply ? "removing" : "would remove"}: ${target} (${entries.length} entries, ${megabytes(bytes)})`);
    if (apply) {
      rmSync(target, { recursive: true, force: true });
    }
  });

  if (present.length === 0) {
    console.log("nothing left to remove");
  }
};

main();
