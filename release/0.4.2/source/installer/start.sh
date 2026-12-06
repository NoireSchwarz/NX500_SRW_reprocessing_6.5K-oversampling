#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-only
set -eu
D=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
export NX_LUT_ROOT=$D DISPLAY=${DISPLAY:-:0}
[ ! -e "$D/state/disabled" ] || { echo 'NX LUT Lite is disabled.' >&2; exit 1; }
. "$D/process.sh"
nxl_require_normal_mode || exit 1
nxl_require_no_keyscan || exit 1
# Diagnostic capture is explicit through TEST RECORDER / LENS RECORD START.
# Starting the listener must not create a persistent SD writer or500Hz observer.
/bin/sh "$D/lut.sh" recover-oled
# A damaged USB key must not become permanent across reboots. The helper
# restores only a matching captured value; leave the menu available on error.
/bin/sh "$D/video-mode.sh" usb-check || :
# Load the card catalogue once the ordinary listener is starting. The cache
# lives in RAM and the menu can read the card directly if preload is unavailable.
menu=$D/bin/nxl-menu
ops=$D/bin/nxl-fileops
cache=/tmp/nx-lut-lite/looks-catalog.txt
look_pin() {
    [ -f "$1" ] && [ ! -L "$1" ] && [ "$("$ops" sha256 "$1")" = "$2" ]
}
look_runtime() {
    [ -d "$1" ] && [ ! -L "$1" ] &&
        [ -d "$1/bin" ] && [ ! -L "$1/bin" ] &&
        [ -x "$1/bin/nxl-menu" ] && look_pin "$1/bin/nxl-menu" "$2" &&
        look_pin "$1/lut.sh" "$3" && look_pin "$1/lut-core.sh" "$4" &&
        look_pin "$1/log-lut-policy.sh" "$5"
}
unset NXL_LOOKS_BOOT
if [ -x "$ops" ] && look_pin "$ops" c5ab4fad18a3908f2c90058665b158c925267d88dd9c2e01c349fa9b149d759d; then
    if look_runtime "$D/looks-runtime-v2" 36525562f290d1e18ba541a9504595d56b30972c45ae5c1f95baab2a6f5156d9 1518e68083ddc81c01f7ea40d07eb27583eb259d680de93b1aa9611a9e2ec891 97f61d4225c4d798069cf02544dcccaee7b66ed5ccf0703d624867d368c4d61a e45a2767438fbc0130707afec02b18c10c44e917e6f6ca1b61da3ef1b910c72a; then
        menu=$D/looks-runtime-v2/bin/nxl-menu
    elif look_runtime "$D/looks-runtime" 348f40f9a4876a620f2d1a235cac542d4acaaaf3d7b8e1f08b66c21584a797a8 a86d892cc3cfcb648297fcc726eb633f6fc11f9456dc25ddca043e07e4b54c9c 4e207cca281a4c320b2532d489a3b192f4d8c0fdb7874489599ed19f4ef6c3db e45a2767438fbc0130707afec02b18c10c44e917e6f6ca1b61da3ef1b910c72a; then
        menu=$D/looks-runtime/bin/nxl-menu
    fi
fi
if [ "$menu" != "$D/bin/nxl-menu" ]; then
    run=${cache%/*}
    tmp=$cache.$$
    if [ ! -L "$run" ] && mkdir -p "$run" &&
        [ ! -L "$cache" ] && { [ ! -e "$cache" ] || [ -f "$cache" ]; } &&
        [ ! -L "$tmp" ] && (umask 077; set -C; : > "$tmp"); then
        if "$menu" --looks-text-preload > "$tmp" && mv -f "$tmp" "$cache"; then
            export NXL_LOOKS_BOOT=$cache
        else
            rm -f "$tmp"
        fi
    fi
fi
exec "$D/bin/nxl-keys" "$menu"
