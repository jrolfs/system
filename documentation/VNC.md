# Irulan's remote desktop

Open **`vnc://irulan.rolfs.lan`** (or **`vnc://10.10.10.9`**) in macOS Screen
Sharing, on the LAN or through the router's Tailscale subnet route. Nothing
installs Tailscale on Irulan. TCP 5900 is opened only on Irulan's LAN interface,
`enp3s0`, not on its container or microVM bridges and not forwarded from the
internet.

This is a separate Xfce desktop on a virtual TigerVNC display, not a mirror
of the TV. It starts at boot even with `sessions.boot = "console"`, keeps
running when the viewer disconnects, and restarts into a fresh session after
logging out. The TV's Hyprland, greeter and arcade sessions are unchanged.

The desktop runs as the unprivileged `vnc` account, with its own home at
`/var/lib/vnc`. It does not use Jamie's home, application state or session bus.
System-installed applications are available, but their settings and logins
are separate. There is no VNC audio forwarding.

## Password and first switch

1. Add a concealed **`vnc password`** field to **Secrets / Irulan** in
   1Password. Generate exactly **eight random ASCII letters or digits**.
   Do not reuse Irulan's login password.
2. Switch Irulan with `nix-switch`.
3. Connect using the URL above and enter that VNC password. No username is
   needed.

The existing `onepassword.templates` mechanism renders the password root-only.
systemd passes it as a credential, and the service converts it to TigerVNC's
password-file format in its private runtime directory. Neither password form
is committed or placed in the Nix store.

macOS Screen Sharing requires legacy `VncAuth`, which is limited to eight
bytes and does **not** encrypt the screen or input. Tailscale encrypts the
remote-to-router connection, not the LAN leg from the router to Irulan. Use
this only on the trusted LAN or through that VPN. Do not forward 5900 publicly.

## Operations

```sh
systemctl status vnc-desktop
journalctl -u vnc-desktop -b
sudo systemctl restart vnc-desktop  # ends only the remote desktop session
```

After changing the password in 1Password:

```sh
sudo systemctl restart onepassword-render-vnc-password
```

That also restarts the remote desktop. The initial virtual resolution is
1920×1080; viewers supporting desktop resizing can change it without affecting
the TV.

## Regression test

From this checkout on an x86_64 Linux machine with KVM:

```sh
nix build --no-link --impure --expr '
  let
    flake = builtins.getFlake "path:${toString ./.}";
    pkgs = flake.inputs.nixpkgs.legacyPackages.x86_64-linux;
  in pkgs.testers.runNixOSTest (import ./modules/nixos/desktop/tests/vnc.nix)
'
```

The disposable VM checks boot without a graphical target, the Xfce processes,
rejection of a wrong password, successful VNC authentication and rendered
pixels, reconnect persistence, file permissions and the absence of an X11 TCP
listener. It does not start a compositor on the host or inject input.
