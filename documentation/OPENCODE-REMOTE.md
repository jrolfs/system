# Sandboxed OpenCode continuations on Irulan

## Status

Implemented on the `opencode-sandbox` branch, not deployed. Eight Rust tests and
five plugin/API tests pass on macOS and Linux, including a large native CLI
export between disposable servers. Ala's and Irulan's full configurations
evaluate, and the Linux CLI and both VM runners build. VM startup, slot
reassignment, polkit and firewall smoke tests are still required before using
this for real work. The existing `agent` VM and Telegram bot are unchanged.

## Commands

After building and activating this branch on the client and Irulan:

```sh
wt sandbox push                       # files only, create a new remote session
wt sandbox push --session ses_...      # files and an idle top-level conversation
wt sandbox list                       # sandbox IDs, running state, repo, branch
wt sandbox connect <sandbox-id>        # activate once, then resume that continuation
wt sandbox pull <sandbox-id>           # fetch remote work for local review
wt sandbox stop <sandbox-id>           # free its VM slot, retain its state
```

`opencode-remote` accepts the same arguments without the `wt sandbox` prefix.
The client uses the SSH host `irulan`, with batch authentication. `connect`
creates a loopback-only SSH tunnel and passes the worktree's server password
through the client environment. Closing the client leaves the VM running.
Two VMs may run concurrently, each with two vCPUs and 2 GiB of RAM. Stop one
before activating a third worktree.

The first `connect` pins the latest uploaded checkpoint. Every later `connect`
resumes that workspace and conversation, including after `stop`. New uploads
only update standby data. There is deliberately no reset command yet: do not
delete state directories to refresh an activated continuation containing work.
Sandbox IDs identify the repository, source hostname and source worktree path.

Run `pull` from a checkout of the same origin repository, with the remote
conversation and its commands idle. It writes only a Git ref under
`refs/opencode-remote/returned/<sandbox-id>/` and a private conversation export
under `$XDG_STATE_HOME/opencode-remote/returns/` (normally `~/.local/state/`).
It prints the exact ref and a `git diff HEAD <ref>` command. Review before
applying changes yourself. Neither the checkout nor its index is replaced.
The conversation is not imported into the original local database: historical
message IDs already exist there, and reimporting them can fail. Returning to
the original local conversation remains a manual decision, not a history merge.

## Automatic checkpoints

`modules/home/shared/opencode.nix` generates `~/.config/opencode/remote.json`
and installs the idle-checkpoint plugin. Only `github.com/jrolfs/system` is
initially allowlisted. Edit that declaration, not the generated file, to change
automatic export policy. A manual `push` bypasses this allowlist for that upload
only. `OPENCODE_REMOTE_CONFIG` selects a different policy file for testing.

The plugin waits ten quiet seconds after a top-level idle event, coalesces events
to the latest session in its location, and serializes uploads. The CLI rechecks
the allowlist, session directory, idle status and update timestamp before upload.
Non-Git locations and origins outside the allowlist are skipped. A failed upload
logs a warning and retries after 60 seconds while that plugin instance remains
loaded. The retry queue is in memory: shutdown can lose a pending checkpoint.
Use manual `push --session` to confirm an important checkpoint before leaving.
File changes outside conversation activity do not trigger an idle event.

## Decisions

Each active worktree gets a separate Cloud Hypervisor VM. Automatic uploads
require an explicit repository allowlist. A manual upload does not add the
repository to that list. The existing `agent` VM and Telegram bot are separate.

Checkpointing and activation are different operations. An upload creates an
immutable standby checkpoint, not an overlay onto an active remote worktree.
Once activated, remote files and conversation history remain authoritative
until the user explicitly takes them back. Local and remote agents must not
both be treated as the authoritative continuation.

## Transfer format and storage

The snapshot format follows `wt handoff`: the snapshot commit's first parent
is the source HEAD, its tree contains tracked and nonignored untracked files,
and trailers record the branch, source host and original path. Staged and
unstaged changes are combined, as they are in the existing handoff helper.
Ignored files, submodule working-directory changes and Git LFS content are
not transferred implicitly.

Unlike `wt handoff`, sandbox checkpoints do not push to the repository's
origin. A Git bundle and optional native OpenCode session export travel over
SSH. Neither side copies OpenCode's live database. Source paths are metadata,
never destinations for host-side extraction.

Host state lives under `/var/lib/opencode-sandboxes`, owned privately by Jamie.
`/etc/opencode-sandboxes.json` describes its root and slot count. The receiver
imports Git objects into a private bare repository per worktree, retains refs
for immutable checkpoints, and discards redundant bundles. The guest sees only
its own bare repository, read-only at `/repository`, and its pinned metadata at
`/checkpoint`. No checkout or project hooks run on the host. The first checkout
sets HEAD to the source commit and restores the snapshot as dirty files.

Uploads still send full reachable Git history over the network. There is no
incremental transport, retention limit or pruning command yet. Old conversations
and checkpoint refs accumulate on disk. An upload archive is limited to 2 GiB
and each JSON file to 64 MiB. Previously committed secrets are part of Git
history even if now ignored, and conversation exports may contain sensitive tool
results. Neither allowlisting nor `.gitignore` is a secret scanner.

## Isolation

Irulan has 16 GB of RAM. Standby checkpoints use disk only. A bounded number
of prebuilt VM slots avoids evaluating a new NixOS system for every upload.
Each running slot belongs to exactly one worktree. Reassignment requires the
old VM and its virtiofs daemons to stop first. Each worktree retains separate
workspace, OpenCode state, password and writable Nix storage between starts.
Its store overlay and `/nix/var` database use separate persistent disk images.

Guests cannot see another worktree's files or Git directory, Irulan's home,
SSH agent, credentials, Docker socket or Nix daemon. Only the host Nix store
is shared read-only. Provider traffic goes through the existing host-side key
proxies. Network rules must reject private networks and traffic between guests,
including the existing Telegram VM.

The receiver stores Git objects and JSON files rather than extracting project
files on the host. Git checkout and repository-supplied code run inside the
guest. Worktree contents, session exports and later return bundles are
sensitive even though provider keys are not intentionally transferred.

No global MCP credentials or memory-sync credentials are copied into guests.
Additional integrations need an explicit decision about what authority to give
the sandbox. A session transfer is conversation history, not migration of live
processes, terminals or in-flight tool calls. Transfer only idle sessions.

Imported sessions use the built-in `build` agent. Foundry model selections map
to Anthropic, Anthropic and OpenAI selections are retained, and unsupported
provider selections fall back to the guest default. Parent/fork, permissions and
revert state are not carried over. Referenced local files and media, ignored
dependencies, private-origin access and external services are not provisioned
by conversation transfer. Guests have Nix, devenv, direnv, Node and pnpm, but
repository-specific setup and any hooks must run inside the VM.

The VM can use the provider proxies and therefore spend their API balances.
This is filesystem and network isolation, not a model-usage budget. The host's
Nix store is visible read-only, so secrets must never be placed in that store.

## Verification

```sh
nix build .#darwinConfigurations.ala.pkgs.opencode-remote --no-link
OPENCODE_REMOTE_API_TEST=1 node --test modules/home/shared/opencode-remote/*.test.ts
ssh irulan 'nix eval --raw "$HOME/.config/system.opencode-sandbox#nixosConfigurations.irulan.config.system.build.toplevel.drvPath"'
```

Before deployment is considered verified, use disposable repositories to check:

- Manual and automatic uploads, including offline retry and an unallowlisted
  repository that must not upload automatically.
- Dirty-file and native conversation continuation without model execution first.
- Two different worktrees in distinct VMs, third-slot refusal, stop/reassignment,
  and resumption with each worktree's Nix database and files intact.
- New local uploads while remote edits exist, proving they remain untouched.
- Host SSH/HTTP, LAN, tailnet, IPv6 and cross-VM access denied from the guest,
  while public DNS/HTTPS and provider proxy traffic work.
- Return of remote commits and dirty files into review refs, with source HEAD,
  checkout and index unchanged, plus rejection of guest-created export symlinks.
- No restart or state change to the existing `agent` VM or Telegram bot.
