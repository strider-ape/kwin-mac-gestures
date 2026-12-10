#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# Mac-like Gestures — install / uninstall helper
# Usage: ./install.sh [install|uninstall|plugin|plugin-uninstall|touchpad]
#   install           install or upgrade the KWin script, enable it (default)
#   uninstall         disable and remove the script
#   plugin            build the C++ plugin (raw swipes) and install it with sudo
#   plugin-uninstall  disable and remove the plugin
#   touchpad          tap to click, natural scrolling, two-finger right-click
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail

ID="mac-gestures"
PLUGIN_ID="kwin4_effect_macgestures"
SRC="$(cd "$(dirname "$0")" && pwd)"
DEST="$HOME/.local/share/kwin/scripts/$ID"
P=org.freedesktop.DBus.Properties

QDBUS="$(command -v qdbus6 || command -v qdbus)"
qdbus() { "$QDBUS" "$@"; }

plugin_enabled() {
    [[ "$(kreadconfig6 --file kwinrc --group Plugins --key "${PLUGIN_ID}Enabled" 2>/dev/null)" == true ]]
}

# Build with one job inside a memory cap: a full-core build can freeze a
# low-RAM machine.
capped() {
    if command -v systemd-run >/dev/null && systemctl --user is-system-running >/dev/null 2>&1; then
        systemd-run --user --scope --quiet -p MemoryMax=1536M -p MemorySwapMax=512M nice -n 19 "$@"
    else
        nice -n 19 "$@"
    fi
}

warn_desktops() {
    plugin_enabled && return 0   # the plugin swallows KWin's 3-finger desktop swipe
    local n
    n="$(qdbus org.kde.KWin /VirtualDesktopManager $P.Get org.kde.KWin.VirtualDesktopManager count 2>/dev/null || echo 1)"
    if [[ $n -gt 1 ]]; then
        echo "⚠️   You have $n virtual desktops. KWin's built-in 3-finger left/right"
        echo "    swipe switches desktops and can't be turned off, so it fights the"
        echo "    app switcher. Remove the extra desktops in System Settings."
    fi
}

case "${1:-install}" in
install)
    if [[ -d "$DEST" ]]; then
        kpackagetool6 --type KWin/Script --upgrade "$SRC"
    else
        kpackagetool6 --type KWin/Script --install "$SRC"
    fi
    kwriteconfig6 --file kwinrc --group Plugins --key "${ID}Enabled" true
    qdbus org.kde.KWin /KWin reconfigure
    echo "✅  Installed and enabled. If you upgraded, log out and back in:"
    echo "    KWin caches QML by path and keeps running the old code until then."
    warn_desktops
    ;;

uninstall)
    kwriteconfig6 --file kwinrc --group Plugins --key "${ID}Enabled" false
    qdbus org.kde.KWin /KWin reconfigure
    kpackagetool6 --type KWin/Script --remove "$ID" || rm -rf "$DEST"
    echo "✅  Removed."
    ;;

plugin)
    # Needs: cmake, a C++ compiler, extra-cmake-modules, KWin + Qt 6 Quick
    # and KService development files (Debian: cmake g++ extra-cmake-modules
    # kwin-dev qt6-declarative-dev libkf6service-dev).
    B="$SRC/plugin/build"
    capped cmake -S "$SRC/plugin" -B "$B" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr
    capped cmake --build "$B" -j1
    # Stage the install, then copy the file in under a NEW inode: KWin keeps
    # a loaded plugin mapped, and overwriting that file in place can crash it.
    rm -rf "$B/stage"
    DESTDIR="$B/stage" cmake --install "$B" >/dev/null
    so="$(find "$B/stage" -name "$PLUGIN_ID.so" | head -1)"
    dest="${so#"$B/stage"}"
    sudo rm -f "$dest"
    sudo install -D -m 644 "$so" "$dest"
    echo "✅  Installed $dest"
    kwriteconfig6 --file kwinrc --group Plugins --key "${PLUGIN_ID}Enabled" true
    if [[ "$(qdbus org.kde.KWin /Effects org.kde.kwin.Effects.isEffectLoaded "$PLUGIN_ID")" == true ]]; then
        echo "    It was already running: log out and back in to use this build."
    else
        qdbus org.kde.KWin /Effects org.kde.kwin.Effects.loadEffect "$PLUGIN_ID" >/dev/null
        echo "    Loaded and enabled at login. 3-finger swipes now use raw input."
        echo "    If an older build ran earlier in this session, log out and back in."
    fi
    ;;

plugin-uninstall)
    kwriteconfig6 --file kwinrc --group Plugins --key "${PLUGIN_ID}Enabled" false
    qdbus org.kde.KWin /Effects org.kde.kwin.Effects.unloadEffect "$PLUGIN_ID" >/dev/null || true
    so="$(find /usr/lib* -path '*kwin/effects/plugins/*' -name "$PLUGIN_ID.so" 2>/dev/null | head -1)"
    [[ -n "$so" ]] && sudo rm -f "$so"
    echo "✅  Removed. 3-finger swipes go back to the KWin script."
    ;;

touchpad)
    # devicesSysNames is a D-Bus property; calling it as a method fails.
    found=0
    for d in $(qdbus org.kde.KWin /org/kde/KWin/InputDevice $P.Get org.kde.KWin.InputDeviceManager devicesSysNames 2>/dev/null); do
        p=/org/kde/KWin/InputDevice/$d
        [[ "$(qdbus org.kde.KWin "$p" $P.Get org.kde.KWin.InputDevice touchpad 2>/dev/null)" == true ]] || continue
        found=1
        for k in tapToClick naturalScroll clickMethodClickfinger; do
            qdbus org.kde.KWin "$p" $P.Set org.kde.KWin.InputDevice "$k" true
        done
        echo "✅  $d: tap to click, natural scrolling, two-finger right-click"
    done
    [[ $found -eq 1 ]] || { echo "No touchpad found."; exit 1; }
    ;;

*)
    echo "Usage: $0 [install|uninstall|plugin|plugin-uninstall|touchpad]"
    exit 1
    ;;
esac
