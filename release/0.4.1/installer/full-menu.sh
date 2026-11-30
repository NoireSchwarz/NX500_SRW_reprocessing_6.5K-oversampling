#!/bin/sh
# Called by the already-installed eye wake service after the OEM resume.
set -u
task_root=
mod=$task_root/opt/usr/nx-lut-lite
state=$task_root/opt/usr/nxl-full040-r11-portrait6
ops=$state/fileops.arm
manifest=e3520acc8a3adf788cf6bf1a5a9a927ee55ab5fd6cf296ffc35ca79286baa167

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
if [ ! -f "$mod/state/module.manifest" ] || [ -L "$mod/state/module.manifest" ] ||
    ! regular_manifest=$("$ops" sha256 "$mod/state/module.manifest"); then
    record MODULE_IDENTITY_FAILED; exit 1
fi
case "$regular_manifest" in
    "$manifest"|a9c5391ec02b77943a494f68d929ec6fbfe8b5d51ac36fe648ca5f49f1e606c3) ;;
    efc8cafc21409e8b16e9c4f681eeae226b719220678577e9352397e3d42e2db7|2419fcd273bdc788de05f67d0243e964ccedb1c49aae05553c4b9cd1cad65c93)
        pin "$mod/bin/nxl-menu" e544718215a1d4d840e1a037145d6fc56680011d34cafac6f12d7f817fdf2e7c &&
        pin "$mod/bin/nxl-keys" 9adbfdf8fcf3fd715a1cc66cfd76d1dbbb3d3394fc06bcfa96bd3a82c469925d ||
            { record MODULE_IDENTITY_FAILED; exit 1; }
        ;;
    c9141d04f4e443d6862e92886ec35be4b8cd1dc8c1e0f0ed5129d7bc65ae787f|b31ab9b6e8fbcd9f9b539c56064fde6d736a0d3febda9e2a76619868d12cafa5)
        pin "$menu" 7450ceb77685fbd2c94bee61bf759b3145f7cc64bc805ae7ebf178ead0314591 &&
        pin "$keys" e3cf8a15735a85a9c6669ce58f70f08d8c9b187372236dbdb137a4891e74c27f ||
            { record MODULE_IDENTITY_FAILED; exit 1; }
        ;;
    30c8261949db7ca8a1c8b15c510bc0caee4943c67ecf2f4494290b28714adf6d|568f919f41716d6702cedb7c894d5167a6570038ca2316d830e77b1b8150905f)
        pin "$menu" 9a4315f19cf092789966ab1bff323a99bfe534ff78ed61a12b738e7576d8ffb3 &&
        pin "$keys" e3cf8a15735a85a9c6669ce58f70f08d8c9b187372236dbdb137a4891e74c27f ||
            { record MODULE_IDENTITY_FAILED; exit 1; }
        ;;
    72709b5079b3f65f657db79b2145e6e46bb152f6b1935dc7d94744d6a7c4d573|5a1f9b27e3f7e407f7fbfe5f9c3fe248ea518211b228d114c4e271da82af6553)
        pin "$menu" 073576ac2c6ea957f32d208339a169203c31a826720ba1199ca9902b850c1d68 &&
        pin "$keys" e3cf8a15735a85a9c6669ce58f70f08d8c9b187372236dbdb137a4891e74c27f ||
            { record MODULE_IDENTITY_FAILED; exit 1; }
        ;;
    2bcf59784fb26efbefbb234efe71b4c39fe78e6cac8116a648ec484dc5f4b38a|53eb35c8422914c41a67d14cbef08d6e0ccd990007f172ef57b6d088d442e0b5)
        pin "$mod/bin/nxl-menu" e5d58fe7939527fb8f5eafb3b1a49706ff12ed33d9c49e7860b146abb54e2c57 &&
        pin "$mod/bin/nxl-keys" e3cf8a15735a85a9c6669ce58f70f08d8c9b187372236dbdb137a4891e74c27f &&
        { pin "$mod/wifi.sh" 0e3cb0dba84f899e737b3b31008f9f2b90d04eae4ed79f10601cffc18bac3e37 || pin "$mod/wifi.sh" ce7937608613f1cd2aacc6bf7a8eac6d7848c54ae7477d75d4fa09d07bde19c2; } ||
            { record MODULE_IDENTITY_FAILED; exit 1; }
        ;;
    ef2dd80094556d6db8953ac61dba844635ac36a41540b1b5b472f822cbc1cd98|e74b37864ee4edbdfbb8e9d0b7ea8b66f995a6039f081c26665035c2709e428f)
        pin "$menu" e5d58fe7939527fb8f5eafb3b1a49706ff12ed33d9c49e7860b146abb54e2c57 &&
        pin "$keys" e3cf8a15735a85a9c6669ce58f70f08d8c9b187372236dbdb137a4891e74c27f &&
        { pin "$mod/wifi.sh" ce7937608613f1cd2aacc6bf7a8eac6d7848c54ae7477d75d4fa09d07bde19c2 || pin "$mod/wifi.sh" 533ce9beac603e3768d7294aa0bde69c226b0101a7d8baf28cf20a8217861415; } ||
            { record MODULE_IDENTITY_FAILED; exit 1; }
        ;;
    03dc09980ca71c7a57bea035b1db32cf792c48129d570fbed8e3d297938a1e84|66672352d3f1556c3f3948ce4896f8c9e3fc5dffccb11cbfc0e14e32897cbd05)
        pin "$menu" e5d58fe7939527fb8f5eafb3b1a49706ff12ed33d9c49e7860b146abb54e2c57 &&
        pin "$keys" e3cf8a15735a85a9c6669ce58f70f08d8c9b187372236dbdb137a4891e74c27f &&
        { pin "$mod/wifi.sh" 533ce9beac603e3768d7294aa0bde69c226b0101a7d8baf28cf20a8217861415 || pin "$mod/wifi.sh" 79ab93d006f9f39ee660da5d500c04d319787d48b96ca977d4cdd84ce4547777; } ||
            { record MODULE_IDENTITY_FAILED; exit 1; }
        ;;
    e0a92526bbe92b0b583b6df4e11167539c3761ca165ff9d1abaae0a78aa2d951|54a90814cb5c53d103d9621fdaa80f5c5a813404ae7e4de92965b110bb901401)
        { pin "$menu" e5d58fe7939527fb8f5eafb3b1a49706ff12ed33d9c49e7860b146abb54e2c57 || pin "$menu" 521f4c41b854515ec9a5567abb53b7a0dfa21af93a52d3a114ae08fa20623eb9; } &&
        pin "$keys" e3cf8a15735a85a9c6669ce58f70f08d8c9b187372236dbdb137a4891e74c27f &&
        { pin "$mod/wifi.sh" 79ab93d006f9f39ee660da5d500c04d319787d48b96ca977d4cdd84ce4547777 || pin "$mod/wifi.sh" 3ea2d035fff5b1e9c63278bfb39dd38d45545a22402b7cd5faf845f94f55872d; } ||
            { record MODULE_IDENTITY_FAILED; exit 1; }
        ;;
    ef48429142962c0a42910983e09cbc151da9f6204758bcbe6bb80cdae4dd7fe7|c3d782b0623f351d1c9f893177d9a6da02335080c56f28d7d78bd86deb5ddb8e)
        { pin "$menu" 521f4c41b854515ec9a5567abb53b7a0dfa21af93a52d3a114ae08fa20623eb9 || pin "$menu" b4d4c84f82592e96b86137bb605ac3b549ac63663ee6ebd5ad4a420e20c2ebb7; } &&
        pin "$keys" e3cf8a15735a85a9c6669ce58f70f08d8c9b187372236dbdb137a4891e74c27f &&
        { pin "$mod/wifi.sh" 3ea2d035fff5b1e9c63278bfb39dd38d45545a22402b7cd5faf845f94f55872d || pin "$mod/wifi.sh" bd72a3694512760a21e2e3743216e56570223e397bf95431c45a0df0270a0874; } ||
            { record MODULE_IDENTITY_FAILED; exit 1; }
        ;;
    b6a7fa719669389be0cf9bf8e6b424b81db1a4194243a4050eded6f811a40230|f71b981c967508a2a2df20d2a4c5c1d5461a698f59b05b88b04aba65f8b2a896)
        { pin "$menu" b4d4c84f82592e96b86137bb605ac3b549ac63663ee6ebd5ad4a420e20c2ebb7 || pin "$menu" fb5238570b6b486f886fbb75dd1e82ab080b7ecdd4882d7e8483b59613b44543; } &&
        pin "$keys" e3cf8a15735a85a9c6669ce58f70f08d8c9b187372236dbdb137a4891e74c27f &&
        { pin "$mod/wifi.sh" bd72a3694512760a21e2e3743216e56570223e397bf95431c45a0df0270a0874 || pin "$mod/wifi.sh" c02ae9286dfd99172867431c0deae255d7300103f74d88ca996dd59ff679e4ba; } ||
            { record MODULE_IDENTITY_FAILED; exit 1; }
        ;;
    faeb86a2648ce018d7559a42135202397bcb0bcde6d9bdcb7db387f683b85cb7|4fd045991a47bf6e11e5c8ae594638365745e72ec95c2df592f37ad6a9cfa7e9)
        { pin "$menu" fb5238570b6b486f886fbb75dd1e82ab080b7ecdd4882d7e8483b59613b44543 || pin "$menu" 16699b53c5631d8daf844f617756f166893539232f8022daa10b035faab2b6e9; } &&
        pin "$keys" e3cf8a15735a85a9c6669ce58f70f08d8c9b187372236dbdb137a4891e74c27f &&
        { pin "$mod/wifi.sh" c02ae9286dfd99172867431c0deae255d7300103f74d88ca996dd59ff679e4ba || pin "$mod/wifi.sh" 037c86440d85b0573f39fdc8a1e279d08d4795f1fdcaf2926da6e1f2df963744; } ||
            { record MODULE_IDENTITY_FAILED; exit 1; }
        ;;
    d6c8f0a6637c00b6c2ab947ac0afbde45577ae95bb13ad52e9bf0ba201e71057|42306625f056997ed8d9b893dbd3c226e3925db859cc2abf73f706eb5b28f87f)
        { pin "$menu" 16699b53c5631d8daf844f617756f166893539232f8022daa10b035faab2b6e9 || pin "$menu" 9e347f13073c1d3195ef696a3bbe673d50ef6e2343a39de8b522c1124fe8a747; } &&
        pin "$keys" e3cf8a15735a85a9c6669ce58f70f08d8c9b187372236dbdb137a4891e74c27f &&
        { pin "$mod/wifi.sh" 037c86440d85b0573f39fdc8a1e279d08d4795f1fdcaf2926da6e1f2df963744 || pin "$mod/wifi.sh" d64b170497fff1fda452f16f563accb92d0af86c92cf7a3adad746e9a09c3690; } ||
            { record MODULE_IDENTITY_FAILED; exit 1; }
        ;;
    d8fbca881e1af2c532d7e78198dc026076703a2fb17b0414b5c7cbc23b50bb5b|262981d2b317e4ab712cd16459bbd1ab66e05cc54850542ae2dc1e10a8ea83b4)
        { pin "$menu" 9e347f13073c1d3195ef696a3bbe673d50ef6e2343a39de8b522c1124fe8a747 || pin "$menu" 9be65b7d3778f17681653393c8b8e89055d0979f8da7b0efadde0c00588ccc9d; } &&
        pin "$keys" e3cf8a15735a85a9c6669ce58f70f08d8c9b187372236dbdb137a4891e74c27f &&
        { pin "$mod/wifi.sh" d64b170497fff1fda452f16f563accb92d0af86c92cf7a3adad746e9a09c3690 || pin "$mod/wifi.sh" 37551390ebddeab328c5023795b984c821eb9996b60352b5cb7304c0a512a88b; } ||
            { record MODULE_IDENTITY_FAILED; exit 1; }
        ;;
    c64ff7e16fddf51416f333a63f46ffc09cba0e327d8d5d7c35e8a5faf2b9f687|1b873c27551894430647ef4bd7140e1ed86fac422fe15d8a6ee4be2eededb54e)
        { pin "$menu" 9be65b7d3778f17681653393c8b8e89055d0979f8da7b0efadde0c00588ccc9d || pin "$menu" 7e37543f839be4c1a0e6585e0508f515f5ec5824259622ea632be567239e6dea; } &&
        pin "$keys" e3cf8a15735a85a9c6669ce58f70f08d8c9b187372236dbdb137a4891e74c27f &&
        { pin "$mod/wifi.sh" 37551390ebddeab328c5023795b984c821eb9996b60352b5cb7304c0a512a88b || pin "$mod/wifi.sh" 5a91d0427cb92480ea2c8d792722e4d0acd316e60c3a52c9403488fc26e6732e; } ||
            { record MODULE_IDENTITY_FAILED; exit 1; }
        ;;
    246ad1069e50d5c0feda687b3b784057c3b5b5bc29e77100b21e380e7c00d8bb|310dc44f655c4e122f73af6983849002da45817b7e4fc9382cc2ef7b4b779bb8)
        { pin "$menu" 7e37543f839be4c1a0e6585e0508f515f5ec5824259622ea632be567239e6dea || pin "$menu" dc7e013f944b3f2764e15ae6db5b390b3ad5855a0af3dd97ba55fa270d659cca; } &&
        pin "$keys" e3cf8a15735a85a9c6669ce58f70f08d8c9b187372236dbdb137a4891e74c27f &&
        { pin "$mod/wifi.sh" 5a91d0427cb92480ea2c8d792722e4d0acd316e60c3a52c9403488fc26e6732e || pin "$mod/wifi.sh" af54ed571085af33f748b84dd6fdc02b535c422cae6d754a6cc74d415de97aed; } ||
            { record MODULE_IDENTITY_FAILED; exit 1; }
        ;;
    0af2a12ec779fd92fb2b531575069b3e54bd0c7893749f75e3228502baec798d|a4c3cb6c349bfd640b13ec0da48afe055d3f68383f3578f58ed1ca99f1814d6f)
        { pin "$menu" dc7e013f944b3f2764e15ae6db5b390b3ad5855a0af3dd97ba55fa270d659cca || pin "$menu" ab9679edff0e26be1f6f73e9d237b91fc1423fc87eae0c884b13181475ea0f22; } &&
        { pin "$keys" e3cf8a15735a85a9c6669ce58f70f08d8c9b187372236dbdb137a4891e74c27f || pin "$keys" c75d427d825ce5334006a88570efba34cfce9cc759b0863ba2b5d0c3c2c74a90; } &&
        { pin "$mod/wifi.sh" af54ed571085af33f748b84dd6fdc02b535c422cae6d754a6cc74d415de97aed || pin "$mod/wifi.sh" c812455623cac5ac5aa38b380b6a05492daa2623865f04be9863c1d236aa006b; } ||
            { record MODULE_IDENTITY_FAILED; exit 1; }
        ;;
    ea274846b2be93ffc960a125c85b3b768f1bad6c2db4860d2a0c906de89f17ee|6c931951d95689d9024af6595c5c879fd1774d16a7329136dd1de53c142e6ddd)
        pin "$menu" ab9679edff0e26be1f6f73e9d237b91fc1423fc87eae0c884b13181475ea0f22 &&
        pin "$keys" c75d427d825ce5334006a88570efba34cfce9cc759b0863ba2b5d0c3c2c74a90 &&
        pin "$mod/wifi.sh" c812455623cac5ac5aa38b380b6a05492daa2623865f04be9863c1d236aa006b ||
            { record MODULE_IDENTITY_FAILED; exit 1; }
        ;;
    *) record MODULE_IDENTITY_FAILED; exit 1 ;;
esac
    pin "$mod/bt-start.sh" a0ee502e8d4c195cb3664a27c68e655d3e3814a3489f74fea0684e6a4db296b5 ||
    { record MODULE_IDENTITY_FAILED; exit 1; }
if [ -e "$mod/state/disabled" ]; then record MODULE_DISABLED; exit 0; fi
pin "$mod/start.sh" 576e3b02310d5628abacbf5f96918ea4303d2965d2aab4a99412aa3932f4d204 || { record MODULE_IDENTITY_FAILED; exit 1; }
if [ "${1:-}" = --activation ]; then
    case "$regular_manifest" in ea274846b2be93ffc960a125c85b3b768f1bad6c2db4860d2a0c906de89f17ee|6c931951d95689d9024af6595c5c879fd1774d16a7329136dd1de53c142e6ddd) ;; *) exit 1;; esac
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
