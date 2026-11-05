{ lib, ... }:

# The user half of modules/nixos/desktop. Each module here is a no-op unless
# that one sets `desktop.enable`, so a headless NixOS host can import all of
# it unconditionally from linux.nix.

{
  options.desktop.remote = lib.mkEnableOption "a remote desktop without physical-device controls";

  imports = [
    ./hyprland.nix
    ./kanata-layers.nix
    ./lock.nix
    ./shell
    ./vicinae.nix
  ];
}
