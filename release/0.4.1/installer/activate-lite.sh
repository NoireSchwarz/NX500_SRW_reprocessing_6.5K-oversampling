#!/bin/sh
# Called by the already-installed eye wake service after the OEM resume.
set -u
task_root=
mod=$task_root/opt/usr/nx-lut-lite
state=$mod/state
ops=$mod/bin/nxl-fileops
pin() {
    [ -f "$1" ] && [ ! -L "$1" ] && [ "$("$ops" sha256 "$1")" = "$2" ]
}

run=/tmp/nx-lut-lite
proc_root=/proc
keys=$mod/bin/nxl-keys
menu=$mod/bin/nxl-menu

listener_pid() {
    [ -f "$run/listener.ready" ] && [ ! -L "$run/listener.ready" ] &&
        IFS= read -r pid < "$run/listener.ready" || return 1
    case "$pid" in ''|*[!0-9]*|0|1) return 1;; esac
}

listener_arguments() {
    tr '\000' '\n' < "$proc_root/$pid/cmdline" |
        awk -v keys="$keys" -v menu="$menu" '
            NR==1 { a=($0==keys) } NR==2 { b=($0==menu) }
            END { exit !(NR==2 && a && b) }'
}

menu_ready() {
    listener_pid && [ "$proc_root/$pid/exe" -ef "$keys" ] && listener_arguments
}

listener_birth() {
    awk '{sub(/^.*\) /, ""); if ($1!="Z" && NF>=20) print $20}' "$proc_root/$pid/stat" 2>/dev/null
}

release_stale_listener() {
    listener_pid || return 0
    birth=$(listener_birth)
    [ -n "$birth" ] || return 0
    running=$(readlink "$proc_root/$pid/exe") || return 1
    case "$running" in "$keys"|"$keys (deleted)") ;; *) return 1;; esac
    listener_arguments || return 1
    ticket=$run/.keys-identity.$$
    (umask 077; set -C; cat "$proc_root/$pid/exe" > "$ticket") || return 1
    signature=$("$ops" sha256 "$ticket")
    rm -f "$ticket" || return 1
    case "$signature" in 4bb2e2a0c698463659c499fb777a22ed6de41a268223114ddadf31a8a757341d|9adbfdf8fcf3fd715a1cc66cfd76d1dbbb3d3394fc06bcfa96bd3a82c469925d|e3cf8a15735a85a9c6669ce58f70f08d8c9b187372236dbdb137a4891e74c27f|c75d427d825ce5334006a88570efba34cfce9cc759b0863ba2b5d0c3c2c74a90) ;; *) return 1;; esac
    [ "$(listener_birth)" = "$birth" ] || return 0
    kill -TERM "$pid" || return 1
    n=0
    while [ "$(listener_birth)" = "$birth" ]; do
        [ "$n" -lt 5 ] || return 1
        sleep 1; n=$((n+1))
    done
}

# Keep the current readiness receipt in the installed module state.
record() {
    (umask 077; printf 'bundle=0.4.0\nresult=%s\n' "$1" > "$state/menu-status.new.$$") &&
        mv "$state/menu-status.new.$$" "$state/menu-status" || return 1

}

[ -f "$task_root/tmp/.hib_post" ] && [ ! -e "$task_root/opt/etc/.hib_capturing" ] &&
    [ "$(cat "$task_root/sys/class/extcon/USB/state")" = 0 ] || exit 0
case "$(cat "$task_root/sys/power/bootmode")" in 2|3) ;; *) exit 0;; esac
awk 'NR==1 {ok=($1=="Filename")} $1=="/dev/mmcblk0p9" {busy=1} END {exit !(ok && !busy)}' "$task_root/proc/swaps" || exit 0
    pin "$mod/bt-start.sh" a0ee502e8d4c195cb3664a27c68e655d3e3814a3489f74fea0684e6a4db296b5 ||
    { record MODULE_IDENTITY_FAILED; exit 1; }
if [ -e "$mod/state/disabled" ]; then record MODULE_DISABLED; exit 0; fi
pin "$mod/start.sh" 576e3b02310d5628abacbf5f96918ea4303d2965d2aab4a99412aa3932f4d204 || { record MODULE_IDENTITY_FAILED; exit 1; }
if [ "${1:-}" = --activation ]; then
    pin "$mod/state/module.manifest" 6c931951d95689d9024af6595c5c879fd1774d16a7329136dd1de53c142e6ddd &&
    pin "$mod/wifi.sh" c812455623cac5ac5aa38b380b6a05492daa2623865f04be9863c1d236aa006b || exit 1
    LD_BIND_NOW=1 "$menu" --version | grep -Fq RVF_EXIT_07 &&
        LD_BIND_NOW=1 "$keys" --version | grep -Fq RVF_EXIT_04 ||
        { record LISTENER_EXECUTABLES_UNAVAILABLE; exit 1; }
fi
start_failure=LISTENER_UNCONFIRMED
if ! menu_ready; then
    release_stale_listener || { record LISTENER_IDENTITY_UNCONFIRMED; exit 1; }
    /bin/sh "$mod/bt-start.sh" </dev/null || start_failure=LISTENER_START_FAILED
fi
attempt=0
until menu_ready; do
    [ "$attempt" -lt 4 ] || { record "$start_failure"; exit 1; }
    sleep 1; attempt=$((attempt+1))
done
record LISTENER_INPUTS_OPEN || exit 1
if [ "${1:-}" = --activation ]; then
    pin "$menu" ab9679edff0e26be1f6f73e9d237b91fc1423fc87eae0c884b13181475ea0f22 && pin "$keys" c75d427d825ce5334006a88570efba34cfce9cc759b0863ba2b5d0c3c2c74a90 &&
        menu_ready || exit 1
    printf 'result=RVF_REMOTE_ACTIVE\nlistener_pid=%s\nmenu=%s\nkeys_sha256=%s\nmenu_sha256=%s\nwifi_sha256=%s\n' "$pid" "$menu" \
        c75d427d825ce5334006a88570efba34cfce9cc759b0863ba2b5d0c3c2c74a90 ab9679edff0e26be1f6f73e9d237b91fc1423fc87eae0c884b13181475ea0f22 c812455623cac5ac5aa38b380b6a05492daa2623865f04be9863c1d236aa006b
fi
