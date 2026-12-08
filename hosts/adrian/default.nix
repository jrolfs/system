{ hostname, ... }:

# Adrian replaces Newt. It's an MDM-managed M5 MacBook Air (32 GB), so some
# apps arrive from device management rather than from here. List those in
# modules/darwin/excluded-apps.nix so activation leaves them alone.
#
# Unlike Newt, Adrian needs no `ids.gids.nixbld`: its Nix install is new enough
# to use the current group ID, like Ala.

{
  networking.hostName = hostname;
  networking.computerName = "Adrian";
  networking.localHostName = hostname;

  # adrian-specific darwin options go here as they come up.
}
