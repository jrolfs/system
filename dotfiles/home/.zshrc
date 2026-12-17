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

# Sticking with direnv for now
zinit ice nocd atload'eval "$(devenv hook zsh)"'
zinit light zdharma-continuum/null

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
