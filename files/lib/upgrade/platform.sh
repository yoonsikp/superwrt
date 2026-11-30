# superwrt sysupgrade (README "Disk layout"): same layout writes p1-p3 (p4+ kept), else the whole disk (asks first)
# Stops if the image's build or the running build's IDs are on another disk; no GRUB, no fallback

RAMFS_COPY_BIN='sfdisk efibootmgr'

. /lib/upgrade/dm-verity-helper.sh
. /lib/upgrade/superwrt-disk-ids.sh

# GPT GUIDs are mixed-endian: 32 hex chars -> GUID
sw_guid_awk='function g(h) { return substr(h,7,2) substr(h,5,2) substr(h,3,2) substr(h,1,2) "-" substr(h,11,2) substr(h,9,2) "-" substr(h,15,2) substr(h,13,2) "-" substr(h,17,4) "-" substr(h,21,12) }'

# Whole disks that can carry a GPT
sw_disks() {
	local d
	for d in /sys/class/block/*; do
		[ -e "$d/partition" ] && continue
		case "${d##*/}" in loop*|ram*|dm-*|zram*|mtdblock*|sr*|nbd*) continue ;; esac
		echo "${d##*/}"
	done
}

# sw_gpt_ids DEV: "part <n> <guid>" lines; DEV may be the image's first sectors (sfdisk can't read those)
sw_gpt_ids() {
	local dev="$1"
	[ "$(dd if="$dev" bs=1 skip=512 count=8 2>/dev/null)" = "EFI PART" ] || return 0
	# entries from LBA 2, 128 bytes each, unique GUID at +16
	dd if="$dev" bs=512 skip=2 count=32 2>/dev/null | hexdump -v -e '16/1 "%02x" "\n"' |
		awk "$sw_guid_awk"' (NR - 1) % 8 == 1 && $0 !~ /^0+$/ { print "part", (NR - 2) / 8 + 1, tolower(g($0)) }'
}

# sw_check_unique: the running build's 3 partition GUIDs and overlay UUID exactly once on all disks
# (a clone or a stick with the same IDs could be taken at boot, by sysupgrade or by extroot)
sw_check_unique() {
	local d ids all="" id n bad=0
	for d in $(sw_disks); do
		ids="$(sw_gpt_ids "/dev/$d")"
		[ -n "$ids" ] && all="$all$(echo "$ids" | sed "s|\$| /dev/$d|")
"
	done
	for id in "$SW_KERNEL_GUID" "$SW_ROOTFS_GUID" "$SW_DATA_GUID"; do
		n="$(printf '%s' "$all" | grep -c -- "$id")"
		[ "$n" = 1 ] && continue
		echo "superwrt: $id found $n times:"; printf '%s' "$all" | grep -- "$id" | sed 's/^/  /'
		bad=1
	done
	if command -v block >/dev/null; then
		n="$(block info 2>/dev/null | grep -ci "UUID=\"$SW_DATA_FSUUID\"")"
		[ "$n" = 1 ] || { echo "superwrt: overlay filesystem UUID $SW_DATA_FSUUID found $n times:"; block info | grep -i "$SW_DATA_FSUUID" | sed 's/^/  /'; bad=1; }
	fi
	return $bad
}

# sw_read_image IMAGE: GPT into /tmp/image.bs, table into /tmp/partmap.image ("N start size", sectors)
sw_read_image() {
	get_image_dd "$1" of=/tmp/image.bs count=63 bs=512b
	get_partitions /tmp/image.bs image
}

# sw_same_layout: the disk's p1-p3 are the image's (after sw_read_image, export_verity_bootdevice)
sw_same_layout() {
	get_partitions "/dev/$BOOTDEV" bootdisk
	[ -z "$(grep -F -x -v -f /tmp/partmap.bootdisk /tmp/partmap.image)" ]
}

platform_check_image() {
	local id d where
	[ "$#" -gt 1 ] && return 1

	[ "$(get_image_dd "$1" bs=1 skip=512 count=8 2>/dev/null)" = "EFI PART" ] || {
		v "Invalid image type: not a GPT disk image (use the image.sh *-superwrt-efi.img.gz)"
		return 1
	}
	export_verity_bootdevice || return 1
	sw_read_image "$1"

	# the image's build must not be on another disk (its IDs would be there twice)
	for id in $(sw_gpt_ids /tmp/image.bs | awk '{ print $3 }'); do
		for d in $(sw_disks); do
			[ "$d" = "$BOOTDEV" ] && continue
			where="$(sw_gpt_ids "/dev/$d" | awk -v id="$id" '$3 == id { print "p" $2 }')"
			[ -n "$where" ] || continue
			v "This image's build is already on /dev/$d ($where): build a new image (image.sh makes new IDs every run)"
			rm -f /tmp/image.bs /tmp/partmap.*
			return 1
		done
	done
	sw_check_unique || {
		v "Duplicate IDs: remove the other disk(s) before upgrading"
		rm -f /tmp/image.bs /tmp/partmap.*
		return 1
	}

	if sw_same_layout; then
		v "Writing p1-p3 of /dev/$BOOTDEV"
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
	local n guid part start size partdev

	export_verity_bootdevice || return 1
	sync
	sw_read_image "$1"

	if [ "$UPGRADE_OPT_SAVE_PARTITIONS" = "1" ] && sw_same_layout; then
		# new GUIDs for p1-p3 (the UKI finds its rootfs by GUID); only the GPT changes
		v "Setting the new build's partition GUIDs"
		for n in 1 2 3; do
			guid="$(sw_gpt_ids /tmp/image.bs | awk -v n=$n '$2 == n { print $3 }')"
			[ -n "$guid" ] || { v "No GUID for p$n in the image"; return 1; }
			sfdisk -q --no-reread --no-tell-kernel --part-uuid "/dev/$BOOTDEV" $n "$guid" || return 1
		done
		while read part start size; do
			[ "$part" -le 3 ] || continue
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

	# boot entry for the new p1 GUID (superwrt-boot retries at the next boot)
	efi_ensure_bootentry 1 || v "Can't set the boot entry (efibootmgr): the firmware will use its own"
	return 0
}
