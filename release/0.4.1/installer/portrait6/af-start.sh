#!/bin/sh
set -u
umask 077
task_root=
rt=$task_root/usr/local/lib/nxl-full040-r11-portrait6
mod=$task_root/opt/usr/nx-lut-lite
ops=$rt/fileops.arm
kit=$rt/af-normal
app=/usr/apps/com.samsung.di-camera-app/bin/di-camera-app
pid=${1:-}
case "$pid" in ''|0|1|*[!0-9]*) exit 1;; esac
regular() { [ -f "$1" ] && [ ! -L "$1" ]; }
pin() { regular "$1" && [ "$("$ops" sha256 "$1")" = "$2" ]; }
birth() { awk '{sub(/^.*\) /, ""); if ($1!="Z" && NF>=20) print $20}' "$task_root/proc/$pid/stat" 2>/dev/null; }
start=$(birth)
case "$start" in ''|0|*[!0-9]*) exit 1;; esac
pin "$mod/process.sh" cf0f12a1b5eba46ae9ec46c2d3b98ff16aed93582d29d378e157ea5d32589867 && pin "$kit/transport.arm" a05f91a47a8f119ebcb8ec15588c29a016484e1aa03e4f3d5824b971561352e4 &&
    pin "$kit/runtime.arm" cd10210ae132d7445d1d9e946d26dda47b04e3399a07f9e648e7e454f8b76767 || exit 1
. "$mod/process.sh"
same_preview() {
    [ "$(birth)" = "$start" ] &&
        [ "$(readlink "$task_root/proc/$pid/exe" 2>/dev/null)" = "$app" ] &&
        [ "$(cat "$task_root/sys/class/extcon/USB/state" 2>/dev/null)" = 0 ] &&
        [ -f "$task_root/tmp/.hib_post" ] && [ ! -e "$task_root/opt/etc/.hib_capturing" ] &&
        [ ! -e "$task_root/run/nxl-full040-rebuild.lock" ] && [ ! -e "$mod/state/disabled" ] &&
        [ ! -e "$task_root/tmp/nx-lut-lite/wifi-hotspot.owner" ] &&
        nxl_require_normal_mode || return 1
    case "$(cat "$task_root/sys/power/bootmode" 2>/dev/null)" in 2|3) ;; *) return 1;; esac
    awk 'NR==1 {ok=($1=="Filename")} $1=="/dev/mmcblk0p9" {busy=1} END {exit !(ok && !busy)}' "$task_root/proc/swaps"
}
work=$task_root/tmp/nxl-af-normal-$pid-$start
[ ! -L "$work" ] && mkdir -p "$work" && [ -d "$work" ] && [ ! -L "$work/lock" ] || exit 1
exec 9>"$work/lock"
pin "$task_root/usr/bin/flock" dbf2c45194ce4d6a66978022db379dbe490b70ed82877f21c32bd32474735322 && "$task_root/usr/bin/flock" -n -x 9 || exit 1
if ! regular "$work/applied"; then
    [ ! -e "$work/lease" ] && [ ! -L "$work/lease" ] || exit 1
    n=0
    until same_preview; do
        [ "$n" -lt 25 ] && [ "$(birth)" = "$start" ] || exit 0
        sleep 1
        n=$((n+1))
    done
    # Boot can coincide with a native capture transaction. Only retry when
    # the previous attempt left neither an AF lease nor a pending transaction.
    n=0
    until "$kit/transport.arm" apply "$work/lease"; do
        if [ -d "$work/lease.bridge" ] && [ ! -L "$work/lease.bridge" ]; then
            rm -f "$work/lease.bridge/"* && rmdir "$work/lease.bridge" || exit 1
        fi
        [ "$n" -lt 2 ] && [ ! -e "$work/lease" ] && [ ! -L "$work/lease" ] &&
            [ ! -e "$task_root/tmp/nx-lut-lite/af-trial.pending" ] && same_preview || exit 1
        n=$((n+1))
        sleep 3
    done
    if [ -d "$work/lease.bridge" ] && [ ! -L "$work/lease.bridge" ]; then
        rm -f "$work/lease.bridge/"* && rmdir "$work/lease.bridge" || :
    fi
    regular "$work/lease" && (set -C; : > "$work/applied") || exit 1
fi
exec "$kit/runtime.arm" "$work/lease" "$pid" "$start"
