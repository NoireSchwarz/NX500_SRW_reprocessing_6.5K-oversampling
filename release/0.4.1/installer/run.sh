#!/bin/sh
# Runs in a separate, volatile oneshot service. All observations are passive.
set -u
umask 077
PATH=/usr/bin:/bin:/usr/sbin:/sbin
LC_ALL=C
export PATH LC_ALL
unset LD_BIND_NOW LD_PRELOAD LD_LIBRARY_PATH
task_root=
process_table=/proc
sd=$task_root/mnt/mmc
pkg=$sd/NXDEMO51/rvf-release-0.4.1
ops=$pkg/fileops.arm
reply=$pkg/reply
unit=nxl-rvf-remote.service
ctl=$task_root/usr/bin/systemctl
config=$task_root/run/systemd/system/$unit
scratch=$task_root/tmp/nxl-rvf-remote-$$
receipts_ready=0
factory_released=0

regular() { [ -f "$1" ] && [ ! -L "$1" ]; }
pin() { regular "$1" && [ "$("$ops" sha256 "$1")" = "$2" ]; }
number() { case "$1" in ''|0|*[!0-9]*) return 1;; esac; }
process_start() { awk '{sub(/^.*\) /, ""); if ($1!="Z" && NF>=20) print $20}' "$process_table/$1/stat" 2>/dev/null; }

card_ready() {
    gate=USB_NOT_DETACHED
    [ "$(cat "$task_root/sys/class/extcon/USB/state" 2>/dev/null)" = 0 ] || return 1
    gate=SD_NOT_WRITABLE
    awk '$1=="/dev/mmcblk1p1" && ($2=="/mnt/mmc" || $2=="/opt/storage/sdcard") &&
         $4 ~ /(^|,)rw(,|$)/ {ready=1} END {exit !ready}' "$task_root/proc/mounts"
}

process_named() {
    proc_seen=0
    for proc_status in "$process_table"/[0-9]*/status; do
        [ -r "$proc_status" ] || continue
        if read -r proc_field proc_name proc_more < "$proc_status" 2>/dev/null && [ "$proc_field" = Name: ]; then
            proc_seen=1
            [ "$proc_name" != "$1" ] || return 0
        fi
    done
    [ "$proc_seen" = 1 ] && return 1
    return 2
}

# Checks for active operations which must never be disturbed by the test.
write_idle() {
    gate=SNAPSHOT_CAPTURE_ACTIVE
    [ ! -e "$task_root/opt/etc/.hib_capturing" ] && [ ! -e "$task_root/run/nxl-full040-rebuild.lock" ] || return 1
    if process_named fw_upgrade; then
        gate=FIRMWARE_UPDATE_ACTIVE
        return 1
    fi
    # Check for at least one readable process before acting on the absence of an updater.
    gate=PROCESS_TABLE_UNAVAILABLE
    [ "$proc_seen" = 1 ]
}

note() { printf '%s\n' "$1" > "$scratch/status.txt"; }
uptime_now() { awk 'NR==1 {print $1}' "$task_root/proc/uptime" 2>/dev/null; }

trace() {
    timestamp=$(uptime_now)
    printf '%s\t%s\n' "${timestamp:-unknown}" "$1" >> "$scratch/handoff.tsv"
}
camera_pid() {
    process_named di-camera-app || return 1
    parent=${proc_status%/status}
    [ "$(readlink "$parent/exe" 2>/dev/null)" = /usr/apps/com.samsung.di-camera-app/bin/di-camera-app ] || return 1
    printf '%s\n' "${parent##*/}"
}
safe_preview() {
    card_ready && write_idle || return 1
    gate=FACTORY_STILL_ACTIVE
    [ "$(process_start "$factory")" != "$birth" ] || return 1
    if process_named dfmsd; then return 1; fi
    gate=PROCESS_TABLE_UNAVAILABLE
    [ "$proc_seen" = 1 ] || return 1
    if [ "$factory_released" = 0 ]; then
        trace FACTORY_EXIT_CONFIRMED || return 1
        factory_released=1
    fi

    gate=HIB_POST_NOT_READY
    regular "$task_root/tmp/.hib_post" || return 1
    mode=$(cat "$task_root/sys/power/bootmode" 2>/dev/null)
    gate=BOOT_MODE_NOT_READY
    case "$mode" in 2|3) ;; *) return 1;; esac
    gate=$(awk 'NR==1 {ok=($1=="Filename")} $1=="/dev/mmcblk0p9" {busy=1}
        END {if (!ok) print "SWAP_STATE_UNAVAILABLE"; else if (busy) print "HIBERNATION_SWAP_ACTIVE"; else print "READY"}' \
        "$task_root/proc/swaps" 2>/dev/null) || { gate=SWAP_STATE_UNAVAILABLE; return 1; }
    [ "$gate" = READY ] || return 1
    gate=CAMERA_PROCESS_NOT_READY
    camera_pid >/dev/null
}
save() {
    name=$1
    card_ready && regular "$scratch/$name" && [ ! -e "$reply/$name" ] && [ ! -L "$reply/$name" ] &&
    [ ! -e "$reply/.$name" ] && [ ! -L "$reply/.$name" ] &&
    cp "$scratch/$name" "$reply/.$name" && "$ops" same "$scratch/$name" "$reply/.$name" &&
    card_ready && mv "$reply/.$name" "$reply/$name" && "$ops" same "$scratch/$name" "$reply/$name"
}
cleanup() {
    receipt_error=0
    if [ "$receipts_ready" = 1 ]; then
        save handoff.tsv && save status.txt && sync || receipt_error=1
    fi
    if [ "$receipt_error" = 0 ]; then
        if [ -d "$scratch/before" ] && [ ! -L "$scratch/before" ]; then
            rm -f "$scratch/before/"*
            rmdir "$scratch/before" 2>/dev/null || :
        fi
        rm -f "$scratch/"*.tsv "$scratch/"*.raw "$scratch/"*.err "$scratch/"*.txt
        rmdir "$scratch" 2>/dev/null || :
    fi
    if regular "$config" && "$ctl" --system show "$unit" -p MainPID | grep -Fxq "MainPID=$$"; then
        rm -f "$config"
        "$ctl" --system daemon-reload >/dev/null 2>&1 || :
    fi
    return "$receipt_error"
}

[ "$#" = 2 ] && number "$1" && number "$2" || exit 24
factory=$1
birth=$2
card_ready && [ -d "$reply/consumed" ] && [ ! -L "$reply" ] || exit 25
pin "$ops" c5ab4fad18a3908f2c90058665b158c925267d88dd9c2e01c349fa9b149d759d && pin "$ctl" 5ea6197e2d22f87cbf74f34eef289f7cabcfe0b96db92dcb45636ccefaa06d9f && "$ops" version "$task_root/etc/version.info" || exit 26
"$ctl" --system show "$unit" -p MainPID | grep -Fxq "MainPID=$$" || exit 26
mkdir "$scratch" || exit 27
trap 'rc=$?; trap - EXIT; cleanup || rc=47; exit "$rc"' EXIT
trap 'exit 60' HUP INT TERM
(set -C; printf 'uptime_seconds\tstage\n' > "$scratch/handoff.tsv") || exit 26
trace "WORKER_STARTED factory=$factory birth=$birth" || exit 25
note WAITING_FOR_NORMAL_PREVIEW || exit 25
waited=0
last_reason=
until safe_preview; do
    reason=$gate
    card_ready || exit 25
    if [ "$reason" != "$last_reason" ]; then trace "WAITING $reason" || exit 25; fi
    last_reason=$reason
    [ "$waited" -lt 30 ] || { note "PREVIEW_NOT_READY $reason"; sync; exit 28; }
    sleep 1
    waited=$((waited+1))
done
trace PREVIEW_READY || exit 25
receipts_ready=1
initial_camera=$(camera_pid) || exit 28
initial_start=$(process_start "$initial_camera")
number "$initial_start" || exit 28
for p in idle.arm; do
    regular "$pkg/$p" || { note PAYLOAD_MISSING; exit 29; }
done

same_camera() {
    card_ready && write_idle && [ "$(process_start "$initial_camera")" = "$initial_start" ] &&
    [ "$(readlink "$process_table/$initial_camera/exe" 2>/dev/null)" = /usr/apps/com.samsung.di-camera-app/bin/di-camera-app ]
}

camera=$task_root/usr/apps/com.samsung.di-camera-app/bin/di-camera-app
if ! pin "$camera" 55dcc78143724435a2e38b9e0d809960bd728668634bbcf7532ce137f882eb04; then note CAMERA_BINARY_MISMATCH; exit 29; fi
ecore=$(readlink -f "$task_root/usr/lib/libecore.so.1")
if ! pin "$ecore" 4ec34909b45cd70cdf0e26415d3827b9bc0d3fe397755902f2d604db91bdb858; then note TIMER_LIBRARY_MISMATCH; exit 29; fi
note READING_TIMERS || exit 45
code=0
"$pkg/idle.arm" snapshot "$initial_camera" "$initial_start" > "$scratch/baseline.tsv" || code=$?
if [ "$code" != 0 ]; then note "TIMER_READ_FAILED $code"; exit 46; fi

prefman=$task_root/usr/bin/prefman

pref_value() {
    text=$("$prefman" get 0 "$1" l) || return 1
    printf '%s\n' "$text" | awk '$1=="value" && $2=="=" && $3~/^[0-9]+$/ {value=$3; n++} END {if(n!=1) exit 1; print value}'
}

pref_set() {
    same_camera && "$prefman" set 0 "$1" l "$2" && [ "$(pref_value "$1")" = "$2" ]
}

repair_preferences() {
    userspec=$(readlink -f "$task_root/usr/lib/libuser-spec.so")
    if ! pin "$prefman" b9c730df7890fb8c4cbb968e1990b510d7e861365992dd1c821ddd57a9dfca16 || ! pin "$userspec" 2d04ab487cc9980cb87e513b25ff09011839203756d28857eedfd50a9cc730ec; then
        echo action=PREFERENCE_BINARY_MISMATCH; return
    fi
    list=$("$prefman" info 0) || { echo action=PREFERENCE_LAYOUT_UNAVAILABLE; return; }
    if ! printf '%s\n' "$list" | awk '
        $1=="0x0000022c" && $2=="0004" && $3=="APPPREF_DISPLAY_SAVE" {a=1}
        $1=="0x00000230" && $2=="0004" && $3=="APPPREF_POWER_SAVE" {b=1}
        $1=="0x0000c2d1" && $2=="0004" && $3=="APPPREF_B_DISABLE_DISPLAY_SAVE" {c=1}
        $1=="0x0000c2d5" && $2=="0004" && $3=="APPPREF_B_DISABLE_POWER_SAVE" {d=1}
        END {exit !(a && b && c && d)}'; then
        echo action=PREFERENCE_LAYOUT_MISMATCH; return
    fi
    display_time=$(pref_value 0x22c) && power_time=$(pref_value 0x230) &&
        display_disabled=$(pref_value 0xc2d1) && power_disabled=$(pref_value 0xc2d5) ||
        { echo action=PREFERENCE_READ_FAILED; return; }
    printf 'display_time=%s\npower_time=%s\ndisplay_disabled=%s\npower_disabled=%s\n' \
        "$display_time" "$power_time" "$display_disabled" "$power_disabled"
    # Factory mode can leave the two independent development settings disabled.
    # Factory mode sets both bits. A restored timer can still be armed until
    # the next input re-applies the settings, so do not require both to be absent.
    case "$display_disabled:$power_disabled" in
        0:0) echo action=NONE_FLAGS_ALREADY_CLEAR; return;;
        1:0|0:1|1:1) ;;
        *) echo action=UNRECOGNIZED_FLAGS; return;;
    esac
    if ! grep -Fxq NORMAL_IDLE_TIMER_STATE "$scratch/baseline.tsv" || ! same_camera; then
        echo action=LIVE_STATE_MISMATCH; return
    fi
    (
        printf 'display_disabled=%s\npower_disabled=%s\n' "$display_disabled" "$power_disabled"
        printf 'display_time=%s\npower_time=%s\n' "$display_time" "$power_time"
    ) > "$scratch/original-prefs.txt"
    if ! save original-prefs.txt; then echo action=ORIGINAL_VALUES_NOT_SAVED; return; fi
    echo action=RESTORE_NATIVE_IDLE_PREFERENCES
    if { [ "$display_disabled" = 0 ] || pref_set 0xc2d1 0; } &&
       { [ "$power_disabled" = 0 ] || pref_set 0xc2d5 0; } &&
       [ "$(pref_value 0x22c)" = "$display_time" ] && [ "$(pref_value 0x230)" = "$power_time" ] && same_camera &&
       "$prefman" save 0; then
        display_after=$(pref_value 0xc2d1) && power_after=$(pref_value 0xc2d5) ||
            { echo result=SAVED_READBACK_UNAVAILABLE; return; }
        printf 'display_disabled_after=%s\npower_disabled_after=%s\n' "$display_after" "$power_after"
        if [ "$display_after:$power_after" = 0:0 ]; then echo result=RESTORED; else echo result=SAVED_READBACK_MISMATCH; fi
    else
        echo result=REPAIR_FAILED
        [ "$display_disabled" = 0 ] || pref_set 0xc2d1 "$display_disabled" || echo DISPLAY_RESTORE_FAILED
        [ "$power_disabled" = 0 ] || pref_set 0xc2d5 "$power_disabled" || echo POWER_RESTORE_FAILED
    fi
}
repair_preferences > "$scratch/repair.txt" 2>&1
save repair.txt || exit 45
# The original factory handoff has exited. The idle repair above only
# restores the two factory flags and leaves the selected times intact.
fail() { note "$1" || :; sync; exit 1; }
grep -Eq '^(result=RESTORED|action=NONE_FLAGS_ALREADY_CLEAR)$' "$scratch/repair.txt" ||
    fail IDLE_PREFERENCES_UNCONFIRMED
display_time=$(sed -n 's/^display_time=//p' "$scratch/repair.txt")
power_time=$(sed -n 's/^power_time=//p' "$scratch/repair.txt")
preferences_ok() {
    [ "$(pref_value 0x22c)" = "$display_time" ] &&
    [ "$(pref_value 0x230)" = "$power_time" ] &&
    [ "$(pref_value 0xc2d1)" = 0 ] && [ "$(pref_value 0xc2d5)" = 0 ]
}
preferences_ok || fail IDLE_PREFERENCES_CHANGED

module=opt/usr/nx-lut-lite
profile=usr/local/lib/nxl-full040-r11-portrait6
selector=usr/local/lib/nxl-full040
state=$task_root/opt/usr/nxl-full040-r11-portrait6
input_lock=$task_root/tmp/nx-lut-lite/menu.lock
flock_bin=$task_root/usr/bin/flock
absent() { [ ! -e "$1" ] && [ ! -L "$1" ]; }
directory() { [ -d "$1" ] && [ ! -L "$1" ]; }
profile_label=portrait6
activation=$task_root/$profile/full-menu.sh
manifest=$task_root/$module/state/module.manifest
manifest_sha=$("$ops" sha256 "$manifest")
case "$manifest_sha" in
    a9c5391ec02b77943a494f68d929ec6fbfe8b5d51ac36fe648ca5f49f1e606c3|6c931951d95689d9024af6595c5c879fd1774d16a7329136dd1de53c142e6ddd)
        absent "$task_root/$selector/wake.sh" &&
        absent "$task_root/etc/systemd/system/nxl-full040-resume.service" &&
        absent "$task_root/usr/lib/systemd/system/nxl-full040-resume.service" ||
            fail R11_SNAPSHOT_REQUIRES_MATCHING_UPDATE
        profile_label=lite
        activation=$pkg/activate-lite.sh
        pin "$activation" fb4e17193f9075b9a506b823a88c12a1f41d95f41fa0f65af93e69efcc5868b7 || fail LITE_ACTIVATION_MISMATCH
        ;;
esac
if [ "$profile_label" = portrait6 ]; then
for path in "$module" "$module/bin" "$module/state" "$module/data" "$module/wireless" "$module/wireless/web" "$profile" "$selector" \
    opt/usr/nxl-full040-r11-portrait6 tmp/nx-lut-lite; do
    directory "$task_root/$path" || fail INSTALLED_LAYOUT_UNAVAILABLE
done
boot=$(cat "$task_root/proc/sys/kernel/random/boot_id")
regular "$state/launch-claim" && grep -Fqx "boot_id=$boot" "$state/launch-claim" &&
    grep -Fqx "camera_pid=$initial_camera" "$state/launch-claim" ||
    fail PORTRAIT6_NOT_RUNNING
pin "$task_root/$profile/nxl-eye-af.so" 5a37001f6d070dce420687e0b996ab569ceaab650d6b48770f591962e18e17f7 &&
    pin "$task_root/$selector/wake.sh" e3b61176bd7a40e2e14021927059204c801ffaf32d51d11e8c6fec35d2f460e4 &&
    pin "$task_root/$module/process.sh" cf0f12a1b5eba46ae9ec46c2d3b98ff16aed93582d29d378e157ea5d32589867 &&
    pin "$task_root/$module/bt-start.sh" a0ee502e8d4c195cb3664a27c68e655d3e3814a3489f74fea0684e6a4db296b5 &&
    pin "$task_root/$module/start.sh" 576e3b02310d5628abacbf5f96918ea4303d2965d2aab4a99412aa3932f4d204 &&
    { pin "$task_root/$module/bin/nxl-wifi-server" 45c36a9b2345e535685fa1efbf30e1df992dc1e0902131a1a79a27b9318d9c5c ||
      pin "$task_root/$module/bin/nxl-wifi-server" 206fea60988b9cafe2c71bf5ae2d48022c24726f2ec97ab02df442da5b514a6b; } ||
    fail PORTRAIT6_BASE_MISMATCH

else
    for path in "$module" "$module/bin" "$module/state" "$module/data" "$module/wireless" "$module/wireless/web"; do
        directory "$task_root/$path" || fail INSTALLED_LAYOUT_UNAVAILABLE
    done
    pin "$task_root/$module/process.sh" cf0f12a1b5eba46ae9ec46c2d3b98ff16aed93582d29d378e157ea5d32589867 &&
    pin "$task_root/$module/start.sh" 576e3b02310d5628abacbf5f96918ea4303d2965d2aab4a99412aa3932f4d204 &&
    pin "$task_root/$module/bt-start.sh" a0ee502e8d4c195cb3664a27c68e655d3e3814a3489f74fea0684e6a4db296b5 &&
    pin "$task_root/$module/bin/nxl-fileops" c5ab4fad18a3908f2c90058665b158c925267d88dd9c2e01c349fa9b149d759d ||
        fail LITE_BASE_MISMATCH
    directory "$task_root/tmp/nx-lut-lite" ||
        (absent "$task_root/tmp/nx-lut-lite" && mkdir "$task_root/tmp/nx-lut-lite") ||
        fail LITE_RUNTIME_UNAVAILABLE
fi

case "$manifest_sha" in
    a9c5391ec02b77943a494f68d929ec6fbfe8b5d51ac36fe648ca5f49f1e606c3|6c931951d95689d9024af6595c5c879fd1774d16a7329136dd1de53c142e6ddd) plan=$pkg/update-lite.tsv; plan_sha=8f32e8770a4485f03779098377a8b86aaa448cc344b4798483a248a28c576381 ;;

    a4c3cb6c349bfd640b13ec0da48afe055d3f68383f3578f58ed1ca99f1814d6f|6c931951d95689d9024af6595c5c879fd1774d16a7329136dd1de53c142e6ddd) plan=$pkg/update-public.tsv; plan_sha=2a040e8a3c4e2bf9f2e37762ea80d0be284d62c63cee893186a91bfcce28f21d ;;
    0af2a12ec779fd92fb2b531575069b3e54bd0c7893749f75e3228502baec798d|ea274846b2be93ffc960a125c85b3b768f1bad6c2db4860d2a0c906de89f17ee) plan=$pkg/update-full.tsv; plan_sha=63807a0a43e988843feec20e9f0f68a3e0bb1d01508a16d75d60318f3664c39b ;;
    *) fail LITE_MANIFEST_MISMATCH ;;
esac
pin "$plan" "$plan_sha" || fail UPDATE_PLAN_MISMATCH

pin "$flock_bin" dbf2c45194ce4d6a66978022db379dbe490b70ed82877f21c32bd32474735322 && { absent "$input_lock" || regular "$input_lock"; } ||
    fail INPUT_LOCK_UNAVAILABLE
exec 8>>"$input_lock"
lock_wait=0
until "$flock_bin" -n -x 8; do
    same_camera || fail MENU_WAIT_CAMERA_STATE_CHANGED
    if [ "$lock_wait" = 0 ]; then
        trace WAITING_FOR_MENU_LOCK && note WAITING_FOR_MENU_LOCK || exit 45
    fi
    [ "$lock_wait" -lt 25 ] || fail MENU_BUSY_TIMEOUT
    sleep 1
    lock_wait=$((lock_wait+1))
done
trace MENU_LOCK_ACQUIRED || exit 45
if process_named nxl-wifi-server || process_named nxl-wifi-radio || process_named nxl-capture; then
    fail LITE_WORKFLOW_ACTIVE
fi

note VERIFYING_UPDATE_FILES || exit 45
mkdir "$scratch/before" "$reply/before" || fail BACKUP_PATH_CONFLICT
while read -r leaf dest before after; do
    target=$task_root/$dest
    pin "$pkg/$leaf" "$after" &&
        { pin "$target" "$after" || pin "$target" "$before"; } ||
        fail "FILE_IDENTITY_MISMATCH $leaf"
    cp "$target" "$scratch/before/$leaf" && "$ops" same "$target" "$scratch/before/$leaf" &&
        cp "$scratch/before/$leaf" "$reply/before/$leaf" &&
        "$ops" same "$scratch/before/$leaf" "$reply/before/$leaf" || fail BACKUP_READBACK_FAILED
done < "$plan"
cp "$plan" "$reply/update.tsv" && "$ops" same "$plan" "$reply/update.tsv" || fail PLAN_READBACK_FAILED
trace BACKUPS_VERIFIED && note BACKUPS_VERIFIED || exit 45
same_camera || fail PRECOMMIT_CAMERA_STATE_CHANGED

remounted=0
committed=0
: > "$scratch/changed.txt"
mount_bin=$task_root/bin/mount

# Use the effective root mount as the portrait6 installer does. A rootfs
# entry can precede the real mount, and its mode is a comma option.
root_access() {
    awk '$2=="/" {
        n=split($4,a,",")
        for(i=1;i<=n;i++) if(a[i]=="ro" || a[i]=="rw") mode=a[i]
    } END {print mode}' "$task_root/proc/mounts"
}

root_remount() {
    wanted_mode=$1
    if "$mount_bin" -o "remount,$wanted_mode" / && [ "$(root_access)" = "$wanted_mode" ]; then
        return 0
    fi
    # Some toybox mounts return success without applying the single-argument
    # form. Retry the observed stock ext4 root by its source and mount point.
    root_source=$(awk '$2=="/" && $3=="ext4" {source=$1} END {print source}' "$task_root/proc/mounts")
    case "$root_source" in /dev/*) ;; *) return 1;; esac
    "$mount_bin" -t ext4 -o "remount,$wanted_mode" "$root_source" / &&
        [ "$(root_access)" = "$wanted_mode" ]
}

finish_update() {
    rc=$?
    trap - EXIT
    trap '' HUP INT TERM
    if [ "$committed" = 0 ]; then
        restored=1
        if [ -s "$scratch/changed.txt" ]; then
            awk '{row[NR]=$0} END {for(i=NR;i>0;i--) print row[i]}' "$scratch/changed.txt" > "$scratch/reverse.txt"
            while read -r leaf dest; do
                target=$task_root/$dest
                saved=$scratch/before/$leaf
                tmp=$target.rvf-rollback.$$
                if ! { absent "$tmp" && cp -p "$target" "$tmp" && cat "$saved" > "$tmp" &&
                    "$ops" same "$saved" "$tmp" && mv -f "$tmp" "$target" && "$ops" same "$saved" "$target"; }; then
                    restored=0
                fi
            done < "$scratch/reverse.txt"
            if [ "$restored" = 1 ]; then trace UPDATE_ROLLED_BACK || :;
            else note UPDATE_ROLLBACK_UNCONFIRMED || :; rc=1; fi
        fi
        while read -r leaf dest before after; do
            tmp=$task_root/$dest.rvf-new.$$
            if regular "$tmp"; then rm -f "$tmp" || :; fi
        done < "$plan"
    fi
    sync
    if [ "$remounted" = 1 ]; then
        if root_remount ro; then
            trace ROOT_ACCESS_RESTORED || :
        else
            note ROOT_REPROTECT_UNCONFIRMED || :
            rc=1
        fi
    fi
    if [ "$rc" = 0 ] && [ "$committed" = 1 ]; then
        note RVF_EXIT_FILES_WRITTEN || rc=1
        if same_camera && (/bin/sh "$activation" --activation 8>&-) > "$scratch/runtime.txt" 2>&1 &&
            same_camera && grep -Fxq result=RVF_REMOTE_ACTIVE "$scratch/runtime.txt" && save runtime.txt; then
            note RVF_REMOTE_ACTIVE || rc=1
        else
            if regular "$state/menu-status"; then cat "$state/menu-status" >> "$scratch/runtime.txt"; fi
            save runtime.txt || :
            note RVF_EXIT_LISTENER_NOT_ACTIVE || :
            rc=1
        fi
        sync
    fi
    cleanup || rc=47
    exit "$rc"
}
trap finish_update EXIT

root_mode=$(root_access) || fail ROOT_MOUNT_STATE_UNKNOWN
trace "ROOT_ACCESS $root_mode" || exit 45
if [ "$root_mode" = ro ]; then
    # The 1.12 mount applet is a symlink to toybox. Validate the
    # executable, and keep the applet name when invoking it.
    mount_impl=$(readlink -f "$mount_bin") || fail MOUNT_BINARY_MISMATCH
    [ "$mount_impl" = "$task_root/bin/toybox" ] && pin "$mount_impl" 946695dc457df12bef30303a2ef558fc7a423841235690972b1faeed88a7dc0a ||
        fail MOUNT_BINARY_MISMATCH
    trace MOUNT_TARGET_VERIFIED || exit 45
    remounted=1
    root_remount rw || fail ROOT_REMOUNT_UNCONFIRMED
elif [ "$root_mode" != rw ]; then
    fail ROOT_MOUNT_STATE_UNKNOWN
fi

while read -r leaf dest before after; do
    target=$task_root/$dest
    tmp=$target.rvf-new.$$
    same_camera && pin "$pkg/$leaf" "$after" && absent "$tmp" &&
        "$ops" same "$scratch/before/$leaf" "$target" &&
        cp -p "$target" "$tmp" && cat "$pkg/$leaf" > "$tmp" && pin "$tmp" "$after" ||
        fail "UPDATE_STAGE_FAILED $leaf"
done < "$plan"

# Install the compatibility checks first, then the executables, then the
# actual manifest. Each path is replaced on its own original filesystem.
note COMMITTING_RVF_EXIT_UPDATE || exit 45
while read -r leaf dest before after; do
    target=$task_root/$dest
    if pin "$target" "$after"; then
        rm -f "$target.rvf-new.$$" || fail "UPDATE_STAGE_CLEANUP_FAILED $leaf"
        continue
    fi
    same_camera && "$ops" same "$scratch/before/$leaf" "$target" &&
        printf '%s %s\n' "$leaf" "$dest" >> "$scratch/changed.txt" &&
        mv -f "$target.rvf-new.$$" "$target" && pin "$target" "$after" ||
        fail "UPDATE_COMMIT_FAILED $leaf"
done < "$plan"
while read -r leaf dest before after; do
    pin "$task_root/$dest" "$after" || fail "FINAL_READBACK_FAILED $leaf"
done < "$plan"
same_camera && preferences_ok || fail FINAL_STATE_CHANGED
printf 'profile=%s\ndisplay_time=%s\npower_time=%s\nfactory_disable_flags=0:0\nactivation=separate_runtime_receipt\nversion=%s\nwifi_server_sha256=%s\n' \
    "$profile_label" "$display_time" "$power_time" "0.4.1" "206fea60988b9cafe2c71bf5ae2d48022c24726f2ec97ab02df442da5b514a6b" > "$scratch/installed.txt"
save installed.txt || fail INSTALL_RECEIPT_FAILED
sync
committed=1
exit 0
