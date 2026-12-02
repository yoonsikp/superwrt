# superwrt sysupgrade (README "Disk layout"): same layout writes p1-p3 (p4+ kept), else the whole disk (asks first)
# RAM layout: p1 only; p2 (the overlay's ZFS pool) keeps its GUID and contents
# No GRUB (the firmware starts the UKI on p1), no fallback

RAMFS_COPY_BIN='sfdisk efibootmgr'

. /lib/upgrade/dm-verity-helper.sh

# load_partitions IMAGE: GPT into /tmp/image.bs, table into /tmp/partmap.image ("N start size", sectors)
# image.bs is extended (sparse) to the image's size, up to the backup GPT header: sfdisk checks it
load_partitions() {
	local backup_lba_addr
	get_image_dd "$1" of=/tmp/image.bs count=63 bs=512b
	backup_lba_addr="$(hexdump -s 544 -n 4 -e '1/4 "%u"' /tmp/image.bs)"
	[ -n "$backup_lba_addr" ] || { v "No Backup GPT Header in the image"; return 1; }
	dd if=/dev/null of=/tmp/image.bs bs=512 seek=$(($backup_lba_addr + 1)) 2>/dev/null
	get_partitions /tmp/image.bs image
}

platform_check_image() {
	[ "$#" -gt 1 ] && return 1

	[ "$(get_image_dd "$1" bs=1 skip=512 count=8 2>/dev/null)" = "EFI PART" ] || {
		v "Invalid image type: not a GPT disk image (use the image.sh *-uki-efi.img.gz)"
		return 1
	}
	export_verity_bootdevice || return 1
	load_partitions "$1" || return 1
	get_partitions "/dev/$BOOTDEV" bootdisk

	if [ -z "$(grep -F -x -v -f /tmp/partmap.bootdisk /tmp/partmap.image)" ]; then
		v "Writing the new build's partitions of /dev/$BOOTDEV"
	else
		v "Partition layout has changed. Full image will be written: the whole disk is replaced (the settings backup still comes back)."
		ask_bool 0 "Abort" && exit 1
	fi
	rm -f /tmp/image.bs /tmp/partmap.*
	return 0
}

platform_copy_config() {
	local partdev

	export_partdevice partdev 1 || return 0
	mount -t vfat -o rw,noatime "/dev/$partdev" /mnt
	cp -af "$UPGRADE_BACKUP" "/mnt/$BACKUP_FILE"
	umount /mnt
}

platform_do_upgrade() {
	local n guid part start size partdev parts="1 2 3"

	[ "$(root_layout)" = ram ] && parts=1
	export_verity_bootdevice || return 1
	sync
	load_partitions "$1" || return 1
	get_partitions "/dev/$BOOTDEV" bootdisk

	if [ "$UPGRADE_OPT_SAVE_PARTITIONS" = "1" ] && [ -z "$(grep -F -x -v -f /tmp/partmap.bootdisk /tmp/partmap.image)" ]; then
		# new GUIDs for p1-p3 (the UKI finds its rootfs by GUID); only the GPT changes
		v "Setting the new build's partition GUIDs"
		for n in $parts; do
			guid="$(sfdisk --part-uuid /tmp/image.bs $n 2>/dev/null)"
			[ -n "$guid" ] || { v "No GUID for p$n in the image"; return 1; }
			sfdisk -q --no-reread --no-tell-kernel --part-uuid "/dev/$BOOTDEV" $n "$guid" || return 1
		done
		while read part start size; do
			case " $parts " in *" $part "*) ;; *) continue ;; esac
			export_partdevice partdev "$part" || { v "Unable to find partition $part device"; return 1; }
			v "Writing image p$part to /dev/$partdev..."
			get_image_dd "$1" of="/dev/$partdev" ibs=512 obs=1M skip="$start" count="$size" conv=fsync
		done < /tmp/partmap.image
	else
		v "Writing the whole image to /dev/$BOOTDEV..."
		get_image_dd "$1" of="/dev/$BOOTDEV" bs=4096 conv=fsync
		# remove then add: otherwise p1 is missing if it overlaps the old p2
		partx -d - "/dev/$BOOTDEV"
		partx -a - "/dev/$BOOTDEV"
	fi
	rm -f /tmp/image.bs /tmp/partmap.*
	sync

	# boot entry for the new p1 GUID (or by hand once booted: README "Boot entry")
	efi_ensure_bootentry 1 || v "Can't set the boot entry (efibootmgr)"
	return 0
}
