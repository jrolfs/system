// A second listening socket on the *same* display lets WayVNC connect without
// granting it access to either account's private runtime directory. libwayland
// owns the socket and its lock until the compositor exits.
#include <hyprland/src/Compositor.hpp>
#include <hyprland/src/plugins/PluginAPI.hpp>
#include <wayland-server-core.h>
#include <pwd.h>
#include <sys/stat.h>
#include <unistd.h>
#include <stdexcept>

APICALL EXPORT std::string PLUGIN_API_VERSION() { return HYPRLAND_API_VERSION; }

APICALL EXPORT PLUGIN_DESCRIPTION_INFO PLUGIN_INIT(HANDLE) {
    if (std::string(__hyprland_api_get_hash()) != __hyprland_api_get_client_hash())
        throw std::runtime_error("WayVNC display plugin: Hyprland version mismatch");
    const auto* user = getpwuid(getuid());
    if (!user) throw std::runtime_error("WayVNC display plugin: unknown user");
    const std::string path = std::string("/run/wayvnc-displays/") + user->pw_name + "/wayland";
    if (wl_display_add_socket(g_pCompositor->m_wlDisplay, path.c_str()) < 0 || chmod(path.c_str(), 0660) < 0)
        throw std::runtime_error("Cannot publish WayVNC socket: " + path);
    return {"wayvnc-display", "Share this compositor with WayVNC", "Jamie", "1"};
}
