#!/bin/sh

PCACHE_DEV=/dev/mmcblk0p12
SNAPSHOT_DEV=/dev/mmcblk0p9

# exit script if any command failed.
set -e

# print shell command on console
set -x

if [ -e /etc/snapshot ]; then
        echo 'Existing snapshot protected: factory erase would precede a new capture boot.' >&2
        exit 1
        echo "Erasing snapshot image ..."
        dd if=/dev/zero of=$SNAPSHOT_DEV bs=1M count=80
else
        /bin/touch /etc/snapshot
fi

if [ $1 = "pcache" ]; then
        echo "Erasing page cache list ..."
        dd if=/dev/zero of=$PCACHE_DEV bs=1M count=1

        FW_UPGRADE_CHECK=`prefman info 0 | grep APPPREF_FW_UPGRADE_CHECK | awk '{print $1}'`
        prefman set 0 $FW_UPGRADE_CHECK l 1
        prefman save 0
	sync
else
	sync
fi

reboot -f

