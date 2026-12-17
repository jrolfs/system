{ config, lib, pkgs, inputs, ... }:

# Spotify, themed by spicetify at build time through spicetify-nix. The module
# builds the patched app and nix-darwin installs it in /Applications/Nix Apps,
# so nothing else may install Spotify: not the Homebrew cask, and not
# pkgs.spotify.
#
# This replaces the cask plus a launchd agent that ran `spicetify backup apply`
# whenever /Applications/Spotify.app changed. Spotify updates itself in place,
# and App Management then refused the agent's writes into the new bundle, so
# it failed on every run until the cask was force-reinstalled by hand. Here
# the bundle is patched before it is installed, and nix-darwin copies it
# read-only, so Spotify's updater can't put an unpatched build back either.
# The price is that Spotify only moves when spotifyPackage below does.

let
  inherit (config.homebrew) prefix;
  user = config.system.primaryUser;

  entitlements = pkgs.writeText "spotify-entitlements.plist" ''
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
      <key>com.apple.security.cs.allow-jit</key>
      <true/>
      <key>com.apple.security.cs.disable-library-validation</key>
      <true/>
    </dict>
    </plist>
  '';
in
{
  imports = [ inputs.spicetify-nix.darwinModules.spicetify ];

  programs.spicetify = {
    enable = true;

    # nixpkgs builds the darwin app from a Wayback Machine capture of Spotify's
    # unversioned dmg URL, and bumps it far less often than the Linux one: it
    # was still 1.2.98 from August when Homebrew had 1.3.12. This is the same
    # source at a later capture. To bump, take the newest timestamp from
    # https://web.archive.org/web/*/https://download.scdn.co/SpotifyARM64.dmg,
    # build with an empty hash to learn the new one, and read the version from
    # the app's CFBundleVersion.
    spotifyPackage = pkgs.spotify.overrideAttrs {
      version = "1.3.12.2781";
      src = pkgs.fetchurl {
        url = "https://web.archive.org/web/20261207022201/https://download.scdn.co/SpotifyARM64.dmg";
        hash = "sha256-pFm9Waj5bMyXtBxq35mPDYq37WbQZpRwLuHvpl3QoLg=";
      };

      # Stripping re-signs each binary ad-hoc on its own terms, dropping the
      # hardened runtime and entitlements that the signing below carries over
      # from Spotify's signatures.
      dontStrip = true;

      # spicetify rewrites the app's resources after Spotify sealed them, and
      # macOS checks an app's signature on its first launch whether or not it
      # was downloaded, so the patched bundle is refused as damaged. It is
      # re-signed ad-hoc here, after spicetify-nix's postInstall has patched it.
      #
      # An ad-hoc signature has no Team ID, and under the hardened runtime
      # library validation then refuses to load the Chromium framework into the
      # app ("different Team IDs"). So every executable gets
      # disable-library-validation, which only `Spotify Helper` had, along with
      # the allow-jit its renderer and GPU helpers had. The helpers are signed
      # first because signing the bundle keeps a nested helper's existing
      # entitlements rather than applying the file to it.
      #
      # Ad-hoc code is identified by its hash, so macOS may ask again after a
      # rebuild for anything it had granted Spotify.
      #
      # The custom icon goes in before signing. icons.nix stamps the same
      # icons/assets file onto apps in /Applications as an Icon\r file, which
      # can't work here: the file breaks the signature the way spicetify's patch
      # did, and nix-darwin's rsync deletes it from /Applications/Nix Apps on
      # every switch. Assets.car holds nothing but Spotify's layered icon, and
      # the Dock and switcher read a running app's icon from the catalog ahead
      # of Info.plist, so the catalog goes and CFBundleIconName with it. That
      # leaves AppIcon.icns as the one icon every path reads.
      postFixup = ''
        app="$out/Applications/Spotify.app"

        cp ${../../icons/assets/Spotify.icns} "$app/Contents/Resources/AppIcon.icns"
        rm "$app/Contents/Resources/Assets.car"
        ${pkgs.xcbuild}/bin/PlistBuddy -c 'Delete :CFBundleIconName' "$app/Contents/Info.plist"

        for helper in "$app"/Contents/Frameworks/*.app; do
          ${lib.getExe pkgs.rcodesign} sign --entitlements-xml-file ${entitlements} "$helper"
        done
        ${lib.getExe pkgs.rcodesign} sign --entitlements-xml-file ${entitlements} "$app"
      '';
    };

    theme = {
      name = "gruvbox-material";
      src = inputs.spicetify-gruvbox-material;
    };

    # On in the config-xpui.ini this replaces. spicetify-nix only turns it on
    # by itself for an extension that asks for it.
    experimentalFeatures = true;
  };

  # Dropping the cask from the Brewfile alone would hand it to `brew bundle
  # cleanup --zap`, and the cask's zap trashes ~/Library/Application
  # Support/Spotify (the login, offline downloads, and the prefs startup.nix
  # edits) along with Spotify's caches and preferences. A plain uninstall first
  # leaves cleanup nothing to zap. extraActivation runs before the homebrew
  # step, and a failure here stops activation rather than letting the zap go
  # ahead.
  #
  # Only needed until ala and adrian have each switched once.
  system.activationScripts.extraActivation.text = # bash
    ''
      if [ -d ${prefix}/Caskroom/spotify ]; then
        echo "Uninstalling the spotify cask without zapping its data..." >&2
        if ! PATH="${prefix}/bin:$PATH" sudo --preserve-env=PATH --user=${lib.escapeShellArg user} --set-home \
          brew uninstall --cask spotify; then
          echo "error: the spotify cask did not uninstall, so stopping before brew bundle can zap it" >&2
          exit 1
        fi
      fi
    '';
}
