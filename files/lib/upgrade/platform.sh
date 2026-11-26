# superwrt: replaces OpenWrt's x86 platform.sh for the superwrt disk layout
# (no GRUB; README "Disk layout"; helpers in superwrt-disk.sh). Differences
# from the stock script:
# - the boot disk is the disk under the verified root (/dev/dm-0), checked
#   against this box's fixed disk GUID; not found via root=PARTUUID=
# - sysupgrade stops before writing anything if one of the box's IDs (disk
#   GUID, partition GUIDs, p3's filesystem UUID) is on more than one disk,
#   or if the image is for another box (different disk GUID)
# - no grub-bios-setup, no grub.cfg PARTUUID rewrite: the IDs are fixed, and
#   the kernel command line is inside the signed UKI on p1

. /lib/upgrade/superwrt-disk.sh

# The image's disk GUID (GPT header, LBA 1)
sw_image_disk_guid() {
	get_image_dd "$1" bs=1 skip=568 count=16 2>/dev/null | hexdump -v -e '16/1 "%02x" "\n"' |
		awk "$sw_guid_awk"' { print tolower(g($0)) }'
}

platform_check_image() {
	local diskdev diff
	[ "$#" -gt 1 ] && return 1

	[ "$(get_image_dd "$1" bs=1 skip=512 count=8 2>/dev/null)" = "EFI PART" ] || {
		v "Invalid image type: not a GPT disk image (use the image.sh *-superwrt-efi.img.gz)"
		return 1
	}
	[ "$(sw_image_disk_guid "$1")" = "$SW_DISK_GUID" ] || {
		v "Image is for another box: disk GUID $(sw_image_disk_guid "$1"), this box $SW_DISK_GUID"
		return 1
	}
	sw_check_unique || {
		v "Duplicate IDs: remove the other disk(s) before upgrading"
		return 1
	}
	sw_boot_disk || return 1
	diskdev="$SW_DISK"

	get_partitions "/dev/$diskdev" bootdisk
	v "Extract boot sector from the image"
	get_image_dd "$1" of=/tmp/image.bs count=63 bs=512b
	get_partitions /tmp/image.bs image

	diff="$(grep -F -x -v -f /tmp/partmap.bootdisk /tmp/partmap.image)"
	rm -f /tmp/image.bs /tmp/partmap.bootdisk /tmp/partmap.image

	if [ -n "$diff" ]; then
		v "Partition layout has changed. Full image will be written."
		ask_bool 0 "Abort" && exit 1
		return 0
	fi
}

platform_copy_config() {
	local partdev

	sw_boot_disk && export_partdevice partdev 1 || return 0
	mount -t vfat -o rw,noatime "/dev/$partdev" /mnt
	cp -af "$UPGRADE_BACKUP" "/mnt/$BACKUP_FILE"
	umount /mnt
}

platform_do_upgrade() {
	local diskdev partdev diff

	sw_boot_disk || return 1
	diskdev="$SW_DISK"

	sync

	if [ "$UPGRADE_OPT_SAVE_PARTITIONS" = "1" ]; then
		get_partitions "/dev/$diskdev" bootdisk
		v "Extract boot sector from the image"
		get_image_dd "$1" of=/tmp/image.bs count=63 bs=512b
		get_partitions /tmp/image.bs image
		diff="$(grep -F -x -v -f /tmp/partmap.bootdisk /tmp/partmap.image)"
	else
		diff=1
	fi

	if [ -n "$diff" ]; then
		get_image_dd "$1" of="/dev/$diskdev" bs=4096 conv=fsync

		# Separate removal and addition is necessary; otherwise, partition 1
		# will be missing if it overlaps with the old partition 2
		partx -d - "/dev/$diskdev"
		partx -a - "/dev/$diskdev"

		return 0
	fi

	# Same layout: write each partition (p1 kernel, p2 rootfs + hash tree,
	# p3 a fresh overlay; settings come back from the backup in p1)
	while read part start size; do
		if export_partdevice partdev $part; then
			v "Writing image to /dev/$partdev..."
			get_image_dd "$1" of="/dev/$partdev" ibs=512 obs=1M skip="$start" count="$size" conv=fsync
		else
			v "Unable to find partition $part device, skipped."
		fi
	done < /tmp/partmap.image
}
