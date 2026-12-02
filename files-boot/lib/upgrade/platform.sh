# superwrt sysupgrade (README "Disk layout"): same layout writes p1-p3 (p4+ kept), else the whole disk (asks first)
# RAM layout: p1 of another boot disk (or of this one, with one disk), tried once with BootNext;
# p2 (the overlay pool) is kept, the settings backup goes into the new build's dataset
# No GRUB (the firmware starts the UKI on p1), no fallback

RAMFS_COPY_BIN='sfdisk efibootmgr zfs zpool mount.zfs'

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
	local partdev
	[ "$#" -gt 1 ] && return 1

	[ "$(get_image_dd "$1" bs=1 skip=512 count=8 2>/dev/null)" = "EFI PART" ] || {
		v "Invalid image type: not a GPT disk image (use the image.sh *-uki-efi.img.gz)"
		return 1
	}
	export_verity_bootdevice || return 1
	load_partitions "$1" || return 1
	get_partitions "/dev/$BOOTDEV" bootdisk

	if [ "$(root_layout)" = ram ]; then   # p1 only; the settings backup needs room in the pool
		sed -i '/^1 /!d' /tmp/partmap.image
		export_partdevice partdev 2 && [ "$(zfs get -Hp -o value available "$(overlay_pool "$partdev")/overlay")" -ge 8388608 ] ||
			{ v "Less than 8 MiB free in the overlay pool: nothing written"; return 1; }
	fi
	if [ -z "$(grep -F -x -v -f /tmp/partmap.bootdisk /tmp/partmap.image)" ]; then
		v "Writing the new build's partitions of /dev/$BOOTDEV"
	elif [ "$(root_layout)" = ram ]; then
		v "Partition layout differs: install this image with dd"
		return 1
	else
		v "Partition layout has changed. Full image will be written: the whole disk is replaced (the settings backup still comes back)."
		ask_bool 0 "Abort" && exit 1
	fi
	rm -f /tmp/image.bs /tmp/partmap.*
	return 0
}

platform_copy_config() {
	local partdev ds pool

	export_partdevice partdev 1 || return 0
	if [ "$(root_layout)" = ram ]; then
		mount -t vfat -o ro "/dev/$partdev" /mnt && ds=$(build_dataset /mnt/EFI/BOOT/BOOTX64.EFI); umount /mnt
		export_partdevice partdev 2 && pool=$(overlay_pool "$partdev") && [ -n "$pool" ] &&
			{ zfs list "$pool/overlay/$ds" >/dev/null 2>&1 || zfs create -o mountpoint=legacy "$pool/overlay/$ds"; } &&
			mount.zfs "$pool/overlay/$ds" /mnt && mkdir -p /mnt/upper && cp -af "$UPGRADE_BACKUP" "/mnt/upper/$BACKUP_FILE" ||
			v "Can't put the settings backup into the new build's dataset"
		umount /mnt 2>/dev/null
		return 0
	fi
	mount -t vfat -o rw,noatime "/dev/$partdev" /mnt
	cp -af "$UPGRADE_BACKUP" "/mnt/$BACKUP_FILE"
	umount /mnt
}

platform_do_upgrade() {
	local n guid part start size partdev parts="1 2 3" old

	export_verity_bootdevice || return 1
	if [ "$(root_layout)" = ram ]; then
		export_partdevice partdev 2 || return 1
		parts=1 old=$(booted_esp) n=$(oldest_disk $(pool_disks "$(overlay_pool "$partdev")" | grep -v -x "$BOOTDEV"))
		[ -z "$n" ] || { old=$(esp_of "$n"); use_disk "$n"; }
	fi
	sync
	load_partitions "$1" || return 1
	get_partitions "/dev/$BOOTDEV" bootdisk

	[ "$parts" = 1 ] && sed -i '/^1 /!d' /tmp/partmap.image
	if [ "$parts" = 1 ] && [ -n "$(grep -F -x -v -f /tmp/partmap.bootdisk /tmp/partmap.image)" ]; then
		v "p1 of /dev/$BOOTDEV differs from the image's: nothing written"
		return 1
	elif [ "$parts" = 1 ] || { [ "$UPGRADE_OPT_SAVE_PARTITIONS" = "1" ] && [ -z "$(grep -F -x -v -f /tmp/partmap.bootdisk /tmp/partmap.image)" ]; }; then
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
	if [ "$(root_layout)" = ram ]; then
		efi_try_once "$old" || v "Can't set the boot entry (efibootmgr)"
	else
		efi_ensure_bootentry 1 || v "Can't set the boot entry (efibootmgr)"
	fi
	return 0
}
