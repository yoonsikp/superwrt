# superwrt: replaces OpenWrt's x86 platform.sh for the superwrt disk layout
# (README "Disk layout"; helpers in dm-verity-helper.sh). The image is the
# whole disk: p1 (ESP with the UKI), p2 (verified rootfs), p3 (overlay).
# - same layout (the disk's p1-p3 as in the image): p1-p3 get the new
#   build's GUIDs (sfdisk), then the image's p1-p3 are written into them;
#   other partitions on the disk (p4 and up) stay as they are
# - a different layout (image.sh -r/-d, an older A/B or GRUB disk) or
#   sysupgrade -p: the whole image is written (asks first)
# - either way the settings backup goes onto the new p1, and the boot entry
#   is remade for the new p1 (efibootmgr)
# - sysupgrade stops before writing anything if the image's build is on
#   another disk, or if one of the running build's IDs is on more than one
#   disk (a clone, a stick)
# - no GRUB: the firmware starts the UKI on the ESP. No fallback: a build
#   that doesn't boot needs the image written again from another system.

RAMFS_COPY_BIN='sfdisk efibootmgr'

. /lib/upgrade/dm-verity-helper.sh

# sw_read_image IMAGE: the image's GPT and partition table into
# /tmp/image.bs and /tmp/partmap.image ("N start size", sectors)
sw_read_image() {
	get_image_dd "$1" of=/tmp/image.bs count=63 bs=512b
	get_partitions /tmp/image.bs image
}

# sw_same_layout: the build runs from p2 and the disk's p1-p3 are the
# image's (after sw_read_image and export_verity_bootdevice)
sw_same_layout() {
	[ "$root_partnum" = 2 ] || return 1
	get_partitions "/dev/$SW_DISK" bootdisk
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

	# The image's build must not be on another disk: its IDs would be there
	# twice (built once, installed twice). Build a new image instead.
	for id in $(sw_gpt_ids /tmp/image.bs | awk '{ print $3 }'); do
		for d in $(sw_disks); do
			[ "$d" = "$SW_DISK" ] && continue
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
		v "Writing p1-p3 of /dev/$SW_DISK"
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
		# p1-p3 get the new build's GUIDs: the new UKI finds its rootfs by
		# GUID, extroot its overlay by filesystem UUID (written with it).
		# Only the GPT changes; the kernel needn't know.
		v "Setting the new build's partition GUIDs"
		for n in 1 2 3; do
			guid="$(sw_part_guid /tmp/image.bs $n)"
			[ -n "$guid" ] || { v "No GUID for p$n in the image"; return 1; }
			sfdisk -q --no-reread --no-tell-kernel --part-uuid "/dev/$SW_DISK" $n "$guid" || return 1
		done
		while read part start size; do
			[ "$part" -le 3 ] || continue
			export_partdevice partdev "$part" || { v "Unable to find partition $part device"; return 1; }
			v "Writing image p$part to /dev/$partdev..."
			get_image_dd "$1" of="/dev/$partdev" ibs=512 obs=1M skip="$start" count="$size" conv=fsync
		done < /tmp/partmap.image
	else
		v "Writing the whole image to /dev/$SW_DISK..."
		get_image_dd "$1" of="/dev/$SW_DISK" bs=4096 conv=fsync
		# Separate removal and addition is necessary; otherwise, partition 1
		# will be missing if it overlaps with the old partition 2
		partx -d - "/dev/$SW_DISK"
		partx -a - "/dev/$SW_DISK"
	fi
	rm -f /tmp/image.bs /tmp/partmap.*
	sync

	# The boot entry for the new p1 (its GUID is new); without it the
	# firmware falls back to its own entries (/etc/init.d/superwrt-boot
	# makes it again at the end of the next boot that gets there)
	sw_ensure_entry 1 || v "Can't set the boot entry (efibootmgr): the firmware will use its own"
	return 0
}
