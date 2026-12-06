#!/bin/sh
set -u
kit=/mnt/mmc/NXDEMO51/update-042
ops=$kit/fileops.arm
installer=$kit/run.sh
[ -f "$ops" ] && [ ! -L "$ops" ] && [ "$("$ops" sha256 "$ops")" = c5ab4fad18a3908f2c90058665b158c925267d88dd9c2e01c349fa9b149d759d ] || exit 70
[ -f "$installer" ] && [ ! -L "$installer" ] && [ "$("$ops" sha256 "$installer")" = 43fbb9666dfa37b84c31acd2d86546b76d98f95ac786335acd957560cc0a8a63 ] || exit 70
exec /bin/sh "$installer"
