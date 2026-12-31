#!/usr/bin/env bash
# install-zdos.sh [x86|x86_64|arm64|riscv64|metal-x86_64|uefi-arm64 ...]
# CPUs or single editions; everything without arguments
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "${ZIGDOS:-$HERE/../zdos}/ports/common.sh"
targets "$@"
USES="$HERE/../basicz"
for arch in $ARCHS; do
    app=$HERE/build/${arch/arm64/aarch64}-zdos/3DVIZOR.APP
    rebuild "$app" zig build zdos -Dzdos="$ZIGDOS"
    select_arch "$arch"
    install_app "$app" APPS_3RD
    shortcut Design 3Dvizor 'C:\APPS\3DVIZOR.APP' 'C:\DATA\3DVIZOR\3Dvizor.png'
done
icon_png "$HERE/icon/3Dvizor.ico" DATA/3DVIZOR/3Dvizor.png
