{ config, lib, pkgs, ... }:

# A second Hyprland under the same user's systemd manager would overwrite the
# TV session's display environment and contend for its DBus services. Xvnc
# instead supplies a virtual X server, with Xfce under a separate account and
# a private session bus. Neither a VT nor a physical display is involved.

let
  cfg = config.desktop.vnc;
  home = "/var/lib/vnc";
  runtime = "/run/vnc-desktop";

  desktopPackages = with pkgs; [
    xfce4-session
    xfce4-settings
    xfce4-panel
    xfce4-appfinder
    xfce4-terminal
    xfwm4
    xfdesktop
    xfconf
    thunar
    garcon
    xfce4-exo
    dconf
    adwaita-icon-theme
    hicolor-icon-theme
  ];

  # Xvnc has no physical GPU scanout. Compositing adds nothing to this desktop
  # and can leave its VNC framebuffer black with software rendering.
  defaults = pkgs.writeTextDir "etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfwm4.xml" ''
    <?xml version="1.0" encoding="UTF-8"?>
    <channel name="xfwm4" version="1.0">
      <property name="general" type="empty">
        <property name="use_compositing" type="bool" value="false"/>
      </property>
    </channel>
  '';

  start = pkgs.writeShellApplication {
    name = "vnc-desktop";
    runtimeInputs = desktopPackages ++ (with pkgs; [
      tigervnc
      dbus
      xauth
      xdpyinfo
      util-linux
    ]);
    text = ''
      export LC_ALL=C
      password=$(< "$CREDENTIALS_DIRECTORY/password")
      if [[ ! $password =~ ^[a-zA-Z0-9]{8}$ ]]; then
        echo "VNC requires a dedicated password of exactly eight ASCII letters or digits." >&2
        exit 1
      fi
      printf '%s\n' "$password" | vncpasswd -f > ${runtime}/passwd
      unset password

      touch "$XAUTHORITY"
      xauth -f "$XAUTHORITY" add "$DISPLAY" . "$(mcookie)"

      children=()
      cleanup() {
        kill "''${children[@]}" 2>/dev/null || true
      }
      trap cleanup EXIT

      Xvnc "$DISPLAY" \
        -geometry 1920x1080 -depth 24 \
        -rfbport 5900 -localhost no \
        -SecurityTypes VncAuth -PasswordFile ${runtime}/passwd \
        -auth "$XAUTHORITY" -nolisten tcp \
        -desktop "${config.networking.hostName} remote desktop" \
        -AlwaysShared &
      server=$!
      children+=("$server")

      for _ in {1..100}; do
        if xdpyinfo >/dev/null 2>&1; then
          break
        fi
        kill -0 "$server" || exit 1
        sleep 0.1
      done
      if ! xdpyinfo >/dev/null 2>&1; then
        echo "The virtual X server did not become ready." >&2
        exit 1
      fi

      # The usual xinitrc imports DISPLAY into the user's systemd manager.
      # Run the session directly, so nothing escapes onto another display.
      dbus-run-session -- xfce4-session --disable-tcp &
      session=$!
      children+=("$session")
      wait -n "$server" "$session"
    '';
  };
in
{
  options.desktop.vnc = {
    enable = lib.mkEnableOption "an independent, headless VNC desktop";

    passwordFile = lib.mkOption {
      type = lib.types.str;
      description = ''
        Runtime path to a plaintext VNC password, never a Nix store path.
        Use exactly eight ASCII letters or digits and do not reuse a login
        password: macOS-compatible VNC authentication only uses eight bytes.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [{
      assertion = lib.hasPrefix "/" cfg.passwordFile && !lib.hasPrefix builtins.storeDir cfg.passwordFile;
      message = "desktop.vnc.passwordFile must be an absolute path outside the Nix store.";
    }];

    users.groups.vnc = { };
    users.users.vnc = {
      isSystemUser = true;
      group = "vnc";
      inherit home;
      createHome = true;
      homeMode = "0700";
      shell = pkgs.bashInteractive;
    };

    systemd.services.vnc-desktop = {
      description = "Independent VNC desktop";
      wantedBy = [ "multi-user.target" ];
      after = [ "network.target" ];
      path = [ "/run/current-system/sw" ];

      environment = {
        HOME = home;
        DISPLAY = ":100";
        XAUTHORITY = "${runtime}/Xauthority";
        ICEAUTHORITY = "${runtime}/ICEauthority";
        XDG_RUNTIME_DIR = runtime;
        XDG_SESSION_TYPE = "x11";
        XDG_CURRENT_DESKTOP = "XFCE";
        XDG_CONFIG_DIRS = lib.makeSearchPath "etc/xdg" ([ defaults ] ++ desktopPackages);
        XDG_DATA_DIRS = "${lib.makeSearchPath "share" desktopPackages}:/run/current-system/sw/share";
        GDK_BACKEND = "x11";
        QT_QPA_PLATFORM = "xcb";
      };

      serviceConfig = {
        User = "vnc";
        Group = "vnc";
        WorkingDirectory = home;
        ExecStart = lib.getExe start;
        LoadCredential = [ "password:${cfg.passwordFile}" ];
        RuntimeDirectory = "vnc-desktop";
        RuntimeDirectoryMode = "0700";
        StateDirectory = "vnc";
        StateDirectoryMode = "0700";
        UMask = "0077";
        Restart = "always";
        RestartSec = 5;
        PrivateTmp = true;
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        UnsetEnvironment = [
          "WAYLAND_DISPLAY"
          "HYPRLAND_INSTANCE_SIGNATURE"
          "DBUS_SESSION_BUS_ADDRESS"
          "SESSION_MANAGER"
          "NIXOS_OZONE_WL"
        ];
      };
    };
  };
}
