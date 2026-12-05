{ config, lib, pkgs, hostname, inputs, ... }:

# The commands for working on this configuration from a shell: nix-switch,
# nix-rebuild, nix-update and nix-search. One definition for every machine,
# nix-switch as a command on PATH and the rest as aliases in
# ~/.config/zsh/init/nix.zsh (which .zshrc sources), with each platform
# supplying only what differs: how it rebuilds, and on macOS the Homebrew flags. The two used to be separate hand-written copies, and drifted:
# Linux had a bare alias with none of the flags.
#
# nix-switch takes:
#
#   --pull              fast-forward the tree being switched first, from any
#                       directory
#   --update            refresh flake.lock first, all inputs or, with
#   --update=<input>    --update=nixpkgs, just that one (repeat for several)
#   --worktree          switch the worktree of this repo the shell is in
#   --worktree=<branch> switch the worktree with that branch checked out
#   --main              switch the main checkout, even from inside a worktree
#   --home              activate home-manager alone: the dotfiles, generated
#                       files, its activation steps and launch agents, with no
#                       sudo and none of the system's activation
#   --attach            watch the switch that is running, from anywhere,
#                       including over SSH, or say how the last one went
#
# plus whatever the platform adds, and passes anything else through to the
# rebuild.
#
# Every switch runs in a dtach session of its own, so it outlives whatever
# started it. A closed window, a dropped SSH connection or a side panel that
# dies leaves it running, and --attach picks it up again. Each one is also
# recorded, and kept as a log in ~/.local/state/nix-switch/logs named for when
# it started and the system generation it left the machine on, with -failed
# after a failure and -home for --home. Only one switch runs at a time.
#
# --home leaves home.packages behind. useUserPackages installs them through
# the system's per-user profile, which only a full switch replaces, so a
# command added or changed there needs one, and --home says when it does.
#
# --update has to be asked for: the rebuild only ever reads the lock,
# which is what makes a bare nix-switch reproducible, so moving inputs
# underneath it silently would cost more than the keystrokes save. The lock
# change is left uncommitted on purpose, to be reviewed with the switch that
# used it.
#
# Run from inside a worktree under ~/.config/.system with none of the last
# three, nix-switch switches that worktree and says so, because testing a
# branch is the usual reason to be there. It is limited to that directory
# because a worktree can end up anywhere: `wt restore` recreates one at
# whatever path it had on the machine that handed it off, and that is how a
# stale migration-era worktree once sat in ~/.homesick/repos. Switching to one
# of those by accident would be hard to notice and slow to undo, so outside
# ~/.config/.system it takes --worktree. Either way the switch lasts until the
# next one: a later nix-switch from the main checkout puts main back.
#
# A worktree is still built as a git flake, so untracked files are left out of
# it until they are `git add`ed, and a new module that isn't staged evaluates
# as if it did not exist.

let
  inherit (lib) mkOption types;

  cfg = config.nixCommands;

  # Baked in rather than read from $NIX_CONFIG_DIR and $(hostname -s) when the
  # shell starts. That variable is a home.sessionVariables entry, which lands in
  # hm-session-vars.sh, which nothing here sources — nix-darwin's /etc/zshenv
  # reads only its own set-environment, and home-manager's zsh integration is
  # inert while .zshrc is a lifted dotfile. The aliases were expanding to
  # `--flake #ala`.
  #
  # The hostname is the one this configuration was evaluated for, and it is what
  # selected this configuration in the first place, so asking the running system
  # was only ever a slower route to the same answer — and a wrong one if the
  # machine is mid-rename.
  directory = "${config.home.homeDirectory}/.config/system";
  flake = "${directory}#${hostname}";

  # Where worktrunk puts this repo's worktrees, from the `worktree-path` entry
  # for it in dotfiles/home/.config/worktrunk/config.toml. Only used to decide
  # whether a bare nix-switch should pick up the worktree it's run from; an
  # explicit --worktree finds the tree through git wherever it lives.
  worktrees = "${config.home.homeDirectory}/.config/.system";

  # The wrapper modules/shared/home-activation.nix builds, as the tree being
  # switched defines it, so --home runs that tree's activation rather than
  # this one's.
  configurations =
    if pkgs.stdenv.hostPlatform.isDarwin then "darwinConfigurations" else "nixosConfigurations";
  homeActivation = "${configurations}.${hostname}.config.system.build.homeActivation.${config.home.username}";

  # The running switch's dtach socket, the raw recording of the latest switch,
  # and the logs of all of them.
  state = "${config.xdg.stateHome}/nix-switch";

  # `script` gives the switch a terminal of its own inside the session, so nix
  # still draws its progress and sudo can still ask for a password, and records
  # everything that terminal is sent. BSD's always returns the command's status
  # and flushes each write with -F. util-linux's needs -e and -f for the same,
  # and takes the command as one string.
  record =
    if pkgs.stdenv.hostPlatform.isDarwin
    then ''/usr/bin/script -q -F -a $raw $self "$@"''
    else ''${lib.getExe' pkgs.util-linux "script"} -q -f -e -a -c "$self ''${(j: :)''${(q)@}}" $raw'';

  # The recording is what the terminal was sent, escape sequences and all, with
  # nix's progress line redrawn over itself many times a second. The log keeps
  # what a reader wants from it: the text, and each line as it last stood.
  # Flushed line by line, since it also cleans up a switch as it streams.
  clean = pkgs.writeText "nix-switch-clean.pl" ''
    BEGIN { $| = 1 }
    s/\e\][^\a\e]*(?:\a|\e\\)//g;
    s/\e\[[0-?]*[ -\/]*[@-~]//g;
    s/\e[()][0-9A-Za-z]//g;
    s/\e[=>78]//g;
    s/\r+(\n?)\z/$1/;
    s/^.*\r//;
    s/[\x00-\x08\x0b-\x1f\x7f]//g;
  '';

  # Every flake input, for completing --update=<input> and nix-update's
  # arguments. Taken from the flake that built this configuration, so it's
  # exactly the set flake.lock knows about.
  inputNames = lib.concatStringsSep " "
    (builtins.attrNames (removeAttrs inputs [ "self" ]));

  flagSpecs = lib.concatMapStrings
    (flag: " \\\n          '${flag.pattern}[${flag.description}]'")
    cfg.flags;

  flagCases = lib.concatMapStrings
    (flag: "      ${flag.pattern}) ${flag.action} ;;\n")
    cfg.flags;

  # A command rather than a shell function, so it can be run from places that
  # never source nix.zsh: worktrunk aliases (`wt land` in .config/wt.toml
  # switches back to main after a merge), hooks, other scripts. It never
  # changes the calling shell's state, so nothing was lost by moving it out.
  #
  # The body is a function so `return` keeps working in the platform's
  # beforeSwitch, which was written for one.
  nixSwitch = pkgs.writeScriptBin "nix-switch" # zsh
    ''
      #!${pkgs.zsh}/bin/zsh -f

      zmodload zsh/datetime
      zmodload -F zsh/stat b:zstat

      self=''${0:A}
      dtach=${pkgs.dtach}/bin/dtach
      state='${state}'
      socket='${cfg.socket}'
      raw=$state/current.raw
      logs=$state/logs

      # Prints the tree to build. `mode` is auto (no flag), main, here (a bare
      # --worktree) or branch (--worktree=<branch>). A worktree is recognised
      # by its git common directory being the main checkout's, so a directory
      # under ${worktrees} that belongs to some other repo falls back to main
      # rather than being switched to.
      tree_for() {
        local mode=$1 branch=$2 main='${directory}' tree common

        case $mode in
          main)
            print -r -- $main
            return
            ;;
          branch)
            tree=$(git -C $main worktree list --porcelain \
              | awk -v ref="refs/heads/$branch" '/^worktree /{p=substr($0,10)} $0=="branch " ref {print p}')
            if [[ -z $tree ]]; then
              print -u2 "nix-switch: no worktree has $branch checked out"
              return 1
            fi
            print -r -- $tree
            return
            ;;
        esac

        if [[ $mode == auto && $PWD/ != '${worktrees}'/* ]]; then
          print -r -- $main
          return
        fi

        tree=$(git -C $PWD rev-parse --show-toplevel 2>/dev/null)
        common=$(git -C $PWD rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
        if [[ $common == $main/.git ]]; then
          print -r -- $tree
        elif [[ $mode == auto ]]; then
          print -r -- $main
        else
          print -u2 "nix-switch: $PWD is not in a worktree of $main"
          return 1
        fi
      }

      # Builds and runs the home-manager activation alone, as the user, then
      # checks the system's per-user profile for the packages it expects.
      home_switch() {
        local tree=$1 result packages
        shift
        local -a references

        result=$(nix build --no-link --print-out-paths --show-trace "$@" \
          "$tree#${homeActivation}") || return
        $result/activate || return

        packages=$(readlink $result/generation/home-path)
        references=(''${(f)"$(nix-store --query --references /etc/profiles/per-user/$USER 2>/dev/null)"})
        if (( ! ''${references[(Ie)$packages]} )); then
          print -u2 "nix-switch: home.packages changed, and only a full switch installs them"
        fi
      }

      clock() { printf '%d:%02d' $(( $1 / 60 )) $(( $1 % 60 )) }

      # The system generation the machine is on, as the number in its profile
      # link.
      generation() {
        local link=$(readlink /nix/var/nix/profiles/system)
        link=''${link#system-}
        print -r -- ''${link%-link}
      }

      # Lines for the log alone. Appended to the recording, they land between
      # whatever the switch printed around them.
      note() { print -r -- "$@" >> $raw }

      # A switch is running while its session's runner is. The socket alone can
      # outlive it, when the dtach that owns it is killed.
      alive() {
        [[ -S $socket && -e $state/current.pid ]] && kill -0 $(<$state/current.pid) 2>/dev/null
      }

      # The switch's own exit status, which a dtach client has no way to pass on:
      # it exits 0 however the session ended.
      finish() {
        if [[ -e $state/current.status ]]; then
          return $(<$state/current.status)
        fi
        if alive; then
          print -u2 "nix-switch: detached, and the switch carries on · nix-switch --attach to go back"
          return 75
        fi
        print -u2 "nix-switch: the switch ended without saying how, see $raw"
        return 70
      }

      # Streams the recording until the switch ends, for a caller with no
      # terminal for dtach to attach. Cleaned up like the log unless it is going
      # to a terminal, which is what would make sense of its escape sequences.
      follow() {
        if [[ -t 1 ]]; then
          recording
        else
          recording | ${pkgs.perl}/bin/perl -p ${clean}
        fi
      }

      recording() {
        local offset=0 size finished waited=0

        # The runner writes its pid first thing, but dtach -n returns before
        # the runner has started.
        until [[ -e $state/current.pid || -e $state/current.status ]] || (( waited++ >= 50 )); do
          sleep 0.1
        done

        while :; do
          alive || finished=1
          size=$(zstat +size $raw 2>/dev/null) || size=0
          if (( size > offset )); then
            tail -c +$(( offset + 1 )) $raw | head -c $(( size - offset ))
            offset=$size
          fi
          (( finished )) && return
          sleep 0.25
        done
      }

      # Runs the switch in a dtach session: attached here when there is a
      # terminal to attach, and streamed otherwise. Without a detach key, since
      # leaving is closing the terminal, which the session survives, and a
      # client that let go early would hand the side panel or `wt land` a status
      # for a switch that is still running.
      session() {
        mkdir -p $logs
        rm -f $socket $state/current.{pid,status}
        : >| $raw

        if [[ -t 0 && -t 1 ]]; then
          NIX_SWITCH_SESSION=runner $dtach -c $socket -E -r winch -z $self "$@"
        else
          NIX_SWITCH_SESSION=runner $dtach -n $socket -E -z $self "$@" || return
          follow
        fi
        finish
      }

      # Inside the session: records the switch, then saves the recording as its
      # log. The header and the footer are for the log alone.
      runner() {
        local started=$EPOCHSECONDS code kind name
        print -r -- $$ > $state/current.pid

        # A switch started in the background, as the side panel's kitty is,
        # inherits SIGINT and SIGQUIT ignored, and passes that on to everything
        # it runs. Ctrl+C would then reach the switch and do nothing.
        trap - INT QUIT

        note "nix-switch  ${hostname}, $(strftime '%Y-%m-%d %H:%M:%S' $started)"
        note "command     nix-switch ''${(j: :)''${(q-)@}}"
        note "directory   $PWD"
        note "system      $(generation)"
        note

        NIX_SWITCH_SESSION=run ${record}
        code=$?

        note
        note "finished    $(strftime '%Y-%m-%d %H:%M:%S' $EPOCHSECONDS), after $(clock $(( EPOCHSECONDS - started )))"
        note "exit        $code"
        note "system      $(generation)"

        if (( ''${argv[(I)--home]} )); then
          kind=home
        else
          kind=system-$(generation)
        fi
        name=$(strftime '%Y-%m-%d-%H%M%S' $started)-$kind''${''${code:#0}:+-failed}.log
        ${pkgs.perl}/bin/perl -p ${clean} < $raw >| $logs/$name
        ln -sfn logs/$name $state/last.log

        print -r -- $code > $state/current.status
        rm -f $state/current.pid
        return $code
      }

      # --attach: into the running switch, after a replay of what it has printed
      # so far, since dtach keeps no scrollback. With none running, how the last
      # one went.
      attach() {
        if ! alive; then
          report
          return
        fi
        if [[ -t 0 && -t 1 ]]; then
          print -ru2 -- "nix-switch: attaching to the running switch · ctrl+\\ leaves it running"
          cat $raw
          $dtach -a $socket -r winch -z
        else
          follow
        fi
        finish
      }

      # The last switch's log, its end, and more of it when it failed.
      report() {
        local log=$state/last.log
        if [[ ! -e $log ]]; then
          print -r -- "nix-switch: no switch running, and none recorded yet"
          return
        fi
        log=''${log:A}
        print -r -- "nix-switch: no switch running. The last one: $log"
        print
        if [[ $log == *-failed.log ]]; then
          tail -n 30 $log
        else
          tail -n 3 $log
        fi
      }

      # Where a nix-switch typed at a shell begins. The platform's delegate may
      # hand the switch to something else, like the side panel, which runs
      # nix-switch again from there.
      start() {
        if (( ''${argv[(I)--attach]} )); then
          attach
          return
        fi
        if alive; then
          print -u2 "nix-switch: a switch is already running · nix-switch --attach to watch it"
          return 75
        fi
      ${cfg.delegate}
        session "$@"
      }

      main() {
        local update=no pull=no home=no mode=auto branch= tree ${cfg.locals}
        local -a rest inputs

        for argument in "$@"; do
          case "$argument" in
            --pull) pull=yes ;;
            --update) update=yes ;;
            --update=*) update=yes; inputs+=("''${argument#--update=}") ;;
            --home) home=yes ;;
            --main) mode=main ;;
            --worktree) mode=here ;;
            --worktree=*) mode=branch; branch=''${argument#--worktree=} ;;
      ${flagCases}      *) rest+=("$argument") ;;
          esac
        done

        tree=$(tree_for $mode $branch) || return

        if [[ $tree != '${directory}' ]]; then
          print -u2 "nix-switch: switching worktree $(git -C $tree branch --show-current) ($tree#${hostname})"
          [[ $mode == auto ]] && print -u2 "            --main switches ${directory} instead"
        fi

        # Before --update: the update rewrites flake.lock, which a pull
        # afterwards would collide with.
        if [[ $pull == yes ]]; then
          git -C $tree pull --ff-only || return
        fi

        if [[ $update == yes ]]; then
          nix flake update --flake $tree "''${inputs[@]}" || return
        fi

        local commit=$(git -C $tree rev-parse --short HEAD 2>/dev/null)
        [[ -n $(git -C $tree status --porcelain 2>/dev/null) ]] && commit+=", with uncommitted changes"
        note "tree        $tree at $commit"
        note

        if [[ $home == yes ]]; then
          home_switch $tree "''${rest[@]}"
          return
        fi

      ${cfg.beforeSwitch}
        ${cfg.switch} --flake "$tree#${hostname}" --show-trace "''${rest[@]}"
      }

      # The same script runs at three depths: as typed, as the runner inside the
      # dtach session, and as the switch itself inside the runner's recording.
      case $NIX_SWITCH_SESSION in
        runner) runner "$@" ;;
        run) unset NIX_SWITCH_SESSION; main "$@" ;;
        *) start "$@" ;;
      esac
    '';
in
{
  options.nixCommands = {
    switch = mkOption {
      type = types.str;
      description = "Command line that switches to the flake, before `--flake`.";
    };

    build = mkOption {
      type = types.str;
      description = "Command line that builds the flake, before `--flake`.";
    };

    locals = mkOption {
      type = types.str;
      default = "";
      description = "Extra `name=value` locals for nix-switch, for platform flags to set.";
    };

    flags = mkOption {
      default = [ ];
      description = "Platform flags for nix-switch, each a case pattern and the zsh it runs.";
      type = types.listOf (types.submodule {
        options = {
          pattern = mkOption { type = types.str; };
          action = mkOption { type = types.str; };
          description = mkOption {
            type = types.str;
            description = "Shown beside the flag when completing.";
          };
        };
      });
    };

    beforeSwitch = mkOption {
      type = types.lines;
      default = "";
      description = "zsh run after --pull and --update, just before the switch.";
    };

    delegate = mkOption {
      type = types.lines;
      default = "";
      description = ''
        zsh run first, before any argument is read, that may hand the whole
        nix-switch off to something else and `return` its status. The
        arguments are still in "$@". If that something else fails, it can call
        `session "$@"` to run the switch here after all, or `attach` to watch
        one it left running.
      '';
    };

    socket = mkOption {
      type = types.str;
      readOnly = true;
      default = "${state}/session.sock";
      description = "The dtach socket of the switch that is running, for `dtach -p` to type into.";
    };
  };

  # On fpath through ~/.config/zsh/completions, so compinit finds it by its
  # #compdef line. It can't be registered from nix.zsh: that is sourced before
  # compinit runs, when compdef doesn't exist yet.
  config.xdg.configFile."zsh/completions/_nix-switch".text = # zsh
    ''
      #compdef nix-switch nix-update

      _nix_switch_worktrees() {
        local -a branches
        branches=(''${(f)"$(git -C '${directory}' worktree list --porcelain 2>/dev/null | sed -n 's|^branch refs/heads/||p')"})
        _describe 'worktree branch' branches
      }

      case $service in
        nix-update)
          _arguments '*:flake input:(${inputNames})'
          ;;
        nix-switch)
          _arguments \
            '--pull[fast-forward the tree being switched first]' \
            '--home[activate home-manager alone, without the system]' \
            '(- *)--attach[watch the running switch, or show how the last one went]' \
            '*--update=-[refresh flake.lock first, all inputs or the one named]::flake input:(${inputNames})' \
            '(--main)--worktree=-[switch a worktree: this one, or the branch named]::worktree branch:_nix_switch_worktrees' \
            '(--worktree)--main[switch ~/.config/system even from a worktree]'${flagSpecs}
          ;;
      esac
    '';

  # Quoted wherever the flake reference appears: unquoted, zsh's extendedglob
  # reads the `#` in `system#<host>` as a pattern operator, finds no file
  # matching it, and refuses to run the command.
  config.xdg.configFile."zsh/init/nix.zsh".text = # zsh
    ''
      alias nix-search="nix search nixpkgs"
      alias nix-rebuild="${cfg.build} --flake '${flake}' --show-trace"

      # --flake takes the directory, not the #hostname reference the rebuild
      # wants. Naming inputs updates only those: `nix-update nixpkgs`.
      alias nix-update="nix flake update --flake '${directory}'"
    '';

  config.home.packages = [ nixSwitch ];
}
