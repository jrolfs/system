# zmodload zsh/zprof

# The prompt and completion paths are set here rather than in .zprofile
# because a nested interactive zsh never reads .zprofile and inherits only
# exported variables, and neither of these is one. devenv's shell hook starts
# such a shell on every entry into a project, which came up with prezto's
# fallback prompt and no Homebrew or extra completions. Both have to precede
# prezto: starship.zsh picks prezto's prompt theme, and the theme lives in
# zsh/themes.
mkdir -p $ZSH_EXTRA_COMPLETIONS
source $XDG_CONFIG_HOME/zsh/starship.zsh

typeset -gU fpath
fpath+=(
  ${HOMEBREW_PREFIX:-/opt/homebrew}/share/zsh/site-functions
  $XDG_CONFIG_HOME/zsh/themes
  $ZSH_EXTRA_COMPLETIONS
)

preztorc="${XDG_CONFIG_HOME}/zsh/prezto.zsh"
platformrc="${HOME}/.zshrc.$(uname | tr '[:upper:]' '[:lower:]')"

[[ -f $preztorc ]] && source $preztorc
[[ -f $platformrc ]] && source $platformrc

unset preztorc platformrc

#
# <zinit>
#

declare -A ZINIT

ZINIT[NO_ALIASES]=1

source "$XDG_DATA_HOME/zinit/zinit.git/zinit.zsh"

# Prezto (synchronous — must load before interactive features)
zinit ice pick"init.zsh" \
  atclone"git clone git@github.com:belak/prezto-contrib.git contrib" \
  atpull"cd contrib && git pull"
zinit light sorin-ionescu/prezto

# Local configs. Sourced directly: `zinit snippet` copies a local file into its
# cache on first load and keeps sourcing the copy, so edits here never took
# effect, and a machine whose first shell predated the castle unlock kept
# sourcing the encrypted keys.zsh.
for config in $XDG_CONFIG_HOME/zsh/init/(^_*).zsh; source "$config"

# Post-Prezto hooks (order-sensitive — must load after Prezto's editor module)
zinit ice atload'
  eval "$(atuin init zsh --disable-up-arrow)"
  bindkey "^[[A" up-line-or-search
  bindkey "^[[B" down-line-or-search
'
zinit light zdharma-continuum/null

zinit ice has'zoxide'; zinit light ajeetdsouza/zoxide

zinit ice nocd atload'eval "$(direnv hook zsh)"'
zinit light zdharma-continuum/null

# --no-reload keeps devenv out from between zsh and kitty. Without it, devenv
# runs the shell in its own terminal emulator, for its status line and hot
# reload, and repaints kitty from that. Anything kitty does to the screen by
# itself then puts the two out of step: Ctrl+L's `clear_terminal scroll` left
# the old prompt behind and the new one at the bottom.
zinit ice nocd atload'eval "$(devenv hook zsh -- --no-reload)"'
zinit light zdharma-continuum/null

# direnv and devenv's own hook can both activate a devenv project, and devenv's
# trust picks which one does, per project: `devenv allow` hands the interactive
# shell to devenv, `devenv revoke` gives it back to direnv. The .envrc stays
# allowed either way, because editors, OpenCode and worktrunk only speak direnv.
#
# Left alone, direnv always wins. Its chpwd hook loads the .envrc before
# devenv's precmd hook runs, and devenv stands down wherever DEVENV_ROOT is
# already set.
zmodload -F zsh/stat b:zstat

typeset -g __devenv_trust_db=${DEVENV_HOME:-$XDG_DATA_HOME/devenv}/allowed
typeset -gA __devenv_owner_cache

# Whether `devenv hook-should-activate` could find anything here: a devenv.nix
# in this directory or above, or a directory bound with `devenv allow --from`,
# which has no devenv.nix of its own.
__devenv_possible() {
  local directory=$PWD
  until [[ $directory == / ]]; do
    [[ -f $directory/devenv.nix ]] && return 0
    directory=${directory:h}
  done
  [[ -s $__devenv_trust_db && $(<$__devenv_trust_db) == *'"from"'* ]]
}

# devenv's hook runs `devenv hook-should-activate` at every prompt, and starting
# devenv takes about 50ms here, so every prompt in every directory paid for it.
# Where there can't be a project the answer is a silent exit 0, so give it
# without starting devenv.
devenv() {
  if [[ $1 == hook-should-activate ]] && ! __devenv_possible; then
    return 0
  fi
  command devenv "$@"
}

# Whether devenv's hook will activate $PWD. Cached per directory until the trust
# database changes, because direnv's hook asks at every prompt as well.
__devenv_owns_pwd() {
  __devenv_possible || return 1
  local -A trust
  zstat -H trust -- $__devenv_trust_db 2>/dev/null || return 1
  local key="$PWD:$trust[mtime]:$trust[size]"
  (( $+__devenv_owner_cache[$key] )) ||
    __devenv_owner_cache[$key]=$(command devenv hook-should-activate 2>/dev/null)
  [[ -n $__devenv_owner_cache[$key] ]]
}

functions[__direnv_hook_export]=$functions[_direnv_hook]
_direnv_hook() {
  local exit_status=$?
  # An environment devenv set up itself, like the shell its hook starts, which
  # loading the .envrc would only activate a second time. This is the same rule
  # devenv's hook follows for DEVENV_ROOT. A hook-started shell also exits as
  # soon as it leaves the project, so direnv waits for the parent shell there.
  [[ -n $DEVENV_ROOT && -z $DIRENV_DIR ]] && return $exit_status
  if __devenv_owns_pwd; then
    # Unload what direnv loaded for the last directory by exporting from one
    # with no .envrc. Left loaded, its DEVENV_ROOT would make devenv's hook
    # stand down, or its shell would inherit the other project's environment.
    [[ -n $DIRENV_DIR ]] && eval "$(cd / && command direnv export zsh)"
    return $exit_status
  fi
  __direnv_hook_export
  return $exit_status
}

# devenv's hook puts itself first. Running direnv's first instead means
# `devenv allow` in a directory direnv has loaded unloads it and starts devenv's
# shell at the same prompt, rather than one Enter later.
precmd_functions=(_direnv_hook ${precmd_functions:#_direnv_hook})

zinit ice nocd atload'eval "$(command wt config shell init zsh)"' if'command -v wt >/dev/null 2>&1'
zinit light zdharma-continuum/null

# Homeshick
zinit snippet "$HOME/.homesick/repos/homeshick/homeshick.sh"

# OMZ plugins (Turbo — mostly completions)
zinit wait lucid for \
  OMZ::plugins/gem/gem.plugin.zsh \
  OMZ::plugins/golang/golang.plugin.zsh \
  OMZ::plugins/mosh/mosh.plugin.zsh \
  OMZ::plugins/pip/pip.plugin.zsh

# Completions (Turbo)
zinit wait lucid for \
  zsh-users/zsh-completions \
  ryutok/rust-zsh-completions

zinit ice wait lucid pick"completions"
zinit light andsens/homeshick

# macOS only: launchctl doesn't exist elsewhere, and this is a bash script.
# Its `complete` calls only work where zsh's bash-completion emulation is on,
# which nix-darwin enables system-wide and NixOS doesn't, so on Linux it
# printed "command not found: complete" in every new shell.
zinit ice wait lucid pick"launchctl-completion.bash" if'[[ $OSTYPE == darwin* ]]'
zinit light bobthecow/launchctl-completion

# Kubectx
zinit ice wait lucid
zinit light ahmetb/kubectx

# Initialize completions after Turbo-loaded plugins register theirs.
#
# `wt`'s and pnpm's completions are registered here rather than beside their
# shell init because zinit only substitutes its compdef-queueing shim while a
# plugin file is being sourced, and restores (or unfunctions) it immediately
# after. An `atload` therefore runs with no compdef at all, so calling it there
# is a "command not found" and the binding is silently lost. Running it after
# zicdreplay also lets these wrappers win over anything wt queued itself, or
# the `_pnpm` that pnpm-shell-completion installs into $fpath.
#
# `n` is bound explicitly because zsh resolves completions by the literal
# command word: _normal never expands an alias, so `n` inherits nothing from
# pnpm's binding.
zinit ice wait lucid atload'
  zicompinit
  zicdreplay
  (( $+functions[_wt_with_restore] )) && compdef _wt_with_restore wt
  (( $+functions[_pnpm_with_scripts] )) && compdef _pnpm_with_scripts pnpm n
'
zinit light zdharma-continuum/null

#
# </zinit>
#

if [[ -v STARSHIP_ENABLED ]] then
  eval "$(starship init zsh)"
fi

# zprof
