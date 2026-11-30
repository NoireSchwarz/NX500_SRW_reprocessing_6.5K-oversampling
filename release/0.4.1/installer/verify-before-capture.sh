#!/bin/sh
# Read the current capture manager before the OEM image writer runs.
# Use stdout or the selected build profile's RAM directory. A failure closes the gate.
set -u
LC_ALL=C
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL PATH
root=
ctl=$root/usr/bin/systemctl
event=hib_post.service
watch=hib_post.path
companion=nxl-full040-resume.service
helper=/usr/local/lib/nxl-full040/wake.sh
stage=before-capture
if [ "$#" = 1 ] && [ "$1" = --when-capturing ]; then
    # These are the two exact no-write exits in the original hibernation.sh.
    # Other boot modes with the marker present must still pass the capture test.
    [ -e "$root/etc/snapshot" ] || exit 0
    if [ "$(cat "$root/sys/power/bootmode" 2>/dev/null)" = 4 ]; then exit 0; fi
    set -- --record
fi

case "$#/${1:-}" in
    0/) ;;
    1/--record|1/--at-preparation|1/--at-image-write)
        [ "$1" != --at-image-write ] || stage=image-header
        [ "$1" != --at-preparation ] || stage=image-preparation
        proofdir=$root/run/nxl-full040-capture
        umask 077
        if [ ! -e "$proofdir" ] && [ ! -L "$proofdir" ]; then
            mkdir "$proofdir" || { [ -d "$proofdir" ] && [ ! -L "$proofdir" ]; } || exit 1
        fi
        [ -d "$proofdir" ] && [ ! -L "$proofdir" ] || exit 1
        receipt=$proofdir/$stage.$$.txt
        [ ! -e "$receipt" ] && [ ! -L "$receipt" ] || exit 1
        set -C
        exec > "$receipt" 2>&1
        ;;
    *) exit 2;;
esac

stop() { printf 'decision=STOP\nreason=%s\n' "$1"; exit 1; }
value() {
    printf '%s\n' "$1" | awk -v key="$2" 'index($0,key "=")==1 {
        count++; v=substr($0,length(key)+2)
    } END {if(count!=1)exit 1; print v}'
}
has_word() {
    printf '%s\n' "$1" | awk -v word="$2" '{for(i=1;i<=NF;i++)if($i==word)ok=1} END {exit !ok}'
}
loaded() {
    [ "$(value "$1" LoadState)" = loaded ] && [ "$(value "$1" NeedDaemonReload)" = no ]
}
query_event() {
    "$ctl" --all show "$event" -p LoadState -p Wants -p TriggeredBy -p NeedDaemonReload
}
snapshot_untouched() {
    [ -e "$root/etc/snapshot" ] && [ ! -e "$root/tmp/.hib_post" ] &&
        awk 'NR==1 {header=($1=="Filename")} $1=="/dev/mmcblk0p9" {started=1}
             END {exit !(header && !started)}' "$root/proc/swaps"
}
# The stock program clears the image header before enabling swap. An empty
# swaps list by itself also occurs in that destructive pre-swap interval.
writer_state_valid() {
    status=$("$ctl" --all show hibernation.service -p LoadState -p ActiveState -p SubState -p NeedDaemonReload \
        -p ExecMainStartTimestampMonotonic -p ExecMainPID -p ExecStart) || return 1
    printf '[hibernation.service.%s]\n%s\n' "$1" "$status"
    loaded "$status" || return 1
    started=$(value "$status" ExecMainStartTimestampMonotonic) || return 1
    pid=$(value "$status" ExecMainPID) || return 1
    state=$(value "$status" ActiveState)/$(value "$status" SubState)
    case "$stage" in
        before-capture)
            [ "$started" = 0 ] && [ "$pid" = 0 ] || return 1
            case "$state" in inactive/dead|activating/start-pre) return 0;; *) return 1;; esac
            ;;
        image-header|image-preparation)
            [ "$state" = activating/start ] && [ "$pid" = "${PPID:-}" ] || return 1
            printf '%s\n' "$pid" "$started" | awk 'BEGIN {ok=1} !/^[1-9][0-9]*$/ {ok=0} END {exit !ok}' || return 1
            main=$(value "$status" ExecStart) || return 1
            printf '%s\n' "$main" | awk -F ' ; ' '
                $1=="{ path=/usr/bin/hibernation.sh" && $2=="argv[]=/usr/bin/hibernation.sh" &&
                $3=="ignore_errors=no" && $0!~/}.*\{/ {ok=1}
                END {exit !ok}'
            ;;
    esac
}
printf 'check=NX500_FULL040_PRECAPTURE_2\nstage=%s\n' "$stage"
boot=$(cat "$root/proc/sys/kernel/random/boot_id") || stop BOOT_ID_UNAVAILABLE
printf '%s\n' "$boot" | grep -Eq '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' || stop INVALID_BOOT_ID
mode=$(cat "$root/sys/power/bootmode") || stop BOOT_MODE_UNAVAILABLE
printf 'boot_id=%s\nbootmode=%s\n' "$boot" "$mode"
case "$mode" in 1|3) ;; *) stop NOT_A_CAPTURE_BOOT;; esac
snapshot_untouched || stop NOT_BEFORE_SNAPSHOT_PREPARATION
link=$root/etc/systemd/system/$event.wants/$companion
[ -L "$link" ] && [ "$(readlink "$link")" = "/etc/systemd/system/$companion" ] || stop ON_DISK_LINK_MISMATCH

# Take the inventory first so that requesting a unit by name cannot repair an
# old saved manager as a side effect and make it look like the capture manager.
inventory=$("$ctl" --all --full --no-pager --no-legend list-units) || stop INVENTORY_UNAVAILABLE
writer_reason=OEM_WRITER_ALREADY_STARTED_OR_UNKNOWN
[ "$stage" = before-capture ] || writer_reason=WRITER_IS_NOT_CURRENT_STOCK_MAIN
writer_state_valid before || stop "$writer_reason"
for unit in "$watch" "$event" "$companion"; do
    printf '%s\n' "$inventory" | awk -v name="$unit" '
      {for(i=1;i<NF;i++) if($i==name && $(i+1)=="loaded") ok=1}
      END {exit !ok}' || stop "NOT_IN_CAPTURE_MANAGER_$unit"
done
path_view=$("$ctl" --all show "$watch" -p LoadState -p Triggers -p NeedDaemonReload) || stop PATH_QUERY_FAILED
event_view=$(query_event) || stop EVENT_QUERY_FAILED
child_view=$("$ctl" --all show "$companion" -p LoadState -p After -p ActiveState -p ExecStart -p NeedDaemonReload) || stop COMPANION_QUERY_FAILED
printf '[%s]\n%s\n[%s]\n%s\n[%s]\n%s\n' "$watch" "$path_view" "$event" "$event_view" "$companion" "$child_view"
loaded "$path_view" && loaded "$event_view" && loaded "$child_view" || stop UNITS_STALE_OR_UNLOADED
has_word "$(value "$path_view" Triggers)" "$event" &&
    has_word "$(value "$event_view" TriggeredBy)" "$watch" || stop STOCK_EVENT_DISCONNECTED
has_word "$(value "$event_view" Wants)" "$companion" || stop COMPANION_MISSING_FROM_WANTS
has_word "$(value "$child_view" After)" "$event" || stop WRONG_RESUME_ORDER
[ "$(value "$child_view" ActiveState)" = inactive ] || stop COMPANION_NOT_WAITING_FOR_RESTORE
cmd=$(value "$child_view" ExecStart) || stop HELPER_UNAVAILABLE
printf '%s\n' "$cmd" | awk -F ' ; ' -v argv="argv[]=/bin/sh $helper" '
    $1=="{ path=/bin/sh" && $2==argv && $3=="ignore_errors=no" && $0!~/}.*\{/ {ok=1}
    END {exit !ok}' || stop WRONG_RESUME_HELPER
if [ "$stage" = image-header ]; then
    after_event=$(query_event) || stop EVENT_QUERY_FAILED
    [ "$event_view" = "$after_event" ] || stop EVENT_CHANGED_BEFORE_IMAGE_WRITE
fi
[ "$(cat "$root/proc/sys/kernel/random/boot_id")" = "$boot" ] &&
    [ "$(cat "$root/sys/power/bootmode")" = "$mode" ] && snapshot_untouched || stop CAPTURE_STATE_CHANGED
writer_state_valid after || stop "$writer_reason"
old_master=$root/etc/systemd/system/multi-user.target.wants/nx-on-wake.service
[ ! -e "$old_master" ] && [ ! -L "$old_master" ] || stop OLD_WAKE_MASTER_STILL_ENABLED
ops=$root/usr/local/lib/nxl-full040-r11-portrait6/fileops.arm
[ -f "$root/usr/local/lib/nxl-full040-r11-portrait6/launch.sh" ] && [ ! -L "$root/usr/local/lib/nxl-full040-r11-portrait6/launch.sh" ] && [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/launch.sh")" = 6073a976646731a4f763b2498ec7bfd9e28f4738a991d3c039e62ea84c61062f ] || stop UNIFIED_PAYLOAD_MISMATCH
[ -f "$root/usr/local/lib/nxl-full040-r11-portrait6/dispatch.sh" ] && [ ! -L "$root/usr/local/lib/nxl-full040-r11-portrait6/dispatch.sh" ] && [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/dispatch.sh")" = 77b85b82b14632c6e54a2708e59fcac225d8fc912a3a4729117cfa8649e15b7b ] || stop UNIFIED_PAYLOAD_MISMATCH
[ -f "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh" ] && [ ! -L "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh" ] && { [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh")" = d4ede6d20c9be3584574fe6518334252ece1380a4700c9d85f83f2f0529a95fc ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh")" = e13ca2d4fd6e5b9b58317ae953c674f7708c1d55e51c7d283d13522cb50289bd ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh")" = c208b49048c2d33fb6adeb8ec6c703fddd469468ba7381647ec604b69856fe3e ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh")" = 77f86012a8f7c985a085cf44fd55f21a4b800acf9f9d5bec53980264435d8021 ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh")" = fb76f8078bae5846fc1f929020201cb4ca42fbf4ffbb4c8631daff1101644006 ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh")" = 8fc9675c1c8c9e78515288ab169df0fcf457a6d7bcaa18ab70891231d81c7887 ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh")" = 083a16d386d4f3647a6d76522f5a8e239542c85b37c7745f28d5365d77d80e5b ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh")" = 94e57cea543e45eef6ed0227394f417b7a9a9cc33400c879231b486dfd3ee4d8 ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh")" = c25e0a46de6f4c7ddda528fdcfc6340f7d2adb0ea1c426b6c762324510b2d491 ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh")" = 67e3fc1e32c5d80c32a82c8e071f5c2dbc5cc5584f48a3d0d45b12af51a2918a ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh")" = 8f35d6d488ecb5ce5513beea2a1130eea700d408a95a2c88ead55cfa9f46ee37 ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh")" = 8aa2bd56e32f564d8fdf71376a0e4f82af2facbb1d0fea45c7a331e4d8e43037 ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh")" = 95e2df38893c9d3d99e29b0f171f3ba8e95cea5b502371b41f6f7ff37b23cf91 ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh")" = 074e5550d69a58c309267d9d32c19e1ea970e479f55b933f95bd34588f280b3e ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh")" = 2df160a6e776f9d080f61c7e6534d1c008b02bde3b056b027fe7157e2a327273 ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh")" = b9e82f2cc2b27adff3dd4baaadfe922d1e71c47e005876152d0aea1b69a04fa6 ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh")" = ed8a8909d716382d8178cba96335ac26f4e4995d079e77c8900f0226682031ed ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh")" = bd70c793511091159c33573aebc5070acad9611589f64985f0e833f73077d4c2 ]; } || stop UNIFIED_PAYLOAD_MISMATCH
[ -f "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh" ] && [ ! -L "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh" ] && { [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh")" = bd67571a1ce20fb175b3d685cb4d755bdd974751da6a1b2fbb993e8be1214e68 ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh")" = 69bcb83efdb2c8426f920037db922bd37866dc651b8e029a6e3405bf13b2069b ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh")" = e64f1e3456e1ad331e65fdfa5252dd5b8cc2ff75be1fa4f2ef8eabd264dc1c1b ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh")" = b738da140c1526cf0a128d8d9f2e010256bb3dbb4a12d0469e30b3fc05c0fc1d ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh")" = b045c7c43385cc04970bc3e4f2be57575428432ab35489a52d3fc075fef04ba0 ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh")" = 0411bd7f6739664af5b8f3673c3f707b925649d9e06cdb5da3bf79ec233d88d3 ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh")" = 62e1d40505695e90f0dee789a84cff8923b9f857730f502641b935226b99f2f6 ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh")" = ef66f0ed012e9b5e1623a743bba80ce7460c6a19b4203c63897aac355f4b153a ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh")" = 98aca12f6e8ed7ca6ebd3160c97e30ccb9380af014888e469f02e39cc3fd7b15 ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh")" = 983961dd97205e3d5977a0a0f36783619c3a79320f4a6f623678a6a11b48c6e9 ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh")" = c4f0c35b71d7ecadc0bb312945d848b22f32cf4d69cb73efe8bb0531fa3e0705 ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh")" = 1857e594daeb989be76616353f285eff62bc5744c213005cbba9610be21b530a ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh")" = 8578732af4b3b5424bfabcfb605cdcc0c2fafe01f7ab37e53950c068e80799d5 ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh")" = 9ca46c3f39e9365fdcb2dfdea02ad64a1be4a257a0628cb495e6434c918bfa01 ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh")" = 61d589cdb47cacc65817b9d9a775518cad0c9ac1e98887869647398eb88fa57c ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh")" = 0f5aac16e32f5bfeedf747fac393019c9682a65764f28eb09f760894e87a0797 ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh")" = a4ed3977da1a9efcc0b2e9273bcfc6af6b995b781223cb93abb078b617ee8bbd ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh")" = ba1f6d3d973d21471a8025997cdf8b09297201a792ef21637a8868112d569b81 ] || [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh")" = cd984ffcdfed4b213f9650f2064b1b4ea81ebd477c58a6a45ca0f87097826675 ]; } || stop UNIFIED_PAYLOAD_MISMATCH
[ -f "$root/usr/local/lib/nxl-full040-r11-portrait6/collect-resume.sh" ] && [ ! -L "$root/usr/local/lib/nxl-full040-r11-portrait6/collect-resume.sh" ] && [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/collect-resume.sh")" = d583643de3aac743079c196792488fc49d56ec954ee11439efa2b049b8ddcdcc ] || stop UNIFIED_PAYLOAD_MISMATCH
[ -f "$root/usr/local/lib/nxl-full040-r11-portrait6/fileops.arm" ] && [ ! -L "$root/usr/local/lib/nxl-full040-r11-portrait6/fileops.arm" ] && [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/fileops.arm")" = c5ab4fad18a3908f2c90058665b158c925267d88dd9c2e01c349fa9b149d759d ] || stop UNIFIED_PAYLOAD_MISMATCH
[ -f "$root/usr/local/lib/nxl-full040-r11-portrait6/nxl-eye-af.so" ] && [ ! -L "$root/usr/local/lib/nxl-full040-r11-portrait6/nxl-eye-af.so" ] && [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/nxl-eye-af.so")" = 5a37001f6d070dce420687e0b996ab569ceaab650d6b48770f591962e18e17f7 ] || stop UNIFIED_PAYLOAD_MISMATCH
[ -f "$root/usr/local/lib/nxl-full040/launch.sh" ] && [ ! -L "$root/usr/local/lib/nxl-full040/launch.sh" ] && [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040/launch.sh")" = cbe68878543314a755dfb4a17d03f101ccfa0d6ab8435d46c8f7233ed0e77056 ] || stop UNIFIED_PAYLOAD_MISMATCH
[ -f "$root/usr/local/lib/nxl-full040/wake.sh" ] && [ ! -L "$root/usr/local/lib/nxl-full040/wake.sh" ] && [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040/wake.sh")" = e3b61176bd7a40e2e14021927059204c801ffaf32d51d11e8c6fec35d2f460e4 ] || stop UNIFIED_PAYLOAD_MISMATCH
[ -f "$root/etc/systemd/system/nxl-full040-resume.service" ] && [ ! -L "$root/etc/systemd/system/nxl-full040-resume.service" ] && [ "$("$ops" sha256 "$root/etc/systemd/system/nxl-full040-resume.service")" = 45213f954453e2df68ae8144eaa8ec26390b62a954b2c5c1e3512f5ef7453e9f ] || stop UNIFIED_PAYLOAD_MISMATCH
origin=$root/usr/local/lib/nxl-full040-r11-portrait6/capture-origin
[ -f "$origin" ] && [ ! -L "$origin" ] || stop CAPTURE_ORIGIN_MISSING
{ IFS= read -r old_boot && IFS= read -r policy && IFS= read -r report; } < "$origin" || stop CAPTURE_ORIGIN_MISSING
[ -n "$old_boot" ] && [ "$old_boot" != "$boot" ] && [ "$policy" = EYE ] || stop CAPTURE_ORIGIN_INVALID
suffix=${report#FAST_START_EYE_AF_ROOTLIB_}
case "$suffix" in "$report"|''|*[!0-9_]*) stop CAPTURE_ORIGIN_INVALID;; esac
printf 'interface=full040-repair-1\norigin_boot_id=%s\ncapture_report=%s\neye_build=nxl-full040-r11-portrait6\n' "$old_boot" "$report"
printf 'decision=PASS\nreason=CAPTURE_MANAGER_REFERENCES_INSTALLED_WAKE\n'
