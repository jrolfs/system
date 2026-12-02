{ config, lib, pkgs, userName, ... }:

# The viewer belongs to the machine, but the two displays belong to different
# users. Keep the RFB connection alive while greetd hands the seat to uwsm.

let
  cfg = config.desktop.vnc;
  systemd = config.systemd.package;
  hyprland = config.programs.hyprland.package;
  plugin = pkgs.hyprlandPlugins.mkHyprlandPlugin {
    pluginName = "wayvnc-display";
    version = "1";
    inherit hyprland;
    dontUnpack = true;
    buildPhase = ''
      $CXX -std=c++2b -shared -fPIC $(pkg-config --cflags hyprland wayland-server) \
        ${./vnc/display.cpp} -o display.so $(pkg-config --libs wayland-server)
    '';
    installPhase = "install -Dm755 display.so $out/lib/display.so";
    meta = { };
  };
  start = pkgs.writeShellApplication {
    name = "wayvnc-start";
    runtimeInputs = [ pkgs.wayvnc ];
    text = builtins.readFile ./vnc/start.sh;
  };
  follow = pkgs.writeShellApplication {
    name = "wayvnc-follow-seat";
    runtimeInputs = [ systemd pkgs.wayvnc pkgs.coreutils pkgs.jq pkgs.gnugrep ];
    text = builtins.readFile ./vnc/follow.sh;
  };
  sandbox = {
    User = "wayvnc";
    Group = "wayvnc";
    NoNewPrivileges = true;
    CapabilityBoundingSet = "";
    PrivateTmp = true;
    PrivateDevices = true;
    ProtectSystem = "strict";
    ProtectHome = true;
    UMask = "0077";
    Restart = "always";
    RestartSec = 5;
  };
in
{
  options.desktop.vnc = {
    enable = lib.mkEnableOption "VNC control of the physical Hyprland desktop";

    displayPlugin = lib.mkOption {
      type = lib.types.path;
      internal = true;
      readOnly = true;
      default = "${plugin}/lib/display.so";
    };

    output = lib.mkOption {
      type = lib.types.str;
      description = "Physical Hyprland output to share.";
      example = "HDMI-A-1";
    };

    passwordFile = lib.mkOption {
      type = lib.types.str;
      description = ''
        Absolute runtime path to a plaintext password outside the Nix store,
        loaded by the system manager. Use a dedicated password of exactly
        eight ASCII letters or digits: legacy macOS VNC uses only eight bytes.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.desktop.enable;
        message = "desktop.vnc requires desktop.enable.";
      }
      {
        assertion = lib.hasPrefix "/" cfg.passwordFile && !lib.hasPrefix builtins.storeDir cfg.passwordFile;
        message = "desktop.vnc.passwordFile must be an absolute path outside the Nix store.";
      }
    ];

    users.groups.wayvnc = { };
    users.users.wayvnc = { isSystemUser = true; group = "wayvnc"; };
    systemd.tmpfiles.rules = map (owner:
      "d /run/wayvnc-displays/${owner} 2710 ${owner} wayvnc - -"
    ) [ "greeter" userName ];

    environment.systemPackages = [ pkgs.wayvnc ];
    systemd.services.wayvnc = {
      description = "Share the foreground Hyprland display over VNC";
      wantedBy = [ "multi-user.target" ];
      wants = [ "wayvnc-seat.service" ];
      startLimitIntervalSec = 0;
      serviceConfig = sandbox // {
        ExecStart = lib.escapeShellArgs [ (lib.getExe start) config.networking.hostName ];
        LoadCredential = [ "password:${cfg.passwordFile}" ];
        RuntimeDirectory = "wayvnc";
        RuntimeDirectoryMode = "0700";
        RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" "AF_INET6" ];
      };
    };
    systemd.services.wayvnc-seat = {
      description = "Follow the physical login screen and desktop for WayVNC";
      after = [ "wayvnc.service" "systemd-logind.service" ];
      partOf = [ "wayvnc.service" ];
      serviceConfig = sandbox // {
        ExecStart = lib.escapeShellArgs [ (lib.getExe follow) userName cfg.output ];
        RestrictAddressFamilies = [ "AF_UNIX" ];
      };
    };
    security.polkit.extraConfig = ''
      polkit.addRule(function (action, subject) {
        if (subject.user == "wayvnc" && action.id == "org.freedesktop.systemd1.manage-units" &&
            action.lookup("unit") == "greetd.service" && action.lookup("verb") == "start")
          return polkit.Result.YES;
      });
    '';

    # The login screen invokes the same loader in its own compositor. A
    # failed VNC attachment must never prevent a local graphical login.
    home-manager.users.${userName}.systemd.user.services.wayvnc-display = {
      Unit = {
        Description = "Publish the desktop display to WayVNC";
        After = [ "graphical-session.target" ];
        PartOf = [ "graphical-session.target" ];
      };
      Service = {
        Type = "oneshot";
        ExecStart = "${hyprland}/bin/hyprctl plugin load ${cfg.displayPlugin}";
        RemainAfterExit = true;
      };
      Install.WantedBy = [ "graphical-session.target" ];
    };
  };
}
