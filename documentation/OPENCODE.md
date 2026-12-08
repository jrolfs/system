# OpenCode alongside Claude Code

`modules/home/shared/opencode.nix` declares OpenCode's settings and plugin
options through Home Manager. Supporting plugin sources live beside it under
`opencode-sync/`. The auto-permission plugin is pinned and patched in
`overlays/default.nix`. Do not edit the generated
`~/.config/opencode/opencode.json` directly.

## Terminal preferences

`programs.opencode.cli` in `modules/home/shared/opencode.nix` declares the
terminal preferences written to `~/.config/opencode/cli.json`. Changes made
through OpenCode's settings screen can be overwritten by the next switch.

Session tabs start hidden. Press **Ctrl+x, Shift+t** to show or hide the vertical
stack on the left. Tab navigation and the open tab set remain active while the
stack is hidden. The visibility toggle lasts for this client only and does not
rewrite `cli.json`. Narrow windows retain OpenCode's horizontal fallback.

Notifications are enabled without sound for completed sessions, errors and
requests for input, using OpenCode's existing event handling and focus checks.
Child-session completions do not create desktop notifications. In Kitty, one
notification ID per OpenCode client replaces the preceding alert instead of
accumulating notifications. Focusing the client or closing it removes its alert.
The alert also expires after 15 seconds if the client cannot clean up. Clicking
it focuses the originating terminal pane, not a particular OpenCode session.
Other terminals retain OpenCode's normal notification transport.

The `tabs.visible`, `session.tab.toggle`, and `attention.notification_timeout`
settings come from `overlays/opencode/client-ui.patch`, not upstream OpenCode.
The overlay also supplies the Kitty notification transport. The
patch keeps these policies declarative without depending on private render-tree
structure or running a second notification event watcher. Revisit it when
upstream offers equivalent controls.

## Foundry providers

`foundry-openai` is **Microsoft Foundry (OpenAI)** on every host. Its explicit
deployment list is:

- `gpt-6.2-astra`
- `gpt-6.2-sol`
- `gpt-6-astra`
- `gpt-5.4`
- `gpt-5.5`
- `gpt-image-2.5-sunburst`

The five chat models appear in `/models`, for example
`foundry-openai/gpt-6.2-sol`. Sunburst is registered as an image model for image
generation, not as a session model. Requests use Azure's Responses and image
runtimes through the resource's `/openai/v1` endpoint. Catalog metadata is
inherited from OpenAI where the deployment ID matches a catalog model.

The `foundry` provider is **Microsoft Foundry (Anthropic)**, on Adrian only, with
its own deployment list, permission reviewer and memory agents. The direct
Anthropic provider stays on Ala and Irulan. The direct `openai` provider,
including ChatGPT sign-in and its API-key fallback, is unchanged. The delegation
pool doesn't include Foundry models.

New sessions start on:

| Machine | Default model |
| --- | --- |
| Adrian | `foundry/claude-opus-5-5` |
| Ala, Irulan | `foundry-openai/gpt-6.2-sol` |

A session's own model choice still takes precedence.

Bootstrap's `foundry-openai-api-key` and `foundry-openai-resource` manifest entries
materialize separate `0600` files on every host. They reference the same
1Password fields as the existing Adrian-only `foundry-api-key` and
`foundry-resource` entries. Keeping the entries separate keeps Claude Code's
Foundry wrapper off Ala and Irulan. Secret values and the
resource name are substituted from files at runtime, never written to the Nix
store.

After publishing a bootstrap manifest change, update this flake's `bootstrap`
input before switching. Activation provisions missing files through 1Password.
An Irulan switch needs its service account to have access to that vault.

This separates configured providers, not Azure permissions: the shared resource
key can access any deployment that Azure permits, including Anthropic. Enforcing
model-level isolation would require separately scoped Azure credentials.

## What is shared

- Instructions: the repository's `CLAUDE.md` files and `~/.claude/CLAUDE.md`.
- Skills: OpenCode discovers `.claude/skills` and `~/.claude/skills` natively.
  Worktrunk's skill comes from the installed package, not Claude's plugin loader.
- MCP declarations: `modules/home/shared/mcp.nix` feeds both clients. OAuth
  credentials are separate. Sign in to OpenCode's servers through `/mcps`.
- Memory: `opencode-claude-memory` uses Claude's existing
  `~/.claude/projects/<canonical-repo>/memory/` directory, including from linked
  worktrees. No conversion or extra memory store is needed.

Claude commands, agents, and plugins are not automatically interchangeable with
OpenCode's equivalents. The existing `/resume-zed` command is Claude-specific.

## One session from Zed and the terminal

Zed's **OpenCode Worktree** agent and the `oc` command open the same
conversation for a worktree, whichever starts first:

```sh
oc                     # this worktree's last session, or a new one
oc --prompt "..."      # flags pass through to opencode
```

Both run on OpenCode's background service (`opencode service status`), and both
pick the worktree's most recently updated top-level session that isn't archived.
That is the rule `opencode --continue` already follows. Sessions match on their
exact directory, so `oc` runs from the worktree root, which is also the
directory Zed uses. A worktree with no session gets a new one.

The plain **OpenCode** agent in Zed is unchanged: every thread is a new session
on a private server. Don't keep one session open there and on the background
service at the same time, because two servers would each run its turns.

To start a fresh conversation for both, run plain `opencode` from the worktree
root. Its session becomes the one `oc` and Zed pick once it has its first
prompt.

How the two clients see each other:

- The terminal client renders whatever the server emits for its session, so it
  shows a turn started in Zed as it runs.
- Zed only streams turns it started itself. A turn started in the terminal
  appears in Zed after the thread is reopened, which replays the history.
- Closing the thread in Zed detaches it without stopping the session, since the
  running turn may be the terminal's. Zed's stop button only stops Zed's own
  turn.
- Every new thread from this agent lands on the worktree's last session, so two
  such threads in one worktree are the same conversation.
- The entry sets no default model, mode or effort, because Zed would apply them
  to the continued session and override what the terminal had chosen. A new
  session starts from this repo's OpenCode defaults.
- After a switch that changes the OpenCode version, the first client to start
  replaces a background service running the old version, as the terminal
  client always has. Turns running on the old service end with it.

`opencode acp` has no shared mode upstream. `--service` and `--continue` come
from `overlays/opencode/acp-shared-service.patch`.

## Browse a conversation in Kitty or Rex

Press **Ctrl+S**, then **]** in the source pane. The Neovim overlay opens over
that pane and shows the full OpenCode transcript with the TUI's Markdown,
colors, and tool rows. For Claude Code it reads only the session that matches
the pane's foreground process. If it cannot identify the session or get a
snapshot, it shows the terminal's own scrollback instead. Inline images are
not transferred.

Use normal Neovim navigation (`gg`, `/`, `G`) and yank plain text. In a visual
selection, **Shift+Enter** inserts without submitting. **Ctrl+Enter** runs an
OpenCode selection in shell mode without changing the prompt draft. It is
disabled for Claude Code. **Ctrl+C** closes the overlay and restores focus.
In the shell, **Ctrl+L** moves the visible output into scrollback and keeps
the draft. Rex does not bind **Ctrl+S**, then **[** because its capture API
cannot restrict the view to the last command. Kitty retains that binding.

### Activation and preview cleanup

The shared macOS config enables this on Ala and Adrian. nix-darwin installs
the `rex-app` Homebrew cask and manages the pane header, toolbar, and true-color
preferences. Home Manager generates the Rex palette from the same pinned Kitty
theme, but Rex still needs a one-time import on each Mac. The two patches in
`overlays/` carry the viewer and renderer changes, so neither machine needs a
preview checkout or an unpublished fork.

Both the patched OpenCode client and the Nix-packaged viewer are needed. A
Home Manager activation installs the Kitty and Rex bindings, the viewer-only
Neovim init, and the OpenCode CLI plugin. It does not require restarting the
shared OpenCode service. Keep existing panes running and test from a new pane
with the patched `opencode` on `PATH`. The renderer is in the client binary,
so `/reload` in an older client cannot enable it.

1. Review the system diff before switching: a switch includes other changes
   in the checkout. Home Manager backs up colliding unmanaged files under
   `~/.home-manager-backups/`, including the preview `rex/init.lua` and
   `opencode/cli.json` if present.
2. Test Kitty first. Use its normal config, not
   `~/.config/kitty-local/scrollback.conf` or the standalone preview launcher.
   Keep those overrides as backups until a fresh Kitty window opens the
   packaged viewer and **Ctrl+L** preserves the draft.
3. In Rex, use **Reload Config** or `rex config reload`. Open a new shell to
   load its **Ctrl+L** widget, then launch a new OpenCode client in that shell.
   If using an existing idle Zsh prompt, `source ~/.config/zsh/init/rex.zsh`
   loads just the widget. Check that neither `REX_CONFIG` nor
   `OPENCODE_CLI_CONFIG_CONTENT` still points to a preview checkout.
4. In Rex, use **Import Theme File** to import and select
   `~/.config/rex/themes/gruvbox-material-dark-soft-kitty`. The CLI equivalent,
   if Remote Control is already enabled, is:

   ```sh
   rex -C CLIENT do client.theme.import \
     path="${XDG_CONFIG_HOME:-$HOME/.config}/rex/themes/gruvbox-material-dark-soft-kitty"
   ```

   Confirm **Force theme palette for text** is off in **Settings → Terminal →
   Colors**. The generated theme matches Kitty's palette, but remapping RGB
   text can still tint OpenCode's neutral grays. Leave OpenCode on `system`.
   The nix-darwin preferences hide pane headers and keep the toolbar visible.

If an OpenCode overlay shows only recent output, verify that the source
pane's foreground PID has a snapshot at `~/.cache/ksb/oc-PID.sock`. The
`/snapshot` response must contain `ansi`, not just a flattened transcript.
`OPENCODE_LOCAL_SCROLLBACK=0` on a new client disables that renderer and
leaves terminal scrollback available.

## Continue a Claude conversation

`resume-claude` opens the same Bun/React/Ink picker as `resume-zed`, but includes
terminal Claude Code threads as well as Zed/ACP threads and continues the
selection in OpenCode:

```sh
resume-claude                  # this directory
resume-claude --repo           # every current git worktree
resume-claude --all            # all local Claude projects
resume-claude -d /path/to/repo
resume-claude --all --import UUID
resume-claude --all --import UUID --into /new/directory
```

`claude-opencode-threads` lists threads without importing them. Piped output
includes exact resume commands. OpenCode's `/resume-claude` command uses that
listing to help find a thread without loading every transcript into context.
Run the shell function to open the imported session, since a slash command
cannot replace the conversation it is running inside.

The helper converts the saved active parent chain into OpenCode V2's session
transfer format and imports it through `opencode session import`. A saved
compaction summary replaces the earlier context as it does in Claude. User and
assistant text retain their roles. Historical tool calls and results become
text, never pending executable calls. Private thinking, provider signatures,
images and document attachments are not transferred. Placeholders and import
warnings make omissions visible. Claude's system records, permissions and
provider selection are not carried over. OpenCode uses its own configuration.
No model is run during the import, and the original Claude JSONL is untouched.

Each Claude UUID maps to one stable OpenCode session ID. Picking it again
resumes that continuation without overwriting OpenCode work or importing later
Claude changes. Missing working directories require an explicit `--into DIR`.
The temporary transfer file is private and removed after import. There is no
direct database access or database sync. The helper is packaged with
`pkgs.claude-helpers`, so script changes require a switch before using the
installed command.

## Memory sync

The Nix-built `opencode-claude-sync` plugin calls the same patched `claude-sync`
binary as Claude's hooks. It uses the existing encrypted B2 backend and
`~/.claude-sync` credentials. It does not add a backend or change sync scope.

1. It pulls before the memory plugin loads, including startup extraction of
   earlier conversations.
2. The first prompt in each top-level session pulls again before memory recall.
3. Successful `memory_save` and `memory_delete` tools queue a push after two
   quiet seconds. This includes the memory plugin's background extraction and
   consolidation sessions, which can finish after the main answer.
4. Transfers are serialized across plugin instances in the same server. Failed
   transfers retain pending writes and retry after 30 seconds. A failed initial
   pull blocks automatic pushes until a pull succeeds, not the conversation.

Plugin unload attempts a final flush. Force-killing the server can prevent a
pending upload. Direct file edits outside the memory tools do not trigger an
upload either. In either case, `claude-sync push -q` sends the files manually.
The plugin does not coordinate transfers with a separate Claude process or a
manually invoked `claude-sync`; avoid simultaneous manual transfers.

`wt handoff` already pushes `claude-sync`, and `wt restore` pulls it before
restoring worktrees, which covers shared memory. A handoff
does not wait for an extraction agent that is still running, so let extraction
finish before moving machines or push again afterwards.

## Moving a conversation with `wt handoff`

OpenCode's conversations live in its own SQLite database. Do not sync that live
file with `claude-sync` or a file-sync service. A conversation moves between
machines explicitly, with the worktree it belongs to:

```sh
wt handoff --preview    # shows which session each worktree would carry
wt handoff              # files, plus this worktree's latest conversation
wt restore <worktree>   # on the other machine: files, then the conversation
wt handoff --no-session # files only
```

A handoff exports the worktree's most recently updated top-level session and
its child sessions through `opencode session export`. It compresses them and
encrypts them to claude-sync's age identity (`~/.claude-sync/age-key.txt`,
which activation provisions on every host), then commits the result to
`refs/wip-opencode/<worktree>`. The snapshot names that commit in a
`Wt-OpenCode` trailer.

The encryption is not optional. Anyone who can read the repository can fetch a
pushed ref, whether or not GitHub's UI lists it, and `jrolfs/system` is public.
An export holds tool output, file contents and MCP results as well as the
messages, and `--sanitize` strips exactly the parts needed to continue.

The conversation ref is replaced on each handoff rather than chained like the
snapshots, so earlier copies become unreachable instead of accumulating. A
handoff deletes any conversation ref that no snapshot names any more.

A session that is still running is left behind with a warning. Hand off again
once it is idle. Restore imports into the restored worktree, keeping the
session ID. When that ID already exists locally, which is the normal case on
the way back, restore replaces the local copy only if every local message is in
the incoming one. If both machines continued the conversation, the local copy
is kept, and the helper says how to take the incoming copy instead. The
`opencode session import` exit status does not show an ID conflict, so the
helper confirms each import by reading the session back.

OpenCode 2.2.5 truncates large `session export` output written to a pipe, at a
multiple of 64 KiB. The helper writes exports to files and checks that each
parses before using it. `dotfiles/home/.config/worktrunk/bin/wt-opencode-session`
implements this, and `wt-handoff` and `wt-restore` call it.

## Automatic permissions

The global default remains `ask`. Static safety denials run first. On hosts
with a TypeSafe key (Ala and Irulan), Jev then handles confident decisions. Its
`fallbackOnAsk = true` option is provided by the local plugin patch: an `ask`,
including a low-confidence deny, reaches the immediately following LLM reviewer.
An explicit deny does not fall through. The option is off unless declared.

The final reviewer is Sonnet on Ala and Irulan and Opus through Foundry on
Adrian. If it asks, or no reviewer can decide, OpenCode prompts the user.
The reviewer is independent of the model doing the work.

Decisions are logged at `~/.local/state/opencode-auto-mode/decisions.jsonl`.
The memory plugin's log is under
`~/.claude/opencode-memory/<canonical-repo>/opencode-memory.log`. Its background
agents have their own configured models and billing, regardless of the current
conversation's model.

## Delegated model routing

Where a host has a TypeSafe key and direct OpenAI or Anthropic keys, the Nix-built
`opencode-task-router` selects a model for new built-in `explore` and `general`
subagent calls. The pool and capability descriptions are declared in
`modules/home/shared/opencode.nix`:

| Model | Intended tasks |
| --- | --- |
| GPT-6 Luna | Straightforward lookups, summaries and boilerplate |
| Claude Sonnet 5.5 | Everyday implementation, refactoring and review |
| GPT-6.1 Sol | Deep code tracing, debugging and reasoning-heavy implementation |
| Claude Opus 5.5 | Architecture, ambiguous requirements and high-risk cross-module work |

Only models with keys on this host enter the declared pool. At delegation time,
the router also removes unavailable, disabled and non-tool-using models. Jev
receives the delegated task and capability descriptions, not the parent
conversation. It does not consider cost, provider priority or account balances.

A choice below 0.8 confidence, a malformed answer, or a failed five-second
request uses Opus, or Sol on an OpenAI-only host. If that fallback is unavailable,
the delegation inherits its usual model. The only eligible model is used
directly when the pool has just one.

Explicit tool-level models, agent-specific model settings, custom agents and
resumed subagents are left alone. The primary session, hidden memory agents and
permission reviewer are never rerouted. This does not create delegations by
itself or change whether the primary agent is allowed to delegate.

Selections appear in the OpenCode server log under `opencode-task-router`, with
the session, agent, selected model and routing reason, without the task text.
Adrian has no TypeSafe key and does not load this router.
