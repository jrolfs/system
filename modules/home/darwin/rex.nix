{ config, inputs, lib, pkgs, ... }:

let
  scrollback = pkgs.kitty-scrollback-local;
  kittyTheme = builtins.readFile "${inputs.kitty-gruvbox-material}/colors/gruvbox-material-dark-soft.conf";
  colors = builtins.listToAttrs (lib.concatMap (line:
    let match = builtins.match "[[:blank:]]*([a-z0-9_]+)[[:blank:]]+(#[[:xdigit:]]{6})[[:blank:]]*" line;
    in lib.optional (match != null) (lib.nameValuePair (builtins.elemAt match 0) (builtins.elemAt match 1)))
    (lib.splitString "\n" kittyTheme));

  # Rex imports Ghostty theme files, not Kitty's config. Keep the ANSI and
  # default colors identical without carrying a second hand-edited palette.
  theme = lib.concatMapStrings (index: "palette = ${toString index}=${colors."color${toString index}"}\n") (lib.range 0 15) + ''
    background = ${colors.background}
    foreground = ${colors.foreground}
    cursor-color = ${colors.cursor}
    cursor-text = ${colors.background}
    selection-background = ${colors.selection_background}
    selection-foreground = ${colors.selection_foreground}
  '';
in
{
  xdg.configFile."rex/themes/gruvbox-material-dark-soft-kitty".text = theme;

  xdg.configFile."rex/init.lua".text = ''
    local nvim = ${builtins.toJSON (lib.getExe pkgs.neovim)}
    local nvim_init = ${builtins.toJSON "${config.xdg.configHome}/nvim/init-scrollback.lua"}
    local launcher = ${builtins.toJSON "${scrollback}/scripts/rex.lua"}
    local rex_cli = "/opt/homebrew/bin/rex"
    ${builtins.readFile ../../../dotfiles/home/.config/rex/init.lua}
  '';
}
