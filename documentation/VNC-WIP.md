# Parked independent VNC desktop

Parked on 2026-11-05. Nothing here was activated on Irulan.

This branch preserves the initial TigerVNC/Xfce implementation and its passing
VM regression test, plus unfinished shared Hyprland/Quickshell remote-session
changes. The remote Home Manager account and replacement WayVNC service were
not implemented. `VNC.md` still describes Xfce, not a completed Hyprland setup.

The VMs were disposable test environments, not the intended deployment.
Pinned Hyprland/Aquamarine need a usable DRM allocator even for headless
outputs. A headless Weston carrier failed Wayland protocol negotiation and
had no usable rendering device in the test VM. The preserved VKMS probe
timed out waiting for its udev-created device alias before Hyprland started.
It is an unsuccessful experiment, not a working backend or isolation proof.

The follow-up takes a different approach: share and control the existing
physical display, rather than create an independent desktop. Keep that work
separate from this backup branch.
