#!/usr/bin/env bash
# Builds Jarvis for Linux.
#   ./build.sh              build it in the repository
#   ./build.sh --run        ... and start it from there, with the settings in .env
#   ./build.sh --install    ... and add it to this user's applications menu
#   ./build.sh --uninstall  remove what --install added; settings and sessions stay
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repository="$(cd "$here/../.." && pwd)"
server="$repository/server"
app="$HOME/.local/opt/jarvis"
command="$HOME/.local/bin/jarvis"
share="${XDG_DATA_HOME:-$HOME/.local/share}"
entry="$share/applications/io.github.jingbanz.Jarvis.desktop"
icon="$share/icons/hicolor/scalable/apps/jarvis.svg"

missing=()
need() { "${@:2}" >/dev/null 2>&1 || missing+=("$1"); }
binding() { python3 -c 'import sys, gi; gi.require_version(*sys.argv[1:])' "$@"; }

check_packages() {
    need swiftlang                      command -v swift
    need libwebrtc-audio-processing-dev test -d /usr/include/webrtc-audio-processing-1
    need libsqlite3-dev                 test -e /usr/include/sqlite3.h
    need zlib1g-dev                     test -e /usr/include/zlib.h
    need poppler-utils                  command -v pdftotext
    need curl                           command -v curl
    need patch                          command -v patch
    need perl                           command -v shasum
    need pulseaudio-utils               command -v parec
    need python3-gi-cairo               python3 -c 'import gi._gi_cairo'
    need python3-markdown-it            python3 -c 'import markdown_it'
    need gir1.2-gtk-3.0                 binding Gtk 3.0
    need gir1.2-keybinder-3.0           binding Keybinder 3.0
    need gir1.2-wnck-3.0                binding Wnck 3.0
    if ((${#missing[@]})); then
        echo "Some packages are missing. On Debian and Ubuntu:" >&2
        echo "    sudo apt install ${missing[*]}" >&2
        exit 1
    fi
}

build() {
    swift build --package-path "$server" -c release
    built="$(swift build --package-path "$server" -c release --show-bin-path)"
    # Lets a ChatGPT or Claude subscription do the thinking. The server looks for it next to itself.
    cd "$repository"
    source scripts/lib/cliproxyapi.sh
    build_cliproxyapi
    install "$CLIPROXYAPI_BUILT_DIRECTORY/cliproxyapi" "$built/"
    install -m 644 "$CLIPROXYAPI_BUILT_DIRECTORY/LICENSE" "$built/CLIProxyAPI-LICENSE.txt"
}

install_app() {
    rm -rf "$app"
    mkdir -p "$app/bin" "$(dirname "$command")" "$(dirname "$entry")" "$(dirname "$icon")"
    cp -r "$here/jarvis" "$app/"
    cp -r "$built"/{jarvis-server,JarvisReferenceHelper,cliproxyapi,CLIProxyAPI-LICENSE.txt} "$built"/*.resources "$app/bin/"
    cp "$here/jarvis/icons/jarvis.svg" "$icon"
    printf '#!/bin/sh\ncd "%s" && exec python3 -m jarvis\n' "$app" > "$command"
    chmod +x "$command"
    cat > "$entry" <<END
[Desktop Entry]
Type=Application
Name=Jarvis
Comment=Coaching hints during live conversations
Exec="$command"
Icon=jarvis
Categories=Utility;
StartupNotify=false
END
    echo "Jarvis is in your applications menu. The command is $command."
}

# .env.example says what can be in it.
load_env() {
    local file="$repository/.env"
    [ -f "$file" ] || return 0
    chmod 600 "$file"  # It holds keys.
    set -a
    # Without the empty ones, which would hide a key that is already in the environment.
    source <(grep -vE '^[A-Z_]+=\s*$' "$file")
    set +a
}

case "${1:-}" in
    --uninstall)
        rm -rf "$app" "$command" "$entry" "$icon"
        exit ;;
    "" | --run | --install) ;;
    *)
        sed -n '2,6s/^# *//p' "$0" >&2
        exit 2 ;;
esac

check_packages
build
case "${1:-}" in
    --run)
        load_env
        echo "Jarvis is starting. Look for its icon in the tray, or run this again to open the settings. Ctrl+C stops it."
        cd "$here" && exec python3 -m jarvis ;;
    --install) install_app ;;
esac
