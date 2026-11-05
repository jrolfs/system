{ pkgs }:
pkgs.testers.runNixOSTest {
  name = "hyprland-headless-probe";
  nodes.machine = { pkgs, ... }: {
    virtualisation.memorySize = 3072;
    boot.kernelModules = [ "vkms" ];
    hardware.graphics.enable = true;
    users.users.remote = {
      isSystemUser = true;
      group = "remote";
      home = "/var/lib/remote";
      createHome = true;
    };
    users.groups.remote = { };
    services.udev.extraRules = ''
      SUBSYSTEM=="drm", KERNEL=="card[0-9]*", DRIVERS=="vkms", SYMLINK+="dri/vnc", GROUP="remote", TAG+="systemd"
    '';
    environment.systemPackages = [ pkgs.procps pkgs.hyprland pkgs.wayvnc ];
    systemd.services.remote-seat = {
      wantedBy = [ "multi-user.target" ];
      after = [ "dev-dri-vnc.device" ];
      requires = [ "dev-dri-vnc.device" ];
      environment.SEATD_VTBOUND = "0";
      serviceConfig = {
        ExecStart = "${pkgs.seatd}/bin/seatd -g remote";
        RuntimeDirectory = "remote-seat";
        BindPaths = [ "/run/remote-seat:/run" ];
        DevicePolicy = "closed";
        DeviceAllow = [ "/dev/dri/vnc rw" ];
      };
    };
    systemd.services.probe = {
      wantedBy = [ "multi-user.target" ];
      after = [ "remote-seat.service" ];
      requires = [ "remote-seat.service" ];
      environment = {
        HOME = "/var/lib/remote";
        XDG_RUNTIME_DIR = "/run/remote";
        XDG_CURRENT_DESKTOP = "Hyprland";
        LIBSEAT_BACKEND = "seatd";
        SEATD_SOCK = "/run/remote-seat/seatd.sock";
        AQ_DRM_DEVICES = "/dev/dri/vnc";
        LIBGL_ALWAYS_SOFTWARE = "1";
        HYPRLAND_NO_SD_VARS = "1";
        HYPRLAND_NO_SD_NOTIFY = "1";
      };
      serviceConfig = {
        User = "remote";
        RuntimeDirectory = "remote";
      };
      path = [ pkgs.hyprland pkgs.dbus pkgs.wayvnc ];
      script = ''
        mkdir -p "$HOME/.cache"
        for _ in {1..100}; do
          test -S "$SEATD_SOCK" && break
          sleep 0.1
        done
        exec dbus-run-session -- Hyprland --config ${pkgs.writeText "probe.lua" ''
          hl.monitor({ output = "", mode = "1920x1080@60", position = "auto", scale = 1 })
          hl.config({ debug = { enable_stdout_logs = true }, misc = { disable_hyprland_logo = true, disable_splash_rendering = true, disable_watchdog_warning = true } })
        ''}
      '';
    };
  };
  testScript = ''
    from datetime import timedelta
    machine.start()
    machine.wait_for_unit("probe.service", timeout=60)
    try:
        machine.wait_until_succeeds("test -S /run/remote/wayland-1", timeout=timedelta(seconds=30))
        print(machine.succeed("cat /run/remote/hypr/*/hyprland.log | tail -80"))
    except Exception:
        print(machine.succeed("ls -l /dev/dri /dev/dri/by-path; journalctl -u remote-seat -u probe -b --no-pager; cat /run/remote/hypr/*/hyprland.log | tail -100"))
        raise
  '';
}
