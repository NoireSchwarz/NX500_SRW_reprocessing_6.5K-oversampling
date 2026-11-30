#!/bin/sh
# Called by the already-installed eye wake service after the OEM resume.
set -u
task_root=
mod=$task_root/opt/usr/nx-lut-lite
state=$task_root/opt/usr/nxl-full040-r11-portrait6
ops=$state/fileops.arm
pin() {
    [ -f "$1" ] && [ ! -L "$1" ] && [ "$("$ops" sha256 "$1")" = "$2" ]
}

menu_ready() {
    IFS= read -r pid < "$task_root/tmp/nx-lut-lite/listener.ready" || return 1
    case "$pid" in ''|*[!0-9]*|0) return 1;; esac
    [ "$(readlink "$task_root/proc/$pid/exe")" = /opt/usr/nx-lut-lite/bin/nxl-keys ]
}

# The current listener readiness is kept in the installed state.
record() {
    (umask 077; printf 'bundle=0.4.0\nresult=%s\n' "$1" > "$state/menu-status.new.$$") &&
        mv "$state/menu-status.new.$$" "$state/menu-status" || return 1

}

[ -f "$task_root/tmp/.hib_post" ] && [ ! -e "$task_root/opt/etc/.hib_capturing" ] &&
    [ "$(cat "$task_root/sys/class/extcon/USB/state")" = 0 ] || exit 0
case "$(cat "$task_root/sys/power/bootmode")" in 2|3) ;; *) exit 0;; esac
awk 'NR==1 {ok=($1=="Filename")} $1=="/dev/mmcblk0p9" {busy=1} END {exit !(ok && !busy)}' "$task_root/proc/swaps" || exit 0
pin "$mod/state/module.manifest" 6c931951d95689d9024af6595c5c879fd1774d16a7329136dd1de53c142e6ddd &&
pin "$mod/bin/nxl-menu" ab9679edff0e26be1f6f73e9d237b91fc1423fc87eae0c884b13181475ea0f22 &&
pin "$mod/bin/nxl-keys" c75d427d825ce5334006a88570efba34cfce9cc759b0863ba2b5d0c3c2c74a90 &&
pin "$mod/wifi.sh" c812455623cac5ac5aa38b380b6a05492daa2623865f04be9863c1d236aa006b &&
    pin "$mod/bt-start.sh" a0ee502e8d4c195cb3664a27c68e655d3e3814a3489f74fea0684e6a4db296b5 ||
    { record MODULE_IDENTITY_FAILED; exit 1; }
if [ -e "$mod/state/disabled" ]; then record MODULE_DISABLED; exit 0; fi
if [ -r "$task_root/tmp/nx-lut-lite/listener.ready" ] && menu_ready; then
    record LISTENER_INPUTS_OPEN; exit $?
fi
/bin/sh "$mod/bt-start.sh" </dev/null || { record LISTENER_START_FAILED; exit 1; }
menu_ready || { record LISTENER_UNCONFIRMED; exit 1; }
record LISTENER_INPUTS_OPEN
