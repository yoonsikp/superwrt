# superwrt sysupgrade (README "Disk layout"): same layout writes p1-p3 (p4+ kept), else the whole disk (asks first)
# RAM layout: p1 of another boot disk (or of this one, with one disk), tried once with BootNext;
# p2 (the overlay pool) is kept, the settings backup goes into the new build's dataset
# No GRUB (the firmware starts the UKI on p1), no fallback

RAMFS_COPY_BIN='sfdisk efibootmgr zfs zpool mount.zfs tr readlink head'   # stage 2's RAM root has none of these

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
		sed -i '/^ *1 /!d' /tmp/partmap.image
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

# try_disks POOL: boot disks the new build can be tried on: not this one, not marked noboot
try_disks() {
	local d nb=" $(zprop noboot "$1") "
	for d in $(pool_disks "$1"); do
		[ "$d" != "$BOOTDEV" ] && case $nb in *" $(p2_of "$d") "*) ;; *) echo "$d" ;; esac
	done
}

# settings_first IMAGE POOL: a new dataset for the image's build, with the settings backup, before
# anything is written (the new build must never start without them). A dataset of that build from
# before (running, or a rollback) becomes build-...-old, removed by bootorder once a build has booted
settings_first() {
	local start size ds r
	read -r _ start size < /tmp/partmap.image
	ds=$(get_image_dd "$1" ibs=512 skip="$start" count="$size" 2>/dev/null | grep -ao 'ramroot\.verity=[0-9]*:[0-9a-f]\{12\}' | head -n1 | cut -d: -f2)
	[ -n "$ds" ] || return 1
	ds=$2/overlay/build-$ds
	! zfs list "$ds" >/dev/null 2>&1 || { zfs destroy -r "$ds-old" 2>/dev/null; zfs rename "$ds" "$ds-old"; } &&
		zfs create -o mountpoint=legacy "$ds" && mount.zfs "$ds" /mnt && mkdir -p /mnt/upper &&
		{ [ -z "$UPGRADE_BACKUP" ] || cp -af "$UPGRADE_BACKUP" "/mnt/upper/$BACKUP_FILE"; } && sync
	r=$?; umount /mnt 2>/dev/null; return $r
}

# esp_files IMAGE START SIZE PARTDEV: the image's ESP files onto that ESP, each written beside the
# old one and renamed over it; not the raw partition (no fresh-install, nothing else touched)
esp_files() {
	local f r
	get_image_dd "$1" of=/tmp/esp-new.img ibs=512 skip="$2" count="$3" && mkdir -p /tmp/esp-new &&
		mount -t vfat -o ro,loop /tmp/esp-new.img /tmp/esp-new || return 1
	mount -t vfat -o rw,noatime "/dev/$4" /mnt || { umount /tmp/esp-new; return 1; }
	(cd /tmp/esp-new && find . -type f ! -name fresh-install) | while read -r f; do
		mkdir -p "/mnt/${f%/*}" && cp "/tmp/esp-new/$f" "/mnt/$f.new" && sync && mv -f "/mnt/$f.new" "/mnt/$f" || exit 1
	done
	r=$?; sync; umount /mnt; umount /tmp/esp-new; rm -f /tmp/esp-new.img; return $r
}

platform_copy_config() {
	local partdev

	[ "$(root_layout)" = ram ] && return 0   # done by settings_first
	export_partdevice partdev 1 || return 0
	mount -t vfat -o rw,noatime "/dev/$partdev" /mnt
	cp -af "$UPGRADE_BACKUP" "/mnt/$BACKUP_FILE"
	umount /mnt
}

platform_do_upgrade() {
	local n guid part start size partdev parts="1 2 3" old pool

	export_verity_bootdevice || { v "Can't find the boot disk: nothing written"; return 1; }
	if [ "$(root_layout)" = ram ]; then
		export_partdevice partdev 2 && pool=$(overlay_pool "$partdev") && [ -n "$pool" ] || return 1
		load_partitions "$1" || return 1
		# a boot disk with this image's ESP GUID already (no two ESPs may share it), else another one
		guid=$(sfdisk --part-uuid /tmp/image.bs 1 | tr A-F a-f)
		parts=1 old=$(booted_esp) n=$(for n in $(pool_disks "$pool"); do [ "$(esp_of "$n")" != "$guid" ] || echo "$n"; done)
		[ -n "$n" ] || n=$(oldest_disk $(try_disks "$pool"))
		if [ -z "$n" ] || [ "$n" = "$BOOTDEV" ]; then
			v "No other boot disk to try the new build on (or it's this image): writing this disk's ESP in place (a power loss now leaves it unbootable)"
		else
			old=$(esp_of "$n"); use_disk "$n"
		fi
	fi
	sync
	load_partitions "$1" || return 1
	get_partitions "/dev/$BOOTDEV" bootdisk

	if [ "$parts" = 1 ]; then
		sed -i '/^ *1 /!d' /tmp/partmap.image
		[ -z "$(grep -F -x -v -f /tmp/partmap.bootdisk /tmp/partmap.image)" ] ||
			{ v "p1 of /dev/$BOOTDEV differs from the image's: nothing written"; return 1; }
		settings_first "$1" "$pool" ||
			{ v "Can't put the settings backup into the new build's dataset: nothing written"; return 1; }
	fi
	if [ "$parts" = 1 ] || { [ "$UPGRADE_OPT_SAVE_PARTITIONS" = "1" ] && [ -z "$(grep -F -x -v -f /tmp/partmap.bootdisk /tmp/partmap.image)" ]; }; then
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
			if [ "$parts" = 1 ]; then
				v "Writing the image's ESP files to /dev/$partdev..."
				esp_files "$1" "$start" "$size" "$partdev" || { v "Writing the ESP files failed"; return 1; }
			else
				v "Writing image p$part to /dev/$partdev..."
				get_image_dd "$1" of="/dev/$partdev" ibs=512 obs=1M skip="$start" count="$size" conv=fsync
			fi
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
		# never copied (esp_files); one left from an interrupted first boot goes too
		export_partdevice partdev 1 && mount -t vfat "/dev/$partdev" /mnt && rm -f /mnt/fresh-install && umount /mnt
		efi_try_once "$old" && zfs set "org.openwrt:trial=$(esp_of "$BOOTDEV"):1" "$pool" ||
			v "Can't set the boot entry (efibootmgr): the new build isn't tried"
	else
		efi_ensure_bootentry 1 || v "Can't set the boot entry (efibootmgr)"
	fi
	return 0
}
