# superwrt: replaces OpenWrt's x86 platform.sh for the superwrt A/B disk
# layout (README "Disk layout"; helpers in superwrt-disk.sh). The image is
# the whole disk with both slots: the build in slot A (p1-p3), slot B
# (p4-p6) empty. An upgrade writes the image's slot A into the slot that
# isn't running and boots it once; the partition table stays as it is:
# - the running slot is the one under the verified root (/dev/dm-0)
# - the target slot's partitions get the new build's GUIDs (sfdisk), then
#   the image's p1-p3 are written into them; the settings backup goes into
#   the target's ESP; its boot entry is (re)made and set as BootNext
#   (efibootmgr). The running slot stays first in BootOrder until the new
#   one has booted (/etc/init.d/superwrt-slot), so any failed boot comes
#   back to it
# - sysupgrade stops before writing anything if the image's build is
#   already on a disk (same IDs), or if one of the running build's IDs is
#   on more than one disk (a clone, a stick)
# - a different partition layout (image.sh -r/-d, or the old GRUB layout)
#   or sysupgrade -p: the whole image is written, and the other slot and
#   both overlays are replaced (asks first; the settings backup comes back)
# - no GRUB: the firmware starts the UKI on the ESP

RAMFS_COPY_BIN='sfdisk efibootmgr'

. /lib/upgrade/superwrt-disk.sh

# sw_read_image IMAGE: the image's GPT and partition table into
# /tmp/image.bs and /tmp/partmap.image ("N start size", sectors)
sw_read_image() {
	get_image_dd "$1" of=/tmp/image.bs count=63 bs=512b
	get_partitions /tmp/image.bs image
}

# sw_same_layout: the disk has the image's partition table (after
# sw_read_image and sw_boot_disk)
sw_same_layout() {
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
	sw_boot_disk || return 1
	sw_read_image "$1"

	# The image's build must not be on any disk yet: its IDs would be there
	# twice (built once, installed twice). Build a new image instead.
	for id in $(sw_gpt_ids /tmp/image.bs | awk '$2 <= 3 { print $3 }'); do
		for d in $(sw_disks); do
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
		v "Writing into slot $SW_OTHER (running: slot $SW_SLOT)"
	else
		v "Partition layout has changed. Full image will be written: both slots and their overlays are replaced (the settings backup still comes back)."
		ask_bool 0 "Abort" && exit 1
	fi
	rm -f /tmp/image.bs /tmp/partmap.*
	return 0
}

platform_copy_config() {
	local partdev

	[ -n "$SW_TARGET_BASE" ] && export_partdevice partdev $((SW_TARGET_BASE + 1)) || return 0
	mount -t vfat -o rw,noatime "/dev/$partdev" /mnt
	cp -af "$UPGRADE_BACKUP" "/mnt/$BACKUP_FILE"
	umount /mnt
}

# sw_write_slot IMAGE: write the image's slot A (p1-p3) into the other slot
sw_write_slot() {
	local image="$1" base=$SW_OTHER_BASE n part start size partdev guid

	# The slot's partitions get the new build's GUIDs: the new UKI finds its
	# rootfs by GUID, extroot its overlay by filesystem UUID (written with
	# the overlay below). Only the GPT changes; the kernel needn't know.
	v "Setting the new build's partition GUIDs on slot $SW_OTHER"
	for n in 1 2 3; do
		guid="$(sw_part_guid /tmp/image.bs $n)"
		[ -n "$guid" ] || { v "No GUID for p$n in the image"; return 1; }
		sfdisk -q --no-reread --no-tell-kernel --part-uuid "/dev/$SW_DISK" $((base + n)) "$guid" || return 1
	done

	while read part start size; do
		[ "$part" -le 3 ] || continue
		export_partdevice partdev $((base + part)) || { v "Unable to find partition $((base + part)) device"; return 1; }
		v "Writing image p$part to /dev/$partdev..."
		get_image_dd "$image" of="/dev/$partdev" ibs=512 obs=1M skip="$start" count="$size" conv=fsync
	done < /tmp/partmap.image
	sync

	# Boot entries: both slots, the running one stays first; the new one
	# is started once (BootNext)
	sw_ensure_entry "$SW_OTHER" "$base" &&
	sw_ensure_entry "$SW_SLOT" "$SW_BASE" &&
	sw_set_order "$SW_SLOT" "$SW_OTHER" &&
	efibootmgr -q -n "$(sw_entry "$SW_OTHER")" || {
		v "Can't set the boot entries (efibootmgr): slot $SW_OTHER is written but won't be started"
		return 1
	}
	SW_TARGET_BASE=$base
	v "Slot $SW_OTHER will be started once on the next boot; it becomes the default when it has booted"
}

platform_do_upgrade() {
	local rc e

	sw_boot_disk || return 1
	sync
	sw_read_image "$1"

	if [ "$UPGRADE_OPT_SAVE_PARTITIONS" = "1" ] && sw_same_layout; then
		sw_write_slot "$1"
		rc=$?
		rm -f /tmp/image.bs /tmp/partmap.*
		return $rc
	fi

	# The whole image: the build in slot A, slot B empty
	rm -f /tmp/image.bs /tmp/partmap.*
	get_image_dd "$1" of="/dev/$SW_DISK" bs=4096 conv=fsync
	# Separate removal and addition is necessary; otherwise, partition 1
	# will be missing if it overlaps with the old partition 2
	partx -d - "/dev/$SW_DISK"
	partx -a - "/dev/$SW_DISK"
	SW_TARGET_BASE=0
	# Slot B is empty now: drop its entry, slot A first
	e="$(sw_entry b)"; [ -n "$e" ] && efibootmgr -q -b "$e" -B
	sw_ensure_entry a 0 && sw_set_order a
	return 0
}
