// Drops the "Always allow" rules opencode saved as `direnv *`.
//
// Choosing "Always allow" on a prompt saves a pattern made from the command's
// leading words. opencode doesn't know that `direnv exec . <command>` runs
// another command, so approving one `direnv exec . gh stack push` saved
// `direnv *`, which matches anything run through direnv in that project.
// Saved rules are evaluated after the `* * ask` baseline in
// modules/home/shared/opencode.nix and the last match wins, so such a command
// reaches the auto-mode plugin already allowed, and the plugin only reviews
// asks. A `direnv exec . node -e '…'` in frontends ran with no review at all.
//
// The rules were saved from prompts the auto-mode reviewer raised only because
// a compaction had hidden the session's earlier requests from it
// (overlays/opencode-auto-mode/compaction-summary.patch). The rows are printed
// before they go, so the log holds the old state.
//
// Deleting a row is all opencode's own PermissionSaved.remove does: no cache
// holds the rules, and they are read again on the next permission check.
//
// Dry run by default. Pass --apply to make the change.

import { homedir, hostname } from "node:os";
import { basename, join } from "node:path";
import { DatabaseSync } from "node:sqlite";

const apply = process.argv.includes("--apply");

const patterns: readonly string[] = ["direnv *"];

const database = join(process.env["XDG_DATA_HOME"] ?? join(homedir(), ".local/share"), "opencode/opencode.db");

interface SavedRule {
  readonly id: string;
  readonly resource: string;
  readonly project: string;
  readonly saved: string;
}

const toRule = (row: Readonly<Record<string, unknown>>): SavedRule => ({
  id: String(row["id"]),
  resource: String(row["resource"]),
  project: basename(String(row["worktree"] ?? row["project_id"])),
  saved: new Date(Number(row["time_created"])).toISOString(),
});

const main = async (): Promise<void> => {
  console.log(`${apply ? "applying" : "dry run, pass --apply to make changes"} on ${hostname()}`);

  const db = new DatabaseSync(database, { readOnly: !apply });
  db.exec("PRAGMA busy_timeout = 5000");

  const placeholders = patterns.map(() => "?").join(", ");
  const rules = db
    .prepare(
      `select permission.id, permission.resource, permission.project_id, permission.time_created, project.worktree
       from permission left join project on project.id = permission.project_id
       where permission.action = 'shell' and permission.resource in (${placeholders})
       order by permission.time_created`,
    )
    .all(...patterns)
    .map(toRule);

  if (rules.length === 0) {
    console.log(`no shell rules saved as ${patterns.map((pattern) => `\`${pattern}\``).join(", ")}`);
    db.close();
    return;
  }

  const remove = db.prepare("delete from permission where id = ?");
  rules.forEach((rule) => {
    console.log(`${apply ? "removing" : "would remove"}: shell \`${rule.resource}\` in ${rule.project}, saved ${rule.saved} (${rule.id})`);
    if (apply) {
      remove.run(rule.id);
    }
  });
  db.close();
};

await main();
