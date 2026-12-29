#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib/guard.sh

# Any AppKit call that can reveal Jarvis needs a reviewed exception marker on the same line.
pattern='NSAlert\(|(NSApp|NSApplication\.shared)\.(activate|setActivationPolicy)|makeKeyAndOrderFront|\.makeKey\(|orderFrontRegardless|\.orderFront\(|beginSheet\(|\.show\(relativeTo:|NSWorkspace\.shared\.open|NSSound|AudioServicesPlaySystemSound|requestUserAttention|UNUserNotification|NSUserNotification|\.runModal\(|\.popUp\('

matches="$(guard_scan -RInE "$pattern" frontend/macos/Sources/JarvisApp frontend/macos/Sources/JarvisOverlay frontend/macos/Sources/JarvisScreenCapture)"
violations="$(printf '%s' "$matches" | guard_scan -v 'ghost-mode-allowed')"
if [ -n "$violations" ]; then
    echo "Ghost-mode presentation APIs require an inline ghost-mode-allowed exception:" >&2
    echo "$violations" >&2
    exit 1
fi

# Native tooltips have separate AppKit windows outside the protected parent window.
guard_forbid "Settings/Activity help must stay inline or use accessibility help, outside native tooltip windows:" \
    -RInE '\.toolTip[[:space:]]*=|^[[:space:]]*toolTip[[:space:]]*=|(^|[^[:alnum:]_])(setToolTip|addToolTip)[[:space:]]*\(' \
    frontend/macos/Sources/JarvisApp/Settings frontend/macos/Sources/JarvisApp/Viewer

# GTK does the same, and the Linux app hides only the overlay's own window from its screenshots.
guard_forbid "The Linux overlay must not use native tooltips, which its screenshots would show:" \
    -HnE 'set_tooltip|tooltip_(text|markup|window)|has_tooltip' frontend/linux/jarvis/overlay.py

echo "Ghost-mode presentation API guard passed."
