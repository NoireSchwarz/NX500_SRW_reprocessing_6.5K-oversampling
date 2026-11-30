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
[ -f "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh" ] && [ ! -L "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh" ] && [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/full-menu.sh")" = d63b7d7520d96084e5a3496a91b67a3e0daf21e3fb83e090012a929a856677ef ] || stop UNIFIED_PAYLOAD_MISMATCH
[ -f "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh" ] && [ ! -L "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh" ] && [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/wake.sh")" = 8536c04c4e5ff26fef29d0e95cf41719f400eeea631a70b29361fc43fbfdf16f ] || stop UNIFIED_PAYLOAD_MISMATCH
[ -f "$root/usr/local/lib/nxl-full040-r11-portrait6/fileops.arm" ] && [ ! -L "$root/usr/local/lib/nxl-full040-r11-portrait6/fileops.arm" ] && [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/fileops.arm")" = c5ab4fad18a3908f2c90058665b158c925267d88dd9c2e01c349fa9b149d759d ] || stop UNIFIED_PAYLOAD_MISMATCH
[ -f "$root/usr/local/lib/nxl-full040-r11-portrait6/nxl-eye-af.so" ] && [ ! -L "$root/usr/local/lib/nxl-full040-r11-portrait6/nxl-eye-af.so" ] && [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/nxl-eye-af.so")" = f26a2621b6e535f3040e9a535a8334f0e6d46dbe7ffdc5162bf41b0816fdb309 ] || stop UNIFIED_PAYLOAD_MISMATCH
[ -f "$root/usr/local/lib/nxl-full040/launch.sh" ] && [ ! -L "$root/usr/local/lib/nxl-full040/launch.sh" ] && [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040/launch.sh")" = cbe68878543314a755dfb4a17d03f101ccfa0d6ab8435d46c8f7233ed0e77056 ] || stop UNIFIED_PAYLOAD_MISMATCH
[ -f "$root/usr/local/lib/nxl-full040/wake.sh" ] && [ ! -L "$root/usr/local/lib/nxl-full040/wake.sh" ] && [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040/wake.sh")" = e3b61176bd7a40e2e14021927059204c801ffaf32d51d11e8c6fec35d2f460e4 ] || stop UNIFIED_PAYLOAD_MISMATCH
[ -f "$root/etc/systemd/system/nxl-full040-resume.service" ] && [ ! -L "$root/etc/systemd/system/nxl-full040-resume.service" ] && [ "$("$ops" sha256 "$root/etc/systemd/system/nxl-full040-resume.service")" = 45213f954453e2df68ae8144eaa8ec26390b62a954b2c5c1e3512f5ef7453e9f ] || stop UNIFIED_PAYLOAD_MISMATCH
[ -f "$root/usr/local/lib/nxl-full040-r11-portrait6/af-normal/start.sh" ] && [ ! -L "$root/usr/local/lib/nxl-full040-r11-portrait6/af-normal/start.sh" ] && [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/af-normal/start.sh")" = 9c88cec2b62f4ab97ef85867b7b245da25b022a3780534eebdf2004c5b261eef ] || stop UNIFIED_PAYLOAD_MISMATCH
[ -f "$root/usr/local/lib/nxl-full040-r11-portrait6/af-normal/runtime.arm" ] && [ ! -L "$root/usr/local/lib/nxl-full040-r11-portrait6/af-normal/runtime.arm" ] && [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/af-normal/runtime.arm")" = cd10210ae132d7445d1d9e946d26dda47b04e3399a07f9e648e7e454f8b76767 ] || stop UNIFIED_PAYLOAD_MISMATCH
[ -f "$root/usr/local/lib/nxl-full040-r11-portrait6/af-normal/transport.arm" ] && [ ! -L "$root/usr/local/lib/nxl-full040-r11-portrait6/af-normal/transport.arm" ] && [ "$("$ops" sha256 "$root/usr/local/lib/nxl-full040-r11-portrait6/af-normal/transport.arm")" = a05f91a47a8f119ebcb8ec15588c29a016484e1aa03e4f3d5824b971561352e4 ] || stop UNIFIED_PAYLOAD_MISMATCH
origin=$root/usr/local/lib/nxl-full040-r11-portrait6/capture-origin
[ -f "$origin" ] && [ ! -L "$origin" ] || stop CAPTURE_ORIGIN_MISSING
{ IFS= read -r old_boot && IFS= read -r policy && IFS= read -r report; } < "$origin" || stop CAPTURE_ORIGIN_MISSING
[ -n "$old_boot" ] && [ "$old_boot" != "$boot" ] && [ "$policy" = EYE ] || stop CAPTURE_ORIGIN_INVALID
suffix=${report#FAST_START_EYE_AF_ROOTLIB_}
case "$suffix" in "$report"|''|*[!0-9_]*) stop CAPTURE_ORIGIN_INVALID;; esac
printf 'interface=full040-repair-1\norigin_boot_id=%s\ncapture_report=%s\neye_build=nxl-full040-r11-portrait6\n' "$old_boot" "$report"
printf 'decision=PASS\nreason=CAPTURE_MANAGER_REFERENCES_INSTALLED_WAKE\n'
