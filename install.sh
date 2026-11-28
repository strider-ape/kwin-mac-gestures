#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# Mac-like Gestures — install / uninstall helper for the KWin script
# Usage: ./install.sh [install|uninstall|touchpad]
#   install    install or upgrade the script, enable it, reload KWin (default)
#   uninstall  disable and remove the script
#   touchpad   tap to click, natural scrolling, two-finger click = right-click
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail

ID="mac-gestures"
SRC="$(cd "$(dirname "$0")" && pwd)"
DEST="$HOME/.local/share/kwin/scripts/$ID"
P=org.freedesktop.DBus.Properties

QDBUS="$(command -v qdbus6 || command -v qdbus)"
qdbus() { "$QDBUS" "$@"; }

warn_desktops() {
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
    echo "Usage: $0 [install|uninstall|touchpad]"
    exit 1
    ;;
esac
