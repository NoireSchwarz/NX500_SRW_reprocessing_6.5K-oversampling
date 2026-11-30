#!/bin/sh

bootmode="`cat /sys/power/bootmode`"
if [ $bootmode -eq 4 ]; then
	echo -e "\nbootshell set to cold-boot... \n"	
	/bin/touch /tmp/.hib_ready	
	exit
fi

if [ ! -e /etc/snapshot ]; then
	/bin/touch /tmp/.hib_ready
	exit
fi

#LOGPATH="/mnt/ubi1/fw/log"
#LOGFILE="$LOGPATH/hib.txt"
SNAPSHOT_DEV="/dev/mmcblk0p9"
#DI_CAMERA_BIN="`readlink /usr/bin/di-camera-app`"

# exit script if any command failed.
set -e

# print shell command on console
set -x

# verbosity level: 0 - quiet, 1 - output, 2 - output and log
#_verbose=2

#if [ $_verbose -ge 2 ]; then
#	mkdir -m 777 -p $LOGPATH
#	echo "`date` ------------------" > $LOGFILE
#fi

#logexec()
#{
#	[ "$_verbose" -lt 1 ] || echo "[exec] $*"
#	[ "$_verbose" -lt 2 ] || echo "[exec] $*" >> $LOGFILE
#	"$@"
#}

#logmsg()
#{
#	[ "$_verbose" -lt 1 ] || echo "$*"
#	[ "$_verbose" -lt 2 ] || echo "$*" >> $LOGFILE
#	sync
#}

if ! /bin/sh /usr/local/lib/nxl-full040/verify-before-capture.sh --at-preparation; then
    /bin/touch /tmp/.hib_ready
    exit 0
fi
echo "Starting hibernation ... "
#/usr/sbin/fw_upgrade_display on ./usr/sbin/hib_gui.raw

# make swap device to use zram.
echo "Set RAMZ size"
/bin/sh -c "echo -n $((50*1024*1024)) > /sys/block/zram0/disksize"
mkswap /dev/zram0
swapon /dev/zram0

# make swap device to save hibernation image.
if ! /bin/sh /usr/local/lib/nxl-full040/verify-before-capture.sh --at-image-write; then
    /sbin/swapoff /dev/zram0 || :
    /bin/touch /tmp/.hib_ready
    exit 0
fi
echo timer > /sys/class/leds/card/trigger
/bin/dd if=/dev/zero of=$SNAPSHOT_DEV bs=512 count=1
mkswap -c $SNAPSHOT_DEV
swapon $SNAPSHOT_DEV

# set environment variable to let app do hibernation. 
#export HIB=a

# clear dirty corresponding to adj partition.
#logexec sh -c "echo 0 > /pref/dirty_adj"

# remount /mnt/ubi2 with read-only
#logexec mount -o ro,remount,noatime,nodiratime /mnt/ubi2


# umount opt
#umount /opt/usr
#umount /opt

# remount / with read-only
mount -o ro,remount /

#mount -t ext4 /dev/mmcblk0p7 /opt
#mount -t ext4 /dev/mmcblk0p11 /opt/usr


# disable upgrade gui
#fw_upgrade_display off

#logexec startx
#logexec sleep 1
#logexec /usr/bin/hib_exjob -r
#logmsg "launch di-camera-app"
#$DI_CAMERA_BIN &

touch /tmp/.hib_ready
