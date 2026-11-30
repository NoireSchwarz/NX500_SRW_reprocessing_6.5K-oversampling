#!/bin/sh
# Run the wireless update after the factory entry that launched us has exited.
set -u
trap '' HUP
umask 077
PATH=/usr/bin:/bin:/usr/sbin:/sbin
LC_ALL=C
export PATH LC_ALL
unset LD_BIND_NOW LD_PRELOAD LD_LIBRARY_PATH
task_root=
process_table=/proc
sd=$task_root/mnt/mmc
pkg=$sd/NXDEMO51/rvf-release-0.4.1
reply=$pkg/reply
ops=$pkg/fileops.arm
ctl=$task_root/usr/bin/systemctl
unit=nxl-rvf-remote.service
config=$task_root/run/systemd/system/$unit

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

uptime_now() { awk 'NR==1 {print $1}' "$task_root/proc/uptime" 2>/dev/null; }

find_factory() {
    parent=$PPID
    for level in 1 2 3 4 5 6 7 8; do
        number "$parent" && [ "$parent" -gt 1 ] || return 1
        if [ "$(readlink "$process_table/$parent/exe" 2>/dev/null)" = /usr/bin/dfmsd ]; then
            factory=$parent
            birth=$(process_start "$factory")
            number "$birth"
            return $?
        fi
        parent=$(awk '$1=="PPid:" {print $2}' "$process_table/$parent/status" 2>/dev/null)
    done
    return 1
}

trace() {
    timestamp=$(uptime_now)
    printf '%s\t%s\n' "${timestamp:-unknown}" "$1" >&2
    card_ready && printf '%s\t%s\n' "${timestamp:-unknown}" "$1" >> "$entry_log"
}
stop() { trace "$2" || :; sync; exit "$1"; }
archived() {
    for trigger in info.tg nx_cs.adj install.sh; do
        [ ! -e "$sd/$trigger" ] && [ ! -L "$sd/$trigger" ] || return 1
    done
}

waited=0
until card_ready; do
    [ "$waited" -lt 8 ] || { printf 'RVF UPDATE %s\n' "$gate" >&2; exit 11; }
    sleep 1
    waited=$((waited+1))
done
[ -d "$pkg" ] && [ ! -L "$pkg" ] && [ -d "$pkg/entry" ] && [ ! -L "$pkg/entry" ] || exit 12
[ ! -L "$reply" ] && mkdir -p "$reply" || exit 12
boot=$(cat "$task_root/proc/sys/kernel/random/boot_id" 2>/dev/null)
case "$boot" in ''|*[!0-9a-fA-F-]*) boot=unknown;; esac
entry_log=$reply/entry-$boot-$$.tsv
(set -C; printf 'uptime_seconds\tstage\n' > "$entry_log") || exit 12
trace "ENTRY_STARTED boot_id=$boot" || exit 11
# An archived invocation can leave a receipt without replacing a completed installation.
[ ! -e "$reply/consumed" ] && [ ! -L "$reply/consumed" ] || { trace ENTRY_ALREADY_CONSUMED; exit 14; }
pin "$ops" c5ab4fad18a3908f2c90058665b158c925267d88dd9c2e01c349fa9b149d759d || stop 13 FILEOPS_IDENTITY_MISMATCH
"$ops" version "$task_root/etc/version.info" || stop 13 FIRMWARE_IDENTITY_MISMATCH
for name in info.tg nx_cs.adj install.sh; do
    regular "$sd/$name" && regular "$pkg/entry/$name" && "$ops" same "$sd/$name" "$pkg/entry/$name" || stop 14 "TRIGGER_MISMATCH $name"
done
find_factory || stop 20 FACTORY_OWNER_UNKNOWN
trace "FACTORY_OWNER pid=$factory start=$birth" || exit 11
if ! pin "$pkg/run.sh" 4992f5f7f0f839703836e2e721a48ee3dfba14473991c10885db82e1ab273b4c || ! pin "$pkg/idle.arm" 562715ca451d38484b632e99162a5e196d7ad4dbde0385c5e066db4bfd6b9507; then
    stop 18 PAYLOAD_MISMATCH
fi

waited=0
while ! write_idle; do
    reason=$gate
    [ "$waited" -ne 0 ] || trace "WAITING $reason" || exit 11
    [ "$waited" -lt 12 ] || stop 15 "$reason"
    card_ready || exit 11
    sleep 1
    waited=$((waited+1))
done
# The swap slot may still be active here. The update waits for it to be released.
trace CHECKS_PASSED || exit 11
card_ready && mkdir "$reply/consumed" || exit 16
for name in info.tg nx_cs.adj install.sh; do
    if ! card_ready || ! mv "$sd/$name" "$reply/consumed/$name"; then
        # Restore the exact entries moved in this attempt, publishing the trigger last.
        if card_ready; then
            for moved in install.sh nx_cs.adj info.tg; do
                if regular "$reply/consumed/$moved" && [ ! -e "$sd/$moved" ] && [ ! -L "$sd/$moved" ]; then
                    mv "$reply/consumed/$moved" "$sd/$moved" || break
                fi
            done
            rmdir "$reply/consumed" 2>/dev/null || :
        fi
        stop 17 "TRIGGER_ARCHIVE_FAILED $name"
    fi
done
archived || stop 17 TRIGGERS_STILL_PRESENT
trace TRIGGERS_ARCHIVED || exit 11

queue() {
    queue_error=MANAGER_UNAVAILABLE
    pin "$ctl" 5ea6197e2d22f87cbf74f34eef289f7cabcfe0b96db92dcb45636ccefaa06d9f && [ -S "$task_root/run/systemd/private" ] || return 1
    queue_error=HANDOFF_PATH_CONFLICT
    [ ! -L "$task_root/run/systemd/system" ] && mkdir -p "$task_root/run/systemd/system" &&
        [ ! -e "$config" ] && [ ! -L "$config" ] || return 1
    queue_error=HANDOFF_UNIT_WRITE_FAILED
    (set -C; printf '[Unit]\nDescription=NX500 RVF remote shooting update\nDefaultDependencies=no\n[Service]\nType=oneshot\nKillMode=process\nTimeoutSec=120\nExecStart=/bin/sh %s/run.sh %s %s\n' "$pkg" "$factory" "$birth" > "$config") || return 1
    queue_error=HANDOFF_QUEUE_FAILED
    if "$ctl" --system daemon-reload &&
       "$ctl" --system show "$unit" -p FragmentPath | grep -Fxq "FragmentPath=$config" &&
       "$ctl" --system --no-block start "$unit"; then return 0; fi
    if regular "$config"; then rm -f "$config"; fi
    "$ctl" --system daemon-reload || :
    return 1
}
queued=0
if queue; then
    trace HANDOFF_QUEUED || :
    queued=1
else
    trace "$queue_error" || :
fi

# Release only our own factory parent, including when the benchmark could not queue.
# The stock Eye AF wake service can then resume its existing startup path.
card_ready && write_idle && archived || stop 23 FACTORY_EXIT_GUARD_BLOCKED
if [ "$(process_start "$factory")" = "$birth" ]; then
    [ "$(readlink "$process_table/$factory/exe" 2>/dev/null)" = /usr/bin/dfmsd ] || stop 23 FACTORY_IDENTITY_CHANGED
    trace FACTORY_EXIT_REQUESTED || exit 11
    sync
    card_ready && write_idle && archived || stop 23 FACTORY_EXIT_GUARD_BLOCKED
    [ "$(process_start "$factory")" = "$birth" ] &&
        [ "$(readlink "$process_table/$factory/exe" 2>/dev/null)" = /usr/bin/dfmsd ] || stop 23 FACTORY_IDENTITY_CHANGED
    kill -TERM "$factory" || stop 23 FACTORY_EXIT_SIGNAL_FAILED
else
    trace FACTORY_OWNER_GONE || :
fi
[ "$queued" = 1 ]
