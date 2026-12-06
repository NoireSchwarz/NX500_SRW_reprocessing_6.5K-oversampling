#!/bin/sh
set -u
kit=/mnt/mmc/NXDEMO51/update-042-power
ops=$kit/fileops.arm
installer=$kit/run.sh
[ -f "$ops" ] && [ ! -L "$ops" ] && [ "$("$ops" sha256 "$ops")" = c5ab4fad18a3908f2c90058665b158c925267d88dd9c2e01c349fa9b149d759d ] || exit 70
[ -f "$installer" ] && [ ! -L "$installer" ] && [ "$("$ops" sha256 "$installer")" = 251e60757f6b4d668de9dd6e0793298d0db348564ded2fa1ba5c3caae726a52e ] || exit 70
exec /bin/sh "$installer"
