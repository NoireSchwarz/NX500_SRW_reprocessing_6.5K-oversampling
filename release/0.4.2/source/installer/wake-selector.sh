#!/bin/sh
# Select only the generation verified by the image writer or the restored process.
set -u
root=
rt=$root/usr/local/lib/nxl-full040-r11-portrait6
state=$root/opt/usr/nxl-full040-r11-portrait6
action=wake
regular() { [ -f "$1" ] && [ ! -L "$1" ]; }
boot=$(cat "$root/proc/sys/kernel/random/boot_id" 2>/dev/null)
if [ "$action" = launch ] && [ -n "$boot" ] && [ -n "${HIB:-}" ] && regular "$rt/capture-origin"; then
    report=$(sed -n '3p' "$rt/capture-origin")
    for proof in "$root"/run/nxl-full040-capture/image-header.*.txt; do
        if regular "$proof" && grep -Fqx "boot_id=$boot" "$proof" &&
            grep -Fqx "capture_report=$report" "$proof" &&
            grep -Fqx 'eye_build=nxl-full040-r11-portrait6' "$proof" && grep -Fqx 'decision=PASS' "$proof"; then
            exec /bin/sh "$rt/launch.sh" "$@"
        fi
    done
fi
if [ "$action" = wake ] && [ -n "$boot" ] && regular "$state/launch-claim" &&
    grep -Fqx "boot_id=$boot" "$state/launch-claim" &&
    grep -Fqx 'file=/usr/local/lib/nxl-full040-r11-portrait6/nxl-eye-af.so' "$state/launch-claim"; then
    fix=$root/usr/local/lib/nxl-af-power-042-warm
    ops=$fix/fileops.arm
    if [ ! -e "$root/tmp/.nxl-af-power-042-warm-install" ] && regular "$ops" &&
        [ "$("$ops" sha256 "$ops")" = c5ab4fad18a3908f2c90058665b158c925267d88dd9c2e01c349fa9b149d759d ] && regular "$fix/live.sha256" &&
        regular "$fix/wake.sha256" && regular "$fix/wake.sh" && regular "$rt/wake.sh" &&
        [ "$("$ops" sha256 "$rt/wake.sh")" = "$(cat "$fix/live.sha256")" ] &&
        [ "$("$ops" sha256 "$fix/wake.sh")" = "$(cat "$fix/wake.sha256")" ]; then
        exec /bin/sh "$fix/wake.sh" "$@"
    fi
    fix=$root/usr/local/lib/nxl-af-power-042
    ops=$fix/fileops.arm
    if [ ! -e "$root/tmp/.nxl-af-power-042-install" ] && regular "$ops" &&
        [ "$("$ops" sha256 "$ops")" = c5ab4fad18a3908f2c90058665b158c925267d88dd9c2e01c349fa9b149d759d ] && regular "$fix/live.sha256" &&
        regular "$fix/wake.sha256" && regular "$fix/wake.sh" && regular "$rt/wake.sh" &&
        [ "$("$ops" sha256 "$rt/wake.sh")" = "$(cat "$fix/live.sha256")" ] &&
        [ "$("$ops" sha256 "$fix/wake.sh")" = "$(cat "$fix/wake.sha256")" ]; then
        exec /bin/sh "$fix/wake.sh" "$@"
    fi
    fix=$root/usr/local/lib/nxl-af-power-05
    ops=$fix/fileops.arm
    if [ ! -e "$root/tmp/.nxl-af-power-05-install" ] && regular "$ops" &&
        [ "$("$ops" sha256 "$ops")" = c5ab4fad18a3908f2c90058665b158c925267d88dd9c2e01c349fa9b149d759d ] && regular "$fix/live.sha256" &&
        regular "$fix/wake.sha256" && regular "$fix/wake.sh" && regular "$rt/wake.sh" &&
        [ "$("$ops" sha256 "$rt/wake.sh")" = "$(cat "$fix/live.sha256")" ] &&
        [ "$("$ops" sha256 "$fix/wake.sh")" = "$(cat "$fix/wake.sha256")" ]; then
        exec /bin/sh "$fix/wake.sh" "$@"
    fi
    fix=$root/usr/local/lib/nxl-af-power-04
    ops=$fix/fileops.arm
    if [ ! -e "$root/tmp/.nxl-af-power-04-install" ] && regular "$ops" &&
        [ "$("$ops" sha256 "$ops")" = c5ab4fad18a3908f2c90058665b158c925267d88dd9c2e01c349fa9b149d759d ] && regular "$fix/live.sha256" &&
        regular "$fix/wake.sha256" && regular "$fix/wake.sh" && regular "$rt/wake.sh" &&
        [ "$("$ops" sha256 "$rt/wake.sh")" = "$(cat "$fix/live.sha256")" ] &&
        [ "$("$ops" sha256 "$fix/wake.sh")" = "$(cat "$fix/wake.sha256")" ]; then
        exec /bin/sh "$fix/wake.sh" "$@"
    fi
    fix=$root/usr/local/lib/nxl-af-power-03
    ops=$fix/fileops.arm
    if [ ! -e "$root/tmp/.nxl-af-power-03-install" ] && regular "$ops" &&
        [ "$("$ops" sha256 "$ops")" = c5ab4fad18a3908f2c90058665b158c925267d88dd9c2e01c349fa9b149d759d ] && regular "$fix/live.sha256" &&
        regular "$fix/wake.sha256" && regular "$fix/wake.sh" && regular "$rt/wake.sh" &&
        [ "$("$ops" sha256 "$rt/wake.sh")" = "$(cat "$fix/live.sha256")" ] &&
        [ "$("$ops" sha256 "$fix/wake.sh")" = "$(cat "$fix/wake.sha256")" ]; then
        exec /bin/sh "$fix/wake.sh" "$@"
    fi
    fix=$root/usr/local/lib/nxl-af-power-02
    ops=$fix/fileops.arm
    if [ ! -e "$root/tmp/.nxl-af-power-02-install" ] && regular "$ops" &&
        [ "$("$ops" sha256 "$ops")" = c5ab4fad18a3908f2c90058665b158c925267d88dd9c2e01c349fa9b149d759d ] && regular "$fix/live.sha256" &&
        regular "$fix/wake.sha256" && regular "$fix/wake.sh" && regular "$rt/wake.sh" &&
        [ "$("$ops" sha256 "$rt/wake.sh")" = "$(cat "$fix/live.sha256")" ] &&
        [ "$("$ops" sha256 "$fix/wake.sh")" = "$(cat "$fix/wake.sha256")" ]; then
        exec /bin/sh "$fix/wake.sh" "$@"
    fi
    exec /bin/sh "$rt/wake.sh" "$@"
fi
if regular "$rt/legacy-$action.sh"; then
    exec /bin/sh "$rt/legacy-$action.sh" "$@"
fi
if [ "$action" = launch ]; then
    unset HIB
    exec "$root/usr/apps/com.samsung.di-camera-app/bin/di-camera-app" "$@"
fi
exit 0
