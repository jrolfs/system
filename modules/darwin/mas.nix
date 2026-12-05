{ config, lib, pkgs, hostname, ... }:

# Mac App Store apps, installed by driving `mas` directly rather than through
# `brew bundle`'s mas integration. The App Store has nothing to do with
# Homebrew, and routing it through bundle ties these installs to the health of
# the Homebrew stack — zhaofengli/nix-homebrew#131 is exactly that coupling
# failing, with mas installs breaking on a nix-homebrew bump.
#
# Deliberately not nix-darwin's own `programs.mas` module, despite it being the
# obvious home for this. Its activation script runs a bare `exit 0` when
# `mas list` reports "not signed in", and that text is interpolated straight
# into the single `activate` script — so it exits *activation*, skipping the
# Homebrew section that follows it and postActivation after that, while still
# returning success. A machine that has never had the App Store signed into is
# signed out by default, which makes that the normal first-switch path rather
# than a corner: bootstrap would record `first-switch-completed` against a
# system where `brew bundle` never ran. Running our own script as a separate
# process contains any exit to that process.
#
# `mas install` can only fetch apps already in the signed-in account's purchase
# history. That was equally true through `brew bundle`, so nothing is lost.

let
  cfg = config.appStore;
  excludeApps = (import ./excluded-apps.nix).${hostname} or [ ];

  apps = lib.filterAttrs (name: _: !lib.elem name excludeApps) {
    "1Password for Safari" = 1569813296;
    "Cloud Baby Monitor" = 517602535;
    "Fantastical" = 975937182;
    "Flighty" = 1358823008;
    "Velja" = 1607635845;
    "Xcode" = 497799835;
  };

  # Upgrades are left to the App Store itself. `mas upgrade` would mean an
  # unbounded download inside every switch, which is the cost the Homebrew gate
  # exists to avoid paying.
  install = pkgs.writeShellApplication {
    name = "mas-install";
    runtimeInputs = [ pkgs.mas pkgs.gnugrep pkgs.coreutils ];
    text = ''
      receipt_fallback=${lib.boolToString cfg.receiptFallback}
      ${builtins.readFile ./mas-install.sh}
      ${lib.concatStringsSep "\n" (lib.mapAttrsToList (name: id:
        "install_app ${lib.escapeShellArgs [ name (toString id) "/Applications/${name}.app" ]}"
      ) apps)}
      exit "$status"
    '';
  };
in
{
  options.appStore.receiptFallback = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = ''
      When Spotlight omits an installed app, accept its expected bundle only
      if it has an App Store receipt and mdls reports the matching App Store ID.
      Leave existing, unverifiable bundles untouched and warn instead of
      reinstalling them. Disable to use mas list alone.
    '';
  };

  config = {
    environment.systemPackages = [ pkgs.mas ];
    system.build.masInstaller = install;

    system.activationScripts.mas.text = lib.mkIf (apps != { }) ''
      echo >&2 "App Store apps..."
      sudo --user=${config.system.primaryUser} --set-home ${lib.getExe install} \
        || echo >&2 "warning: mas: some App Store apps could not be installed"
    '';
  };
}
