{ config, lib, pkgs, ... }:

# Pushes each Mac's system to the Attic cache on Irulan after a switch, so the
# next Mac to switch to the same flake downloads what this one built instead
# of building it again. modules/shared/nix.nix makes every host substitute
# from it, and modules/nixos/services/attic.nix is the server.
#
# Only the Macs push: Irulan's own builds are for x86_64-linux and nothing
# else would use them.
#
# The token is a file rather than in this config: bootstrap's secrets.json
# writes it from 1Password, through modules/home/shared/secrets.nix.

let
  home = config.home.homeDirectory;
  tokenFile = "${home}/.config/attic/token";
  log = "${home}/Library/Logs/attic-push.log";
  attic = lib.getExe' pkgs.attic-client "attic";
in
{
  home.packages = [ pkgs.attic-client ];

  xdg.configFile."attic/config.toml".source = (pkgs.formats.toml { }).generate "attic-config.toml" {
    default-server = "irulan";
    servers.irulan = {
      endpoint = "https://cache.rolfs.dev/";
      token-file = tokenFile;
    };
  };

  # In the background, so the shell is back as soon as the switch is: the first
  # push after a nixpkgs update can be a couple of gigabytes. A push that fails,
  # away from home say, is only a cache miss for the next Mac, so it is logged
  # rather than reported. Attic skips anything cache.nixos.org already has.
  nixCommands.afterSwitch = ''
    if [[ -s ${tokenFile} ]]; then
      mkdir -p ${lib.escapeShellArg "${home}/Library/Logs"}
      local systemPath=$(readlink /run/current-system)
      print -r -- "$(date '+%F %T') pushing $systemPath" >> ${log}
      nohup ${attic} push system "$systemPath" >> ${log} 2>&1 &!
      echo "nix-switch: pushing to cache.rolfs.dev in the background, log in ${log}"
    else
      echo "nix-switch: no Attic token at ${tokenFile}, so this system was not pushed" >&2
    fi
  '';
}
