#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-only
# Own the original camera's temporary timer protection for this session.
set -u
export LC_ALL=C
owner=$1
birth=$2
camera=$3
camera_birth=$4
protected_before=$5
ops=/opt/usr/nx-lut-lite/bin/nxl-fileops
st=/usr/bin/st
for id in "$owner" "$birth" "$camera" "$camera_birth"; do
    case "$id" in ''|0|*[!0-9]*) exit 2;; esac
done
case "$protected_before" in 0|1) ;; *) exit 2;; esac
same_process() {
    [ "$(awk '{sub(/^.*\) /, ""); if ($1!="Z" && NF>=20) print $20}' "/proc/$1/stat" 2>/dev/null)" = "$2" ]
}
same_camera() { same_process "$camera" "$camera_birth" &&
    [ "$(readlink "/proc/$camera/exe")" = /usr/apps/com.samsung.di-camera-app/bin/di-camera-app ]; }
pin() { [ -f "$1" ] && [ ! -L "$1" ] && [ "$("$ops" sha256 "$1")" = "$2" ]; }
same_process "$owner" "$birth" && same_camera && [ "$(cat /sys/class/extcon/USB/state)" = 0 ] || exit 3
pin "$st" 3cb369d598d35ad498651cb8e409137c424af3ac52afa7e97e2b0dd475f2e370 || exit 3
restore() {
    trap - EXIT
    trap '' HUP INT TERM
    [ "$protected_before" = 0 ] || exit 0
    for pass in 1 2 3; do
        same_camera || exit 0
        "$st" app nx menu powersave on >/dev/null 2>&1 && exit 0
        sleep 1
    done
    exit 7
}
trap restore EXIT
trap 'exit 0' HUP INT TERM
if [ "$protected_before" = 0 ]; then
    same_camera && "$st" app nx menu powersave off >/dev/null 2>&1 || exit 6
fi
same_process "$owner" "$birth" || exit 6
printf 'ACTIVE\n' || exit 6
while same_process "$owner" "$birth" && same_camera; do sleep 1; done
