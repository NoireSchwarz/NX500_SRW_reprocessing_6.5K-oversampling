#!/bin/sh
# Supervise only the optional AF runtime. Portrait6 owns eye detection and the menu.
set -u
umask 077
root=
fix=$root/usr/local/lib/nxl-af-power-042-warm
af=$root/usr/local/lib/nxl-full040-r11-portrait6/af-normal
mod=$root/opt/usr/nx-lut-lite
run=$root/tmp/nx-lut-lite
ops=$fix/fileops.arm
flock=$root/usr/bin/flock
app=/usr/apps/com.samsung.di-camera-app/bin/di-camera-app
pid=${1:-}
case "$pid" in ''|0|1|*[!0-9]*) exit 1;; esac

regular() { [ -f "$1" ] && [ ! -L "$1" ]; }
absent() { [ ! -e "$1" ] && [ ! -L "$1" ]; }
pin() { regular "$1" && [ "$("$ops" sha256 "$1")" = "$2" ]; }
birth() {
    awk '{sub(/^.*\) /, ""); if ($1!="Z" && NF>=20) print $20}' "$root/proc/$pid/stat" 2>/dev/null
}
start=$(birth)
case "$start" in ''|0|*[!0-9]*) exit 1;; esac
same_app() { [ "$(birth)" = "$start" ] && [ "$(readlink "$root/proc/$pid/exe")" = "$app" ]; }

pin "$af/start.sh" 9c88cec2b62f4ab97ef85867b7b245da25b022a3780534eebdf2004c5b261eef && pin "$af/runtime.arm" cd10210ae132d7445d1d9e946d26dda47b04e3399a07f9e648e7e454f8b76767 && pin "$af/transport.arm" a05f91a47a8f119ebcb8ec15588c29a016484e1aa03e4f3d5824b971561352e4 &&
    pin "$mod/process.sh" cf0f12a1b5eba46ae9ec46c2d3b98ff16aed93582d29d378e157ea5d32589867 && pin "$flock" dbf2c45194ce4d6a66978022db379dbe490b70ed82877f21c32bd32474735322 || exit 1
. "$mod/process.sh"
restore=$af/transport.arm

if pin "$fix/return.arm" e21262e01e9a45e74b7e040f599e024c48b69b2d99f849d764484331e13240f6; then
    restore=$fix/return.arm

fi
ready_preview() {
    same_app && [ "$(cat "$root/sys/class/extcon/USB/state" 2>/dev/null)" = 0 ] &&
        [ -f "$root/tmp/.hib_post" ] && absent "$root/opt/etc/.hib_capturing" &&
        absent "$root/run/nxl-full040-rebuild.lock" && absent "$mod/state/disabled" &&
        absent "$run/wifi-hotspot.owner" && absent "$run/af-trial.pending" && nxl_require_normal_mode || return 1
    case "$(cat "$root/sys/power/bootmode" 2>/dev/null)" in 2|3) ;; *) return 1;; esac
    awk 'NR==1 {ok=($1=="Filename")} $1=="/dev/mmcblk0p9" {busy=1} END{exit !(ok&&!busy)}' "$root/proc/swaps"
}

work=$root/tmp/nxl-af-normal-$pid-$start
state=$root/tmp/nxl-af-power-042-warm-$pid-$start
[ ! -L "$state" ] && mkdir -p "$state" && absent "$state/controller" && mkdir "$state/controller" || exit 0
release_count=0

runtime_owner() { [ "$(readlink "$root/proc/$child/exe" 2>/dev/null)" = "$af/runtime.arm" ]; }
start_aux() {
    # Preserve the cold startup cadence and the existing time budgets.
    interval=1
    preview_checks=20
    applied_checks=100
    if [ "$action" = W ]; then
        interval=0.2
        preview_checks=100
        applied_checks=500
    fi
    n=0
    until ready_preview; do
        [ "$n" -lt "$preview_checks" ] && same_app || return 1
        sleep "$interval" || return 1
        n=$((n+1))
    done
    [ ! -L "$work" ] && absent "$work/lease" && absent "$work/applied" || return 1
    /bin/sh "$af/start.sh" "$pid" 3<&- 4>&- </dev/null >/dev/null 2>&1 &
    child=$!
    n=0
    until runtime_owner && regular "$work/lease" && regular "$work/applied"; do
        [ "$n" -lt "$applied_checks" ] && kill -0 "$child" 2>/dev/null && same_app || return 1
        sleep "$interval" || return 1
        n=$((n+1))
    done
}

prepare_return_lease() {
    prepared_return=$work/prepared-return-$release_count
    mkdir "$prepared_return" && cp "$work/lease" "$prepared_return/lease" || prepared_return=
}

return_with_lock() {
    runtime_owner || return 1
    kill -TERM "$child" || return 1
    # start.sh passes this lock to runtime.arm. The kernel wakes us when it closes.
    "$flock" -w 6 -x 9 && ! runtime_owner || return 1
    ready_preview || return 1
    "$restore" restore "$target/lease" 3<&- 4>&- || return 1
    return_bridge=$target/lease.bridge
    absent "$run/af-trial.pending" && regular "$return_bridge/CAP.returned" || return 1
    mv "$work/lease" "$target/original-lease" && mv "$work/applied" "$target/applied"
}

return_aux() {
    # Validate the current lease even when its private copy was prepared earlier.
    ready_preview && regular "$work/lease" && regular "$work/applied" || return 2
    if [ -n "$prepared_return" ] && [ ! -L "$prepared_return" ] &&
        regular "$prepared_return/lease" && "$ops" same "$work/lease" "$prepared_return/lease"; then
        target=$prepared_return
    else
        target=$work/returned-$release_count
        mkdir "$target" && cp "$work/lease" "$target/lease" && "$ops" same "$work/lease" "$target/lease" || return 2
    fi
    regular "$work/lock" || return 1
    return_with_lock 9<>"$work/lock"
}

phase=waiting
while IFS= read -r action <&3; do
    case "$action:$phase" in
        A:waiting|W:returned)
            start_aux || { printf N >&4; exit 1; }
            prepare_return_lease
            phase=active
            ;;
        R:active)
            return_aux || { printf N >&4; exit 1; }
            wait "$child" 2>/dev/null || :
            phase=returned
            release_count=$((release_count+1))
            ;;
        *) printf N >&4; exit 1;;
    esac
    printf Y >&4 || exit 1
done
