#!/bin/sh
# Install the catalogue reader and AF power handling on the published Portrait6 base.
set -u
umask 077
root=
card=$root/mnt/mmc
kit=$card/NXDEMO51/update-042-power
mod=$root/opt/usr/nx-lut-lite
looks=$mod/looks-runtime-v2
portrait=$root/usr/local/lib/nxl-full040-r11-portrait6
shared=$root/usr/local/lib/nxl-full040/wake.sh
fix=$root/usr/local/lib/nxl-af-power-042-warm
suppress=$root/tmp/.nxl-af-power-042-warm-install
ops=$kit/fileops.arm
mounts=$root/proc/mounts
remounted=0

regular() { [ -f "$1" ] && [ ! -L "$1" ]; }
directory() { [ -d "$1" ] && [ ! -L "$1" ]; }
absent() { [ ! -e "$1" ] && [ ! -L "$1" ]; }
pin() { regular "$1" && [ "$("$ops" sha256 "$1")" = "$2" ]; }
card_up() {
    [ "$(cat "$root/sys/class/extcon/USB/state" 2>/dev/null)" = 0 ] && directory "$card/NXDEMO51" &&
        awk '$1=="/dev/mmcblk1p1" && ($2=="/mnt/mmc" || $2=="/opt/storage/sdcard") &&
             $4~/^rw(,|$)/ {ok=1} END{exit !ok}' "$mounts"
}
safe_boot() {
    absent "$root/opt/etc/.hib_capturing" && absent "$root/run/nxl-full040-rebuild.lock" &&
        awk 'NR==1 {ok=($1=="Filename")} $1=="/dev/mmcblk0p9" {busy=1} END{exit !(ok&&!busy)}' "$root/proc/swaps"
}
fail() { result=$1; exit 1; }
finish() {
    code=$?
    if [ "$remounted" = 1 ]; then
        mount -o remount,ro / || { result=ROOT_MOUNT_RESTORE_UNCONFIRMED; code=1; }
    fi
    if card_up; then
        printf 'result=%s\nexit=%s\n' "$result" "$code" > "$report/install-status.txt"
        sync
    fi
    exit "$code"
}
put() (
    next=$2.update.$$
    absent "$next" && cp "$1" "$next" && chmod 755 "$next" && pin "$next" "$3" && mv -f "$next" "$2"
)
looks_ok() {
    directory "$1" && directory "$1/bin" && pin "$1/bin/nxl-menu" 36525562f290d1e18ba541a9504595d56b30972c45ae5c1f95baab2a6f5156d9 &&
        pin "$1/lut.sh" 1518e68083ddc81c01f7ea40d07eb27583eb259d680de93b1aa9611a9e2ec891 && pin "$1/lut-core.sh" 97f61d4225c4d798069cf02544dcccaee7b66ed5ccf0703d624867d368c4d61a &&
        pin "$1/log-lut-policy.sh" e45a2767438fbc0130707afec02b18c10c44e917e6f6ca1b61da3ef1b910c72a
}
af_ok() {
    directory "$1" && pin "$1/control.sh" 058fc4239ea9f272bf485cc12147ab71475c8b4aaef6c4ac27291cc348bed18c && pin "$1/return.arm" e21262e01e9a45e74b7e040f599e024c48b69b2d99f849d764484331e13240f6 &&
        pin "$1/power-key.arm" ed0fd70a6f9b9be3505e9eeb1f149b4ec16bef76e76772329667071788bcfab0 && pin "$1/fileops.arm" c5ab4fad18a3908f2c90058665b158c925267d88dd9c2e01c349fa9b149d759d && pin "$1/wake.sh" 89a29c3ab8efe4bdb8c7a5e0023e5a3c072099b2fe2e0991820b75d9d219b3e1 &&
        regular "$1/live.sha256" && [ "$(cat "$1/live.sha256")" = abe8745174102a12e8974fd3a94900b47785733fd756892bcafa903292b4b9a3 ] &&
        regular "$1/wake.sha256" && [ "$(cat "$1/wake.sha256")" = 89a29c3ab8efe4bdb8c7a5e0023e5a3c072099b2fe2e0991820b75d9d219b3e1 ]
}

pin "$ops" c5ab4fad18a3908f2c90058665b158c925267d88dd9c2e01c349fa9b149d759d && card_up && regular "$kit/request" && IFS= read -r token < "$kit/request" || exit 70
case "$token" in ''|*[!0-9A-Z_]*) exit 70;; esac
[ "${#token}" -ge 8 ] && [ "${#token}" -le 48 ] || exit 70
report=$card/NXDEMO51/NX500_042_$token
absent "$report" && mkdir "$report" "$report/entry" || exit 70
result=INSTALL_INCOMPLETE
trap finish 0
for f in info.tg nx_cs.adj install.sh; do
    regular "$card/$f" && regular "$kit/entry/$f" && "$ops" same "$card/$f" "$kit/entry/$f" || fail ENTRY_IDENTITY
done
for f in info.tg nx_cs.adj install.sh; do
    if ! mv "$card/$f" "$report/entry/$f"; then
        for moved in install.sh nx_cs.adj info.tg; do
            if absent "$card/$moved" && regular "$report/entry/$moved"; then
                mv "$report/entry/$moved" "$card/$moved" || fail ENTRY_ARCHIVE
            fi
        done
        fail ENTRY_ARCHIVE
    fi
done
"$ops" version "$root/etc/version.info" || fail STOCK_IDENTITY
attempt=0
until safe_boot; do
    [ "$attempt" -lt 12 ] || fail SNAPSHOT_NOT_IDLE
    sleep 1
    attempt=$((attempt+1))
done
directory "$mod" && directory "$mod/bin" && directory "$mod/data" &&
    pin "$mod/bin/nxl-menu" ab9679edff0e26be1f6f73e9d237b91fc1423fc87eae0c884b13181475ea0f22 && pin "$mod/bin/nxl-keys" c75d427d825ce5334006a88570efba34cfce9cc759b0863ba2b5d0c3c2c74a90 &&
    pin "$mod/bin/nxl-fileops" c5ab4fad18a3908f2c90058665b158c925267d88dd9c2e01c349fa9b149d759d && pin "$mod/lut.sh" 35ee376929a40f76e884b617d6d19b0fac63002966f29a065d045bdb4c2590cd &&
    pin "$mod/data/release-lut-allowlist.tsv" 419ae486255df15850284e19eb9c25e2b3d2580d2b221ae01ab18ab13b262518 || fail MODULE_IDENTITY
pin "$portrait/wake.sh" abe8745174102a12e8974fd3a94900b47785733fd756892bcafa903292b4b9a3 && pin "$portrait/af-normal/transport.arm" a05f91a47a8f119ebcb8ec15588c29a016484e1aa03e4f3d5824b971561352e4 &&
    pin "$portrait/af-normal/runtime.arm" cd10210ae132d7445d1d9e946d26dda47b04e3399a07f9e648e7e454f8b76767 || fail PORTRAIT6_IDENTITY
regular "$shared" && previous=$("$ops" sha256 "$shared") || fail SELECTOR_IDENTITY
case "$previous" in 64dce1f92feca7b005b6a21d4867d6c9648b120d463a92dc4aa12c0c7ca0d75f|fcb914bb0f4041c77dacea8260857b5f46e566265b182ed9d8b354698c1cc445|e3b61176bd7a40e2e14021927059204c801ffaf32d51d11e8c6fec35d2f460e4|2852a542ac9f28b7db783e4e128ae5e125796bd1d581072de6be213e3a68040b|134944ed04578da998d2c3b57d92789b1bd3d65cd695e53c2b026c70ab2062de|eceb2ac7038d161a3b188b3fb61abe78eeea8430d8260f6d5783afb86c00e728) ;; *) fail SELECTOR_IDENTITY;; esac
regular "$mod/start.sh" && prior_start=$("$ops" sha256 "$mod/start.sh") || fail START_IDENTITY
case "$prior_start" in 576e3b02310d5628abacbf5f96918ea4303d2965d2aab4a99412aa3932f4d204|f81cd087516190b882731f839589d308b7b34817f2f10734482819dd4a1c7407|7c472c33087da7501378bb33c780999fdc042e2502c1133f295f37ad4473ba28) ;; *) fail START_IDENTITY;; esac
looks_ok "$kit/looks" && af_ok "$kit/af" && pin "$kit/start.sh" f81cd087516190b882731f839589d308b7b34817f2f10734482819dd4a1c7407 &&
    pin "$kit/wake-selector.sh" eceb2ac7038d161a3b188b3fb61abe78eeea8430d8260f6d5783afb86c00e728 || fail PACKAGE_IDENTITY

if [ "$previous" = eceb2ac7038d161a3b188b3fb61abe78eeea8430d8260f6d5783afb86c00e728 ] && [ "$prior_start" = f81cd087516190b882731f839589d308b7b34817f2f10734482819dd4a1c7407 ] && looks_ok "$looks" && af_ok "$fix"; then
    result=ALREADY_INSTALLED
    exit 0
fi
cp "$mod/start.sh" "$report/start.before.sh" && pin "$report/start.before.sh" "$prior_start" &&
    cp "$shared" "$report/wake.before.sh" && pin "$report/wake.before.sh" "$previous" || fail BACKUP

if absent "$looks"; then
    staged=$looks.staging-$token
    mkdir -m 755 "$staged" "$staged/bin" || fail LOOKS_STAGE
    put "$kit/looks/bin/nxl-menu" "$staged/bin/nxl-menu" 36525562f290d1e18ba541a9504595d56b30972c45ae5c1f95baab2a6f5156d9 &&
        put "$kit/looks/lut.sh" "$staged/lut.sh" 1518e68083ddc81c01f7ea40d07eb27583eb259d680de93b1aa9611a9e2ec891 &&
        put "$kit/looks/lut-core.sh" "$staged/lut-core.sh" 97f61d4225c4d798069cf02544dcccaee7b66ed5ccf0703d624867d368c4d61a &&
        put "$kit/looks/log-lut-policy.sh" "$staged/log-lut-policy.sh" e45a2767438fbc0130707afec02b18c10c44e917e6f6ca1b61da3ef1b910c72a &&
        "$staged/bin/nxl-menu" --version >/dev/null && absent "$looks" && mv "$staged" "$looks" || fail LOOKS_STAGE
fi
looks_ok "$looks" || fail LOOKS_IDENTITY

(set -C; printf '%s\n' "$token" > "$suppress") || fail INSTALL_ALREADY_ACTIVE
mode=$(awk '$2=="/" && $3=="ext4" {split($4,a,","); mode=a[1]} END{print mode}' "$mounts")
case "$mode" in rw) ;; ro) mount -o remount,rw / && remounted=1 || fail ROOT_MOUNT;; *) fail ROOT_MOUNT;; esac
if absent "$fix"; then
    staged=$fix.staging-$token
    mkdir -m 755 "$staged" && cp "$kit/af/live.sha256" "$kit/af/wake.sha256" "$staged/" &&
        put "$kit/af/control.sh" "$staged/control.sh" 058fc4239ea9f272bf485cc12147ab71475c8b4aaef6c4ac27291cc348bed18c &&
        put "$kit/af/return.arm" "$staged/return.arm" e21262e01e9a45e74b7e040f599e024c48b69b2d99f849d764484331e13240f6 &&
        put "$kit/af/power-key.arm" "$staged/power-key.arm" ed0fd70a6f9b9be3505e9eeb1f149b4ec16bef76e76772329667071788bcfab0 &&
        put "$kit/af/fileops.arm" "$staged/fileops.arm" c5ab4fad18a3908f2c90058665b158c925267d88dd9c2e01c349fa9b149d759d &&
        put "$kit/af/wake.sh" "$staged/wake.sh" 89a29c3ab8efe4bdb8c7a5e0023e5a3c072099b2fe2e0991820b75d9d219b3e1 &&
        af_ok "$staged" && absent "$fix" && mv "$staged" "$fix" || fail AF_STAGE
fi
af_ok "$fix" || fail AF_IDENTITY
sync
card_up && safe_boot && pin "$mod/start.sh" "$prior_start" && pin "$shared" "$previous" &&
    pin "$portrait/wake.sh" abe8745174102a12e8974fd3a94900b47785733fd756892bcafa903292b4b9a3 || fail LIVE_STATE_CHANGED
put "$kit/start.sh" "$mod/start.sh" f81cd087516190b882731f839589d308b7b34817f2f10734482819dd4a1c7407 || fail START_PUBLICATION
put "$kit/wake-selector.sh" "$shared" eceb2ac7038d161a3b188b3fb61abe78eeea8430d8260f6d5783afb86c00e728 || fail SELECTOR_PUBLICATION
sync
result=INSTALLED_AWAITING_COLD_BOOT
exit 0
