{ config, lib, pkgs, ... }:

# Attic, a Nix binary cache, serving what the Macs build so that each one
# doesn't build it again. cache.nixos.org has most of a system already; what it
# lacks is anything this flake patches or builds itself, and every unfree
# package, which it never stores. One Mac pushes those after a switch and the
# rest substitute them (modules/shared/nix.nix, modules/home/darwin/attic.nix).
#
# This host can't build aarch64-darwin, so it only stores. Pushes skip anything
# signed by cache.nixos.org, which is each cache's default upstream key.
#
# Behind Traefik as cache.rolfs.dev (rolfs.lan's irulan/edge), for the
# publicly trusted wildcard: the nix daemon on the Macs reads nixpkgs' CA
# bundle, which step-ca's root, and so every rolfs.lan certificate, is not in.
#
# Caches are made by hand once, with a token from `atticd-atticadm make-token`;
# documentation/ATTIC.md has the steps.

let
  inherit (lib) mkEnableOption mkIf mkOption types;

  cfg = config.attic;
in
{
  options.attic = {
    enable = mkEnableOption "the Attic binary cache server";

    domain = mkOption {
      type = types.str;
      default = "cache.rolfs.dev";
      description = "The name clients are told to use, and the substituters' URL.";
    };

    # rolfs.lan routes every rolfs.dev name under rolfs.home as well.
    aliases = mkOption {
      type = types.listOf types.str;
      default = [ "cache.rolfs.home" ];
      description = "Other names Traefik routes to this server.";
    };

    # Not Attic's own 8080, which nebula-sync holds on this host's network.
    port = mkOption {
      type = types.port;
      default = 8090;
    };
  };

  config = mkIf cfg.enable {
    services.atticd = {
      enable = true;
      environmentFile = config.onepassword.templates.atticd.path;

      settings = {
        # Loopback only: Traefik is on the host network and the one way in.
        listen = "127.0.0.1:${toString cfg.port}";
        api-endpoint = "https://${cfg.domain}/";
        allowed-hosts = [ cfg.domain ] ++ cfg.aliases;

        compression.type = "zstd";

        # A system closure is replaced wholesale by the next switch, so a path
        # no Mac has asked for in a month is unlikely to be wanted again.
        # Per-cache retention, set with `attic cache configure`, overrides it.
        garbage-collection = {
          interval = "12 hours";
          default-retention-period = "30 days";
        };
      };
    };

    # The JWT signing key every token is checked against. Replacing it voids
    # every token issued so far.
    onepassword.templates.atticd = {
      template = pkgs.writeText "atticd.env.tpl" ''
        ATTIC_SERVER_TOKEN_RS256_SECRET_BASE64={{ op://Secrets/Attic/jwt secret }}
      '';
      consumers = [ "atticd" ];
    };
  };
}
