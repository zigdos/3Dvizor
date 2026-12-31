#!/usr/bin/env bash
# install-linux.sh [remove]: installs 3Dvizor into ~/.local
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
BIN=$HOME/.local/bin
DATA=${XDG_DATA_HOME:-$HOME/.local/share}
ICONS=$DATA/icons/hicolor/scalable/apps
if [ "${1:-}" = remove ]; then
    rm -f "$BIN/3Dvizor" "$ICONS/3Dvizor.svg" "$DATA/applications/3Dvizor.desktop"
    echo "Removed"
    exit
fi
(cd "$HERE" && zig build native)
mkdir -p "$BIN" "$ICONS" "$DATA/applications"
install -m 755 "$HERE/build/3Dvizor" "$BIN/3Dvizor"
install -m 644 "$HERE/icon/3Dvizor.svg" "$ICONS/3Dvizor.svg"
# Quoted, as the path may have spaces:
cat >"$DATA/applications/3Dvizor.desktop" <<END
[Desktop Entry]
Type=Application
Name=3Dvizor
Comment=Views and converts 3D models
Exec="$BIN/3Dvizor" %f
Icon=3Dvizor
Categories=Graphics;3DGraphics;Viewer;
StartupWMClass=3Dvizor
END
echo "Installed in $BIN, and in the menu"
