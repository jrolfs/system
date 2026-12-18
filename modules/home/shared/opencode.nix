{
  config,
  lib,
  pkgs,
  ...
}:

# opencode, set up the way Claude Code is: settings generated here, MCP servers
# shared through programs.mcp (mcp.nix), and the binary installed system-wide by
# modules/shared/packages.nix. Zed's OpenCode agent runs that same binary
# (`opencode acp`), so both read this config.
#
# API keys are the declarative fallback. OpenAI's built-in ChatGPT sign-in can
# supply a saved account instead, without changing the separate Foundry route.
#
# Keys come from the files secrets.nix writes, through opencode's own
# `{file:…}` substitution, so a key reaches opencode and nothing else. A
# provider is listed only on hosts whose manifest entries give it a key file,
# so no host offers a provider it could never use. Foundry OpenAI is on every
# host. Foundry Anthropic has its own manifest entries, on adrian only, which
# keeps Claude Code's Foundry wrapper (claude-accounts.nix) off ala and irulan.
#
# A manifest entry doesn't guarantee the file. secrets.nix only warns when it
# can't read a secret from 1Password, so a switch can finish with the file
# still missing. A `{file:…}` naming a missing file doesn't stop opencode
# either. It becomes an empty string, with a warning in opencode.log, so a
# Foundry provider missing its resource file is still listed and fails when
# used, with `ENOTFOUND .services.ai.azure.com`. The background service
# outlives its clients and doesn't watch ~/.config/api-keys, so once a missing
# file is written, `/reload` picks it up.
#
# TODO: work through what we built for Claude Code across machines, once this
# has settled, and decide what each needs here.
# - Keying: Claude files a thread under its working directory
#   (~/.claude/projects/<slug>). opencode keys a project by its repo's first
#   commit and keeps everything in one SQLite database
#   (~/.local/share/opencode/opencode.db).
# - Conversation sync: claude-sync carries the shared memory below, not
#   opencode's SQLite database. Never sync that live file.
# - Moving threads: claude-mv-project re-keys a store when its directory moves,
#   and wt-relocate runs it per worktree. Probably moot if commit keying holds
#   across worktrees.
# - Handoff: wt handoff/restore carry a worktree's dirty state, push/pull
#   claude-sync (shared memory included), and carry the worktree's latest
#   opencode conversation, encrypted (documentation/OPENCODE.md).
# - Zed: claude-zed-sync carries and moves Zed's agent-panel thread records, and
#   resume-zed / claude-zed-threads list ACP threads with resume commands.
#   Check what opencode's ACP agent keeps itself.
# - Kitty: worktree/switch.py swaps panes on `wt switch` and leaves the Claude
#   pane alone. Likely moot if threads follow the project.
# - MCP: shared below. Remote servers need opencode's own OAuth once per
#   machine (sign in through `/mcps`).

let
  # The entry's name decides how it loads: opencode looks for a terminal client
  # plugin's entry point as `tui.*` in its directory, ignoring package.json
  # exports, while the server plugins here load from `index.ts`.
  localPlugin =
    name: entry: source:
    pkgs.runCommandLocal name
      {
        nativeBuildInputs = [ pkgs.nodejs ];
      }
      ''
        cp ${source}/*.ts .
        node --test ${entry}.test.ts
        install -Dm644 ${entry}.ts $out/${entry}.ts
      '';

  syncPlugin = localPlugin "opencode-claude-sync" "index" ./opencode-sync;
  routingPlugin = localPlugin "opencode-task-router" "index" ./opencode-router;
  paddingPlugin = localPlugin "opencode-kitty-padding" "tui" ./opencode-kitty-padding;

  # opencode provider ID to the bootstrap secrets.json entry holding its key.
  # Qwen would be `alibaba` (pay-as-you-go DashScope, international endpoint)
  # once it has an entry.
  keys = {
    anthropic = "anthropic-api-key";
    openai = "openai-api-key";
  };

  available = lib.filterAttrs (_: entry: config.secrets.files ? ${entry}) keys;

  files = config.secrets.files;

  # Adrian gets the key and resource for Foundry's Anthropic-compatible
  # endpoint. Foundry names its own deployments and has no model-list endpoint,
  # so they're declared here, matching what the resource serves: Opus 5 and
  # Opus 5.5, with no Sonnet. Haiku 4.5 is left out because Foundry serves it
  # only through a deployment of its own ("does not support deploymentless
  # inference"), and the resource has none. It takes the key as `x-api-key`,
  # which is what `apiKey` sends, and
  # wants the `/v1` on the base URL. The resource name is a secret too, so it's
  # substituted into the URL from its file.
  foundry = files ? foundry-api-key && files ? foundry-resource;

  foundryProvider = {
    name = "Microsoft Foundry (Anthropic)";
    canonical = "anthropic";
    package = "@opencode/ai/providers/anthropic-compatible";
    settings = {
      baseURL = "https://{file:${files.foundry-resource}}.services.ai.azure.com/anthropic/v1";
      apiKey = "{file:${files.foundry-api-key}}";
    };
    models = lib.genAttrs [ "claude-opus-5-5" "claude-opus-5" ] (id: {
      modelID = id;
    });
  };

  # A provider of its own, so Foundry usage never lands on the direct OpenAI
  # account or ChatGPT sign-in. The Azure runtime sends `api-key` rather than a
  # bearer token, and serves both Responses and images from this resource.
  foundryOpenai = files ? foundry-openai-api-key && files ? foundry-openai-resource;
  foundryOpenaiProvider = {
    name = "Microsoft Foundry (OpenAI)";
    canonical = "openai";
    package = "@opencode/ai/providers/azure/responses";
    settings = {
      baseURL = "https://{file:${files.foundry-openai-resource}}.services.ai.azure.com/openai/v1";
      apiKey = "{file:${files.foundry-openai-api-key}}";
    };
    models = lib.genAttrs [
      "gpt-6.2-astra"
      "gpt-5.4"
      "gpt-6.2-sol"
      "gpt-6-astra"
      "gpt-5.5"
    ] (id: {
      modelID = id;
    }) // {
      "gpt-image-2.5-sunburst" = {
        modelID = "gpt-image-2.5-sunburst";
        type = "image";
        package = "@opencode/ai/providers/azure/images";
      };
    };
  };

  # The auto-mode review pipeline, cheapest first. Each stage either decides
  # (allow, deny or ask) or abstains to the next. Jev's asks fall through to
  # Claude too. If Claude asks or every stage abstains, the action is a prompt.
  #
  # - static: fixed rules, no network. Denies known-dangerous commands and
  #   allows plain read-only ones.
  # - TypeSafe's Jev, where this host has the key: a typed decision model
  #   that answers with calibrated confidence in tens of milliseconds. Below
  #   0.9 confidence an allow abstains and a deny asks. Asks reach the stronger
  #   reviewer, so Jev only settles clear cases. Because it receives the pending
  #   action and visible transcript, the key is provisioned only on Ala and Irulan.
  # - A Claude model as the reviewer of last resort: the plugin's two-pass
  #   review (quick triage, then reasoning on anything flagged) under its
  #   built-in policy, which follows Claude Code's auto mode. Sonnet through
  #   Anthropic on Ala and Irulan, or Opus 5.5 on Adrian because its Foundry
  #   resource has no Sonnet. This reviewer is pinned so changing the session's
  #   model doesn't change who judges a request.
  reviewers = [
    { type = "static"; }
  ]
  ++ lib.optional (config.secrets.files ? typesafe-api-key) {
    type = "decision";
    model = "typesafe-ai/jev-latest";
    apiKeyFile = config.secrets.files.typesafe-api-key;
    fallbackOnAsk = true;
  }
  ++ [
    (
      {
        type = "llm";
      }
      // lib.optionalAttrs (available ? anthropic) { model = "anthropic/claude-sonnet-5-5"; }
      // lib.optionalAttrs (!(available ? anthropic) && foundry) { model = "foundry/claude-opus-5-5"; }
    )
  ];

  # Models for the memory plugin's hidden agents, from whichever provider this
  # host has: a fast one for recall (every turn) and extraction (each idle
  # session), a stronger one for the occasional consolidation pass. Left to
  # the session's model these would fail on opencode's free models, which
  # reject a request without its shell tool. Foundry has no Haiku (above), so
  # Opus 5 is its fast one.
  memoryModels =
    if available ? anthropic then
      {
        fast = "anthropic/claude-haiku-4-5";
        strong = "anthropic/claude-sonnet-5-5";
      }
    else if foundry then
      {
        fast = "foundry/claude-opus-5";
        strong = "foundry/claude-opus-5-5";
      }
    else
      null;

  # Route by capabilities for now. Cost, provider priority and account budgets
  # could filter or rank this pool later, but must not weaken the fixed reviewer.
  delegatedModels =
    lib.optionals (available ? openai) [
      {
        model = "openai/gpt-6-luna";
        description = "Straightforward, bounded lookups, summaries and simple boilerplate with clear requirements.";
      }
      {
        model = "openai/gpt-6.1-sol";
        description = "Deep code tracing, difficult debugging, algorithms and reasoning-heavy implementation.";
      }
    ]
    ++ lib.optionals (available ? anthropic) [
      {
        model = "anthropic/claude-sonnet-5-5";
        description = "Everyday feature implementation, refactoring, research and code review of moderate complexity.";
      }
      {
        model = "anthropic/claude-opus-5-5";
        description = "Architecture, ambiguous requirements, cross-module changes and high-risk system configuration or security work.";
      }
    ];

  # The terminal half of Zed's "OpenCode Worktree" agent. Both open the
  # worktree's last session on the background service, or start one when it
  # has none, so whichever comes second joins the first. Sessions match on
  # their exact directory, and Zed's is the worktree root, so this runs from
  # the root rather than from wherever the shell happens to be.
  worktreeSession = pkgs.writeShellApplication {
    name = "oc";
    runtimeInputs = [ pkgs.git ];
    text = ''
      root=$(git rev-parse --show-toplevel 2>/dev/null || pwd -P)
      exec ${lib.getExe pkgs.opencode} --continue "$@" "$root"
    '';
  };
in
{
  home.packages = [ worktreeSession ];

  programs.opencode = {
    enable = true;

    # Installed system-wide by modules/shared/packages.nix.
    package = null;

    enableMcpIntegration = true;

    # The terminal client's settings, cli.json in opencode 2 (tui.json was the
    # old client's). The `system` theme takes the terminal's own colors.
    cli = {
      theme.name = "system";
      animations = true;

      # Keep the tab set and navigation alive while reclaiming its screen space.
      # Visibility is transient, so showing it doesn't rewrite these defaults.
      tabs = {
        mode = "on";
        layout = "vertical";
        visible = false;
        indicators = "status";
      };
      keybinds."session.tab.toggle" = "<leader>shift+t";

      session = {
        sidebar = "hide";
        scrollbar = true;
        image_preview = true;
      };
      prompt.image_preview = true;
      diffs.wrap = "none";

      # The local client patch reuses one Kitty notification ID, clears it on
      # focus, and expires it even if the client is killed before cleanup.
      attention = {
        notifications = true;
        sound = false;
        notification_timeout = 15000;
      };

      # V2 support is experimental, so keep the upstream-recommended pin.
      # Updates stay explicit here rather than prompting from every client.
      plugins = [
        {
          package = "vimcode@git+https://github.com/oribarilan/vimcode.git#v0.19.2";
          options.updateCheck = false;
        }

        # The padding handling the neovim config gives nvim, for the same
        # panes (jrolfs/neovim, kitty-padding.lua).
        { package = "${paddingPlugin}"; }

        # Per-client Unix socket, not a server plugin. The renderer lives in
        # the patched full TUI so the pager uses the same rows and theme.
        { package = "${pkgs.kitty-scrollback-local}/integrations/opencode"; }
      ];
    };

    settings = {
      providers =
        lib.mapAttrs (_: entry: { settings.apiKey = "{file:${files.${entry}}}"; }) available
        // lib.optionalAttrs foundry { foundry = foundryProvider; }
        // lib.optionalAttrs foundryOpenai { foundry-openai = foundryOpenaiProvider; };
    }
    # New sessions start on Foundry rather than whatever opencode would pick,
    # possibly from its free tier: Opus 5.5 where Foundry Anthropic is (adrian),
    # GPT-6.2 Sol elsewhere (ala, irulan). A session's own choice still wins.
    // (
      if foundry then
        {
          model = "foundry/claude-opus-5-5";
          small_model = "foundry/claude-opus-5";
        }
      else
        lib.optionalAttrs foundryOpenai { model = "foundry-openai/gpt-6.2-sol"; }
    )
    // {

      # Claude Code's instructions, which opencode 2 no longer reads by itself
      # (it looks for AGENTS.md only). A relative entry is matched upwards from
      # the session's directory to the project root, whichever config declares
      # it, so this one line picks up every CLAUDE.md on the way, nested ones
      # included, the way Claude Code does. A repo with both files gets both.
      instructions = [
        "CLAUDE.md"
        "${config.home.homeDirectory}/.claude/CLAUDE.md"
      ];

      # Skills under ~/.claude/skills and a project's .claude/skills are read
      # natively. Skills that arrive inside Claude Code plugins are not, so
      # worktrunk's comes from its package instead. Not wt-switch-create, which
      # drives Claude Code's EnterWorktree tool.
      skills = [ "${pkgs.worktrunk}/share/skills/worktrunk/worktrunk" ];

      commands.resume-claude = {
        description = "Find a Claude Code thread and continue it in OpenCode";
        template = builtins.readFile ./opencode-resume-claude.md;
      };

      # Something like Claude Code's auto mode. opencode 2 allows every action
      # unless a rule says otherwise, so everything starts at `ask`, and the
      # plugin reviews each ask before it reaches a prompt: fixed checks first
      # (dangerous shell commands denied, common read-only ones allowed), then
      # the reviewers above with the conversation as context. Anything they
      # can't decide, or any failure, stays a prompt.
      #
      # opencode has no model-checked mode of its own yet
      # (anomalyco/opencode#37564). The plugin is a patched build of an exact
      # release (pkgs.opencode-auto-mode in overlays/default.nix, which says
      # what the patch changes), loaded from its store path. It is young and is
      # trusted with approvals: read the changes before bumping it.
      #
      # The last matching rule wins, so the memory plugin's tools, which only
      # touch its memory folder, run without a review.
      permissions = [
        {
          action = "*";
          resource = "*";
          effect = "ask";
        }
        {
          action = "memory_*";
          resource = "*";
          effect = "allow";
        }
      ];

      plugins = [
        {
          package = "${pkgs.opencode-auto-mode}";
          options = {
            classifiers = reviewers;
            auditLog = true;
          };
        }

        # This must load before the memory plugin: pull before its catch-up and
        # recall, then push completed memory writes, including its hidden forks.
        {
          package = "${syncPlugin}";
          options.command = lib.getExe pkgs.claude-sync;
        }

        # Claude Code's memory, shared: opencode reads and writes the same
        # ~/.claude/projects/<project>/memory/ folder, in the same format, so
        # either tool picks up what the other saved. It recalls relevant
        # memories before each turn and saves new ones once a session goes
        # idle, through the hidden agents configured below. claude-sync
        # carries the folder between machines as it already does. Pinned to
        # an exact release, loaded from npm.
        { package = "opencode-claude-memory@2.2.1"; }

        # Each shell command runs in its directory's direnv environment,
        # loaded fresh per command (`direnv export json` in its working
        # directory) and applied to that command only, never to the shared
        # server. An .envrc that hasn't been allowed fails the command rather
        # than running it without its environment. The V1 plugins
        # (simonwjackson/opencode-direnv and friends) don't load in opencode 2.
        { package = "@madsoftwaredev/opencode-direnv@0.1.2"; }
      ]
      ++ lib.optional (files ? typesafe-api-key && delegatedModels != [ ]) {
        package = "${routingPlugin}";
        options = {
          apiKeyFile = files.typesafe-api-key;
          model = "jev-latest";
          candidates = delegatedModels;
          fallbackModel = if available ? anthropic then "anthropic/claude-opus-5-5" else "openai/gpt-6.1-sol";
          minConfidence = 0.8;
          timeoutMs = 5000;
        };
      };
    }
    // lib.optionalAttrs (memoryModels != null) {
      agents = {
        opencode-memory-recall.model = memoryModels.fast;
        opencode-memory-extract.model = memoryModels.fast;
        opencode-memory-dream.model = memoryModels.strong;
      };
    };
  };
}
