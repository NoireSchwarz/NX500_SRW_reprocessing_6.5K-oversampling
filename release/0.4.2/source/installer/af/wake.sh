#!/bin/sh
# The single owner of Eye AF enablement and the full-mod key listener.
# A mounted SD card is optional. No SD callback is involved in starting either module.
set -u
umask 077
task_root=
rt=$task_root/usr/local/lib/nxl-full040-r11-portrait6
state=$task_root/opt/usr/nxl-full040-r11-portrait6
mod=$task_root/opt/usr/nx-lut-lite
run=$task_root/tmp/nx-lut-lite
ops=$rt/fileops.arm
sd=$task_root/mnt/mmc
regular() { [ -f "$1" ] && [ ! -L "$1" ]; }
pin() { regular "$1" && [ "$("$ops" sha256 "$1")" = "$2" ]; }
normal() {
    [ "$(cat "$task_root/sys/class/extcon/USB/state" 2>/dev/null)" = 0 ] &&
        [ -f "$task_root/tmp/.hib_post" ] && [ ! -e "$task_root/opt/etc/.hib_capturing" ] || return 1
    case "$(cat "$task_root/sys/power/bootmode" 2>/dev/null)" in 2|3) ;; *) return 1;; esac
    awk 'NR==1 {ok=($1=="Filename")} $1=="/dev/mmcblk0p9" {busy=1} END {exit !(ok && !busy)}' "$task_root/proc/swaps"
}
card_up() {
    normal && awk '$1=="/dev/mmcblk1p1" && ($2=="/mnt/mmc" || $2=="/opt/storage/sdcard") {ok=1} END {exit !ok}' "$task_root/proc/mounts"
}
record() {
    regular "$state/armed" && [ -d "$state" ] && [ ! -L "$state" ] && [ ! -L "$state/normal-wake.status" ] || return 1
    tmp=$state/.unified-status.$$
    (set -C; printf 'interface=full040-repair-1\neye_build=nxl-full040-r11-portrait6\nsource=hib_post.service\nresult=%s\nboot_id=%s\ncamera_pid=%s\nuptime=%s\n' \
        "$1" "${current:-unknown}" "${pid:-0}" "$(cut -d' ' -f1 "$task_root/proc/uptime")" > "$tmp") &&
        mv -f "$tmp" "$state/normal-wake.status" || return 1

    if [ "$1" = EYE_AND_MENU_READY ] && card_up && [ -n "${leaf:-}" ]; then
        parent=$sd/NXDEMO51/$leaf
        report=$parent/resume
        if [ -d "$parent" ] && [ ! -L "$parent" ] && [ ! -L "$report" ] &&
           mkdir -p "$report" && [ ! -e "$report/normal-start.txt" ] && [ ! -L "$report/normal-start.txt" ]; then
            (set -C; cat "$state/normal-wake.status" > "$report/normal-start.txt") || :
        fi
    fi
}
stop() { record "$1"; exit 1; }
normal || exit 0
pin "$ops" c5ab4fad18a3908f2c90058665b158c925267d88dd9c2e01c349fa9b149d759d && pin "$mod/process.sh" cf0f12a1b5eba46ae9ec46c2d3b98ff16aed93582d29d378e157ea5d32589867 && pin "$rt/full-menu.sh" a02a86618216c135ea7e766a1b526b5b6a076f8b4bd2dbf80e53db45d2cc34c0 &&
    pin "$rt/nxl-eye-af.so" f26a2621b6e535f3040e9a535a8334f0e6d46dbe7ffdc5162bf41b0816fdb309 || exit 1
regular "$state/armed" && regular "$state/launch-claim" && regular "$rt/capture-origin" || exit 1
{ IFS= read -r previous && IFS= read -r policy && IFS= read -r leaf; } < "$state/armed" || exit 1
suffix=${leaf#FAST_START_EYE_AF_ROOTLIB_}
case "$suffix" in "$leaf"|''|*[!0-9_]*) exit 1;; esac
current=$(cat "$task_root/proc/sys/kernel/random/boot_id") || exit 1
[ "$policy" = EYE ] && [ -n "$previous" ] && [ "$previous" != "$current" ] &&
    "$ops" same "$state/armed" "$rt/capture-origin" || stop CAPTURE_GENERATION_MISMATCH
claim=$state/launch-claim
grep -Fqx "boot_id=$current" "$claim" && grep -Fqx 'policy=EYE' "$claim" &&
    dmesg | grep -Fq 'kernel_resume start!' || stop RESTORED_CAPTURE_UNCONFIRMED
pid=$(sed -n 's/^camera_pid=//p' "$claim")
case "$pid" in ''|0|*[!0-9]*) stop INVALID_CAMERA_PID;; esac
. "$mod/process.sh"
record WAITING_FOR_CAMERA
n=0
while normal; do
    reason=CAMERA_PROCESS_NOT_READY
    if [ "$(readlink "$task_root/proc/$pid/exe" 2>/dev/null)" = /usr/apps/com.samsung.di-camera-app/bin/di-camera-app ]; then
        if message=$(nxl_require_normal_mode 2>&1); then break; fi
        case "$message" in
            'Factory script mode (dfmsd) is active.'*) reason=FACTORY_MODE_ACTIVE;;
            *) reason=PROCESS_STATE_UNAVAILABLE;;
        esac
    fi
    [ "$n" -lt 45 ] || stop "$reason"
    sleep 1; n=$((n+1))
done
normal || exit 0
eye=/usr/local/lib/nxl-full040-r11-portrait6/nxl-eye-af.so
dev=$(sed -n 's/^mapped_dev=//p' "$claim"); ino=$(sed -n 's/^mapped_ino=//p' "$claim")
grep -Fqx "file=$eye" "$claim" &&
    awk -v d="$dev" -v i="$ino" -v p="$eye" '$4==d && $5==i && $2~/x/ && $6==p && NF==6 {ok=1} END {exit !ok}' \
        "$task_root/proc/$pid/maps" || stop EYE_LIBRARY_NOT_IN_CAPTURE_PROCESS
[ ! -e "$mod/state/disabled" ] || stop MODULE_DISABLED
[ ! -L "$run" ] && mkdir -p "$run" && mkdir "$run/unified-wake.lock" || exit 1
trap 'rmdir "$run/unified-wake.lock"' 0
token=$run/eye-af.resume-ready
if [ -e "$token" ] || [ -L "$token" ]; then
    regular "$token" && [ "$(cat "$token")" = "$pid" ] || stop EYE_READY_CONFLICT
else
    (set -C; printf '%s\n' "$pid" > "$token") || stop EYE_ENABLE_FAILED
fi
# Enabling the eye library precedes opening the menu's key inputs.
/bin/sh "$rt/full-menu.sh" || stop EYE_READY_MENU_START_FAILED
regular "$run/listener.ready" && IFS= read -r key_pid < "$run/listener.ready" || stop EYE_READY_MENU_UNCONFIRMED
case "$key_pid" in ''|0|*[!0-9]*) stop EYE_READY_MENU_UNCONFIRMED;; esac
[ "$(readlink "$task_root/proc/$key_pid/exe" 2>/dev/null)" = /opt/usr/nx-lut-lite/bin/nxl-keys ] || stop EYE_READY_MENU_UNCONFIRMED
record EYE_AND_MENU_READY
fix=$task_root/usr/local/lib/nxl-af-power-042-warm
if pin "$fix/power-key.arm" ed0fd70a6f9b9be3505e9eeb1f149b4ec16bef76e76772329667071788bcfab0 && pin "$fix/control.sh" 058fc4239ea9f272bf485cc12147ab71475c8b4aaef6c4ac27291cc348bed18c; then
    "$fix/power-key.arm" "$fix/control.sh" "$pid" </dev/null >/dev/null 2>&1 &
fi
exit 0
