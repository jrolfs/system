# Physical desktop over VNC

WayVNC shares the graphical login screen and Jamie's Hyprland desktop on Irulan's TV (`HDMI-A-1`).
Remote input and clipboard changes affect that same session. There is no second
desktop, remote account, virtual monitor, or VM.
Viewer resizing is disabled so a Mac window cannot change the TV's display mode.

Irulan boots to the console. From the Mac, open `vnc://irulan.rolfs.lan:5900`.
Enter the VNC password, then your Linux password if the TV is at the greeter.
The viewer may briefly go blank at login while the same server attaches to
the desktop. Logout returns to the greeter. Disconnecting doesn't log you out.

An authenticated viewer can start greetd on tty1. A port probe cannot. The
text console and the arcade on tty7 are never shared. If the TV is on another
VT, the viewer stays blank until you explicitly switch back with `desktop`.

## Shortcuts in macOS Screen Sharing

| On the Mac, with Irulan's viewer focused | On Irulan |
|---|---|
| ⌘ Space | Quickshell app launcher |
| Left ⌥ Space | Enter or leave window mode |
| ⌘ Left ⌥ Space | Vicinae command palette |

Screen Sharing can send Option+Space as a nonbreaking space. Hammerspoon
translates these three chords into F13–F15 in the Irulan viewer window, so
they travel through the same VNC connection as normal input. Hyprland binds
those keys on the virtual keyboard. Right Option remains the Mac's Hyper key.
Both hosts need the updated configuration; reload Hammerspoon after switching
the Mac. Connect using `irulan.rolfs.lan` so the viewer title identifies it.

## Password and first switch

1. Add a concealed field named `vnc password` to `Secrets / Irulan` in
   1Password. Generate exactly eight ASCII letters or digits, and do not reuse
   the Linux login password. Traditional VNC authentication uses only eight
   bytes, even if a longer password is configured.
2. Ensure Irulan's existing 1Password service account can read that vault.
3. Build and switch Irulan to this configuration through the normal workflow.
    The renderer writes `/var/lib/onepassword/rendered/vnc-password` for root
    with mode `0400`. systemd passes a private credential to the listener.
    If the *previous* greeter is already on screen during that first switch,
    restart it once (`sudo systemctl restart greetd.service`). NixOS leaves
    a running greeter alone on rebuild. Don't restart it over a logged-in
    desktop: that ends the session.
4. On the Mac run:

   ```bash
    open vnc://irulan.rolfs.lan:5900
   ```

   Use the dedicated VNC password when Screen Sharing prompts.

`wayvnc.service` is a system service running as the unprivileged `wayvnc`
account. It listens detached. `wayvnc-seat.service` follows seat0 while a
viewer is authenticated. The greeter and desktop each publish an extra
Wayland socket accessible to this account, without exposing their private
runtime directories. uwsm starts the desktop publisher with
`graphical-session.target` after login. Missing or malformed VNC credentials
fail closed. Restarting WayVNC doesn't fetch secrets from 1Password.

To rotate the password, edit the field in 1Password, then run on Irulan:

```bash
sudo systemctl restart onepassword-render-vnc-password.service
```

Restarting the renderer restarts its WayVNC consumer and disconnects viewers.
The renderer retains its last successful copy if 1Password is unreachable.

## Network boundary

TCP 5900 is allowed only on `enp3s0`, which carries the home LAN and connections
forwarded by the router's Tailscale subnet routing. Irulan does not run another
Tailscale client. Do not forward this port from the internet.

macOS Screen Sharing needs legacy VNC authentication. WayVNC therefore has
`enable_auth=true`, `relax_encryption=true`, and `allow_broken_crypto=true`.
This requires a password but **does not encrypt the session** and is vulnerable
to offline password guessing from captured handshakes. Treat the LAN as trusted.
Tailscale encrypts only the path to the router, not the final LAN hop.

For an encrypted connection all the way to Irulan, use an SSH tunnel instead:

```bash
ssh -N -L 5901:127.0.0.1:5900 irulan
open vnc://localhost:5901
```

## Checks

The credential/config wrapper has a local regression test, without a compositor
or VM:

```bash
python3 -m unittest discover -s modules/nixos/desktop/vnc/tests -v
```

Run on Irulan as Jamie:

```bash
systemctl status wayvnc.service wayvnc-seat.service
journalctl -b -u wayvnc.service -u wayvnc-seat.service -u greetd.service
loginctl seat-status seat0
systemctl --user status graphical-session.target wayvnc-display.service
sudo -u wayvnc wayvncctl -S /run/wayvnc/control output-list
ss -ltn 'sport = :5900'
```

After deployment, verify Mac authentication, the TV framebuffer, mouse and
keyboard input, logout back to the greeter, and returning from the arcade.
WayVNC injects input into Hyprland, past kanata's physical keyboard remapping.

The abandoned independent-desktop work is preserved on `backup-vnc-headless`.
