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
pin "$ops" c5ab4fad18a3908f2c90058665b158c925267d88dd9c2e01c349fa9b149d759d && pin "$mod/process.sh" cf0f12a1b5eba46ae9ec46c2d3b98ff16aed93582d29d378e157ea5d32589867 && { pin "$rt/full-menu.sh" d4ede6d20c9be3584574fe6518334252ece1380a4700c9d85f83f2f0529a95fc || pin "$rt/full-menu.sh" e13ca2d4fd6e5b9b58317ae953c674f7708c1d55e51c7d283d13522cb50289bd || pin "$rt/full-menu.sh" c208b49048c2d33fb6adeb8ec6c703fddd469468ba7381647ec604b69856fe3e || pin "$rt/full-menu.sh" 77f86012a8f7c985a085cf44fd55f21a4b800acf9f9d5bec53980264435d8021 || pin "$rt/full-menu.sh" fb76f8078bae5846fc1f929020201cb4ca42fbf4ffbb4c8631daff1101644006 || pin "$rt/full-menu.sh" 8fc9675c1c8c9e78515288ab169df0fcf457a6d7bcaa18ab70891231d81c7887 || pin "$rt/full-menu.sh" 083a16d386d4f3647a6d76522f5a8e239542c85b37c7745f28d5365d77d80e5b || pin "$rt/full-menu.sh" 94e57cea543e45eef6ed0227394f417b7a9a9cc33400c879231b486dfd3ee4d8 || pin "$rt/full-menu.sh" c25e0a46de6f4c7ddda528fdcfc6340f7d2adb0ea1c426b6c762324510b2d491 || pin "$rt/full-menu.sh" 67e3fc1e32c5d80c32a82c8e071f5c2dbc5cc5584f48a3d0d45b12af51a2918a || pin "$rt/full-menu.sh" 8f35d6d488ecb5ce5513beea2a1130eea700d408a95a2c88ead55cfa9f46ee37 || pin "$rt/full-menu.sh" 8aa2bd56e32f564d8fdf71376a0e4f82af2facbb1d0fea45c7a331e4d8e43037 || pin "$rt/full-menu.sh" 95e2df38893c9d3d99e29b0f171f3ba8e95cea5b502371b41f6f7ff37b23cf91 || pin "$rt/full-menu.sh" 074e5550d69a58c309267d9d32c19e1ea970e479f55b933f95bd34588f280b3e || pin "$rt/full-menu.sh" 2df160a6e776f9d080f61c7e6534d1c008b02bde3b056b027fe7157e2a327273 || pin "$rt/full-menu.sh" b9e82f2cc2b27adff3dd4baaadfe922d1e71c47e005876152d0aea1b69a04fa6 || pin "$rt/full-menu.sh" ed8a8909d716382d8178cba96335ac26f4e4995d079e77c8900f0226682031ed || pin "$rt/full-menu.sh" bd70c793511091159c33573aebc5070acad9611589f64985f0e833f73077d4c2; } &&
    pin "$rt/nxl-eye-af.so" 5a37001f6d070dce420687e0b996ab569ceaab650d6b48770f591962e18e17f7 || exit 1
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
if pin "$rt/af-normal/start.sh" 27f4035f9dc2794db6f3bef5de52d4d07d355ecaaeed624f8f63a2a11c5f80c8; then
    /bin/sh "$rt/af-normal/start.sh" "$pid" </dev/null >/dev/null 2>&1 &
fi
exit 0
