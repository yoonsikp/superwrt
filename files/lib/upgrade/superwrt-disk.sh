# superwrt disk layout (README "Disk layout"): helpers for sysupgrade
# (/lib/upgrade/platform.sh) and preinit (/lib/preinit/79_move_config).
#   p1 kernel       ESP (FAT): \EFI\BOOT\BOOTX64.EFI (UKI); settings backup
#   p2 rootfs       squashfs, verified (dm-verity: / is /dev/dm-0), hash tree
#                   right after it
#   p3 rootfs_data  f2fs overlay, mounted by extroot (/etc/config/fstab)
# The box's fixed IDs (image.sh -b) are in superwrt-disk-ids.sh: SW_DISK_GUID,
# SW_P1_GUID, SW_P2_GUID, SW_P3_GUID, SW_P3_FSUUID. Both files are in
# /lib/upgrade, so sysupgrade copies them into its RAM root.

. /lib/upgrade/superwrt-disk-ids.sh

# GPT GUIDs are stored mixed-endian: print 16 bytes (32 hex chars) as a GUID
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

# sw_gpt_ids DEV: "disk <guid>" and "part <n> <guid>" lines (nothing without GPT)
sw_gpt_ids() {
	local dev="$1"
	[ "$(dd if="$dev" bs=1 skip=512 count=8 2>/dev/null)" = "EFI PART" ] || return 0
	dd if="$dev" bs=1 skip=568 count=16 2>/dev/null | hexdump -v -e '16/1 "%02x" "\n"' |
		awk "$sw_guid_awk"' { print "disk", tolower(g($0)) }'
	# partition entries: LBA 2.., 128 bytes each, unique GUID at +16
	dd if="$dev" bs=512 skip=2 count=32 2>/dev/null | hexdump -v -e '16/1 "%02x" "\n"' |
		awk "$sw_guid_awk"' (NR - 1) % 8 == 1 && $0 !~ /^0+$/ { print "part", (NR - 2) / 8 + 1, tolower(g($0)) }'
}

# sw_boot_disk: the disk the running system booted from: the disk of the
# partition under /dev/dm-0 (the verified root, p2), which must carry this
# box's disk GUID. Sets SW_DISK (e.g. sda, nvme0n1) and BOOTDEV_DISKSEQ (for
# export_partdevice in common.sh).
sw_boot_disk() {
	local s part disk line DISKSEQ
	SW_DISK=
	# (shell only: sysupgrade's RAM root has no readlink)
	for s in /sys/block/dm-0/slaves/*; do
		part="${s##*/}"
		[ "$(cat "/sys/class/block/$part/partition" 2>/dev/null)" = 2 ] || continue
		for s in /sys/block/*/"$part"; do
			[ -d "$s" ] || continue
			disk="${s%/*}"; disk="${disk##*/}"
		done
		break
	done
	[ -n "$disk" ] || { echo "superwrt: no p2 under /dev/dm-0 (not booted from the superwrt layout?)"; return 1; }
	sw_gpt_ids "/dev/$disk" | grep -qx "disk $SW_DISK_GUID" ||
		{ echo "superwrt: /dev/$disk doesn't carry this box's disk GUID $SW_DISK_GUID"; return 1; }
	while read line; do
		case "$line" in DISKSEQ=*) export -n "$line" ;; esac
	done < "/sys/class/block/$disk/uevent"
	SW_DISK="$disk"
	export BOOTDEV_DISKSEQ="$DISKSEQ"
	return 0
}

# sw_check_unique: each of this box's IDs exactly once on all disks: the disk
# GUID, the three partition GUIDs and p3's filesystem UUID. A second disk with
# the same IDs (a clone, a stick with this box's image) could otherwise be
# taken for the boot disk at boot, by sysupgrade or by extroot.
sw_check_unique() {
	local d ids all="" id n bad=0
	for d in $(sw_disks); do
		ids="$(sw_gpt_ids "/dev/$d")"
		[ -n "$ids" ] && all="$all$(echo "$ids" | sed "s|\$| /dev/$d|")
"
	done
	for id in "disk $SW_DISK_GUID" "$SW_P1_GUID" "$SW_P2_GUID" "$SW_P3_GUID"; do
		n="$(printf '%s' "$all" | grep -c -- "$id")"
		[ "$n" = 1 ] && continue
		echo "superwrt: $id found $n times:"; printf '%s' "$all" | grep -- "$id" | sed 's/^/  /'
		bad=1
	done
	if command -v block >/dev/null; then
		n="$(block info 2>/dev/null | grep -ci "UUID=\"$SW_P3_FSUUID\"")"
		[ "$n" = 1 ] || { echo "superwrt: p3 filesystem UUID $SW_P3_FSUUID found $n times:"; block info | grep -i "$SW_P3_FSUUID" | sed 's/^/  /'; bad=1; }
	fi
	return $bad
}
