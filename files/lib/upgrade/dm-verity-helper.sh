# superwrt disk layout (README "Disk layout"): helpers for sysupgrade
# (/lib/upgrade/platform.sh), preinit (/lib/preinit/79_move_config) and
# /etc/init.d/superwrt-boot. Three partitions:
#   p1 kernel  ESP (FAT): \EFI\BOOT\BOOTX64.EFI (UKI); the settings backup
#   p2 rootfs  erofs, verified (dm-verity: / is /dev/dm-0), hash tree after it
#   p3 data    f2fs overlay, mounted by extroot (/etc/config/fstab)
# The running build's IDs (new on every image.sh run) are in
# superwrt-disk-ids.sh: SW_KERNEL_GUID, SW_ROOTFS_GUID, SW_DATA_GUID (its
# partition GUIDs) and SW_DATA_FSUUID (its overlay filesystem).
# Both files are in /lib/upgrade, so sysupgrade copies them into its RAM
# root; what runs there may only use the tools stage2 copies (no tr, head,
# readlink).

. /lib/upgrade/superwrt-disk-ids.sh

SW_EFI_PATH='\EFI\BOOT\BOOTX64.EFI'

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

# sw_gpt_ids DEV: "part <n> <guid>" lines (nothing without GPT); DEV can
# also be a file holding the start of a disk image
sw_gpt_ids() {
	local dev="$1"
	[ "$(dd if="$dev" bs=1 skip=512 count=8 2>/dev/null)" = "EFI PART" ] || return 0
	# partition entries: LBA 2.., 128 bytes each, unique GUID at +16
	dd if="$dev" bs=512 skip=2 count=32 2>/dev/null | hexdump -v -e '16/1 "%02x" "\n"' |
		awk "$sw_guid_awk"' (NR - 1) % 8 == 1 && $0 !~ /^0+$/ { print "part", (NR - 2) / 8 + 1, tolower(g($0)) }'
}

# sw_part_guid DEV N: partition N's GUID
sw_part_guid() {
	sw_gpt_ids "$1" | awk -v n="$2" '$2 == n { print $3 }'
}

# export_verity_bootdevice: the running build's disk (named after OpenWrt's
# export_bootdevice in common.sh, which doesn't find it: root= is
# /dev/dm-0). Its rootfs is the partition under /dev/dm-0 (the verified
# root), carrying the running build's rootfs GUID: p2 (p5 on an older A/B
# disk). Sets SW_DISK (e.g. sda, nvme0n1, mmcblk0), root_partnum (2 or 5),
# esp_partnum (the partition before it) and BOOTDEV_DISKSEQ (for
# export_partdevice in common.sh).
export_verity_bootdevice() {
	local s part disk="" pnum="" line DISKSEQ
	SW_DISK=
	# (shell only: sysupgrade's RAM root has no readlink)
	for s in /sys/block/dm-0/slaves/*; do
		part="${s##*/}"
		pnum="$(cat "/sys/class/block/$part/partition" 2>/dev/null)"
		case "$pnum" in 2|5) ;; *) continue ;; esac
		for s in /sys/block/*/"$part"; do
			[ -d "$s" ] || continue
			disk="${s%/*}"; disk="${disk##*/}"
		done
		break
	done
	[ -n "$disk" ] || { echo "superwrt: no p2 under /dev/dm-0 (not booted from the superwrt layout?)"; return 1; }
	[ "$(sw_part_guid "/dev/$disk" "$pnum")" = "$SW_ROOTFS_GUID" ] ||
		{ echo "superwrt: /dev/$disk p$pnum doesn't carry this build's rootfs GUID $SW_ROOTFS_GUID"; return 1; }
	root_partnum=$pnum esp_partnum=$((pnum - 1))
	while read line; do
		case "$line" in DISKSEQ=*) export -n "$line" ;; esac
	done < "/sys/class/block/$disk/uevent"
	SW_DISK="$disk"
	export BOOTDEV_DISKSEQ="$DISKSEQ"
	return 0
}

# sw_check_unique: each of the running build's IDs exactly once on all
# disks: its three partition GUIDs and its overlay's filesystem UUID. A
# second disk with the same IDs (a clone, a stick with the same image) could
# otherwise be taken at boot, by sysupgrade or by extroot.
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

# The boot entry (UEFI variable, efibootmgr): "superwrt", starting the UKI
# on the ESP, first in BootOrder. (The firmware's own entries for a disk or
# stick may pass a command line, which the UKI's stub uses instead of its
# own when Secure Boot is off; this one passes none.)

# sw_entry [LABEL]: the number of the entry labelled LABEL (default
# superwrt), e.g. 0004; empty if none
sw_entry() {
	efibootmgr 2>/dev/null | sed -n "s/^Boot\([0-9A-Fa-f]\{4\}\)\*\{0,1\} ${1:-superwrt}[[:space:]].*/\1/p" | sed -n 1p
}

# sw_ensure_entry N: the entry, pointing at partition N of SW_DISK by its
# number and current GUID (new with every build), first in BootOrder;
# (re)made if missing or stale (a build moving from the A/B layout's p4 to
# p1 keeps its GUID). The A/B layout's superwrt-a/-b entries are removed.
sw_ensure_entry() {
	local n="$1" guid e cur new old
	guid="$(sw_part_guid "/dev/$SW_DISK" "$n")"
	[ -n "$guid" ] || return 1
	e="$(sw_entry)"
	if [ -n "$e" ] && ! efibootmgr 2>/dev/null | grep "^Boot$e" | grep -qi "HD($n,GPT,$guid,"; then
		efibootmgr -q -b "$e" -B || return 1
		e=
	fi
	# -c puts the new entry first in BootOrder
	[ -n "$e" ] || efibootmgr -q -c -d "/dev/$SW_DISK" -p "$n" -L superwrt -l "$SW_EFI_PATH" || return 1
	e="$(sw_entry)"
	for old in superwrt-a superwrt-b; do
		old="$(sw_entry $old)"
		[ -n "$old" ] && efibootmgr -q -b "$old" -B
	done
	cur="$(efibootmgr 2>/dev/null | sed -n 's/^BootOrder: //p')"
	new="$(echo "$e,$cur" | awk -F, '{ for (i = 1; i <= NF; i++) if ($i != "" && !seen[toupper($i)]++) o = o (o == "" ? "" : ",") $i; print o }')"
	[ "$new" = "$cur" ] || efibootmgr -q -o "$new"
}
