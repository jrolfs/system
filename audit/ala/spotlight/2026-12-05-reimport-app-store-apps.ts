// MAS reports no apps although mdls can read their App Store IDs and both
// volumes have indexing enabled. Reimport only the six managed app bundles,
// without rebuilding the volume index or changing Spotlight or update settings.
// Dry run by default. --apply submits the imports and checks whether metadata
// searches and mas list recover. It never installs or upgrades an app.
import { spawnSync } from "node:child_process";
import { existsSync } from "node:fs";

const apply = process.argv.includes("--apply");
const apps = ["1Password for Safari", "Cloud Baby Monitor", "Fantastical", "Flighty", "Velja", "Xcode"] as const;
const paths = apps.map(name => `/Applications/${name}.app`).filter(path => existsSync(path));

const run = (command: string, arguments_: readonly string[]): string => {
  const result = spawnSync(command, arguments_, {
    encoding: "utf8",
    env: { ...process.env, MAS_NO_AUTO_INDEX: "1" },
    timeout: 30_000,
  });
  if (result.status !== 0) throw new Error(`${command} failed: ${result.error?.message ?? result.stderr}`);
  return `${result.stdout}${result.stderr}`.trim();
};

const query = "kMDItemAppStoreAdamID == *";
const count = (): number => Number(run("/usr/bin/mdfind", ["-onlyin", "/Applications", "-count", query]));
console.log(run("/usr/bin/mdutil", ["-s", "/", "/System/Volumes/Data"]));
console.log(`Searchable App Store apps before: ${count()}`);
console.log(run("mas", ["list"]));
paths.forEach(path => {
  console.log(`${path}: ${run("/usr/bin/mdls", ["-raw", "-name", "kMDItemAppStoreAdamID", path])}`);
});
if (!apply) {
  console.log(`Would mdimport ${paths.length} installed bundles, then observe the query for up to one minute.`);
  process.exit(0);
}

console.log(run("/usr/bin/mdimport", paths) || "Submitted targeted imports.");
const observe = async (remaining: number): Promise<number> => {
  const found = count();
  console.log(`Searchable App Store apps: ${found}`);
  if (found >= paths.length || remaining === 0) return found;
  await new Promise<void>(resolve => setTimeout(resolve, 5_000));
  return observe(remaining - 1);
};
const found = await observe(12);
console.log(run("mas", ["list"]));
console.log(found >= paths.length
  ? "Targeted reimport restored search results."
  : "Searches still omit managed apps. Receipt fallback is still needed; no whole-volume reset attempted.");
