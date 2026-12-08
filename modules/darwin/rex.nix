{ ... }:

{
  system.defaults.CustomUserPreferences."com.superlogical.rex" = {
    # Mapping RGB text to the nearest ANSI theme color turns OpenCode's
    # explicit neutral grays teal. Keep the program's true-color output.
    "Workspace.terminalUseThemePalette" = false;
    "Workspace.paneHeaderVisibility" = "hidden";
    "Workspace.showsPaneHeaders" = false;
    "Workspace.toolbarBehavior" = "alwaysShow";
  };
}
