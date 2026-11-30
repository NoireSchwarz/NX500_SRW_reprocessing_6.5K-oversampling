#!/bin/sh
trap '' HUP
SD=/mnt/mmc
PKG=$SD/nxl-full040-r11-portrait6
OPS=$PKG/fileops.arm
[ -f "$OPS" ] && [ ! -L "$OPS" ] && [ "$("$OPS" sha256 "$OPS")" = c5ab4fad18a3908f2c90058665b158c925267d88dd9c2e01c349fa9b149d759d ] || exit 70
WORK=$PKG/worker.sh
[ -f "$WORK" ] && [ ! -L "$WORK" ] && [ "$("$OPS" sha256 "$WORK")" = 97e6d090ea3970d9078bd8d7a38fa837f7badebf94ccb373a06f3fcdf3e876f9 ] || exit 70
exec /bin/sh "$WORK"
