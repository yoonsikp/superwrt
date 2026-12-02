# superwrt sysupgrade (README "Disk Layout"), for both layouts. The same layout writes only
# what the build changes, partitions after it are kept:
#   disk (p1-p3): p1 UKI, p2 erofs, p3 the overlay (fresh; the settings backup comes back)
#   ram (p1-p2):  p1 UKI (the erofs is in it); p2, the overlay's ZFS pool, is kept: preinit
#                 starts a fresh overlay in it (the previous one stays as overlay.prev)
# Another layout or other sizes: the whole disk (asks first). No GRUB (the firmware starts
# the UKI on p1), no fallback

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

# image_layout: the loaded image's layout, by its partitions: 3 disk, 2 ram
image_layout() {
	case $(wc -l < /tmp/partmap.image) in
		3) echo disk ;;
		2) echo ram ;;
		*) echo unknown ;;
	esac
}

# same_layout: the image is the running build's layout, and its partitions are the
# boot disk's (same starts and sizes)
same_layout() {
	[ "$(image_layout)" = "$(sw_layout)" ] &&
		[ -z "$(grep -F -x -v -f /tmp/partmap.bootdisk /tmp/partmap.image)" ]
}

platform_check_image() {
	[ "$#" -gt 1 ] && return 1

	[ "$(get_image_dd "$1" bs=1 skip=512 count=8 2>/dev/null)" = "EFI PART" ] || {
		v "Invalid image type: not a GPT disk image (use an image.sh *-uki-efi.img.gz or *-uki-ram-efi.img.gz)"
		return 1
	}
	export_bootdevice || { v "Can't find the boot disk"; return 1; }
	load_partitions "$1" || return 1
	[ "$(image_layout)" != unknown ] || { v "Not a superwrt image (2 or 3 partitions)"; return 1; }
	get_partitions "/dev/$BOOTDEV" bootdisk

	if same_layout; then
		case $(sw_layout) in
			disk) v "Writing p1-p3 of /dev/$BOOTDEV" ;;
			ram) v "Writing p1 of /dev/$BOOTDEV (p2, the ZFS pool, is kept)" ;;
		esac
	else
		v "Layout ($(sw_layout) -> $(image_layout)) or partition sizes differ. Full image will be written: the whole disk is replaced (the settings backup still comes back)."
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
	local n guid part start size partdev parts

	export_bootdevice || return 1
	sync
	load_partitions "$1" || return 1
	get_partitions "/dev/$BOOTDEV" bootdisk

	if [ "$UPGRADE_OPT_SAVE_PARTITIONS" = "1" ] && same_layout; then
		# disk: p1-p3; ram: p1 only, p2 keeps its GUID (the pool's name comes from it)
		case $(sw_layout) in disk) parts="1 2 3" ;; ram) parts="1" ;; esac
		# the new build's partition GUIDs (its UKI finds its rootfs or ESP by GUID); only the GPT changes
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
