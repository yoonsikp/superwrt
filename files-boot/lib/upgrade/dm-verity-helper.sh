# Boot disk and UEFI boot entry helpers (README "Disk Layout"), for both layouts:
#   disk: p1 UKI, p2 erofs + hash tree (/dev/dm-0 over p2), p3 f2fs overlay
#   ram:  p1 UKI with the erofs in its initramfs (/dev/dm-0 over a loop device
#         in RAM), p2 ZFS pool with the overlay
# The UEFI boot entry is "openwrt-uki" in both.

# sw_layout: "ram" or "disk", from the running UKI's command line
sw_layout() {
	case " $(cat /proc/cmdline) " in
		*" sw.verity="*) echo ram ;;
		*) echo disk ;;
	esac
}

# export_bootdevice: BOOTDEV (e.g. sda) and BOOTDEV_DISKSEQ of the disk this build booted from.
# disk: the disk under the verified root (/dev/dm-0 holds its p2).
# ram: the disk whose p1 has the GUID in sw.esp= (the UKI's command line, set per build);
#      read from each disk's GPT with sfdisk (sysfs has no partition GUIDs)
export_bootdevice() {
	local p d guid
	BOOTDEV=
	if [ "$(sw_layout)" = disk ]; then
		p=$(ls -d /sys/block/*/*/holders/dm-0 2>/dev/null); [ -n "$p" ] || return 1
		BOOTDEV=$(basename "${p%/*/holders/dm-0}")
	else
		guid=$(for p in $(cat /proc/cmdline); do case $p in sw.esp=*) echo "${p#sw.esp=}" ;; esac; done | tr A-F a-f)
		[ -n "$guid" ] || return 1
		for p in /sys/block/*; do
			d=${p##*/}
			case $d in loop*|dm-*|ram*|zram*|zd*|sr*|nbd*) continue ;; esac
			[ -e "/sys/block/$d/${d}1" ] || [ -e "/sys/block/$d/${d}p1" ] || continue
			[ "$(sfdisk --part-uuid "/dev/$d" 1 2>/dev/null | tr A-F a-f)" = "$guid" ] || continue
			BOOTDEV=$d
			break
		done
		[ -n "$BOOTDEV" ] || return 1
	fi
	export BOOTDEV
	export BOOTDEV_DISKSEQ="$(sed -n 's/^DISKSEQ=//p' "/sys/block/$BOOTDEV/uevent")"
}

# the name the boot-entry instructions and older scripts use; both layouts
export_verity_bootdevice() { export_bootdevice; }

# efibootmgr: "Boot0006* openwrt-uki<TAB>HD(...)"; the tab ends the name (which may have spaces)
EFI_TAB=$(printf '\t')
efi_bootnum() { efibootmgr 2>/dev/null | sed -n "s/^Boot\([0-9A-F]\{4\}\)\*\{0,1\} openwrt-uki$EFI_TAB.*/\1/p" | sed -n 1p; }

efi_ensure_bootentry() {
	local guid bootslot order
	guid=$(sfdisk --part-uuid "/dev/$BOOTDEV" "$1" 2>/dev/null); [ -n "$guid" ] || return 1
	bootslot=$(efi_bootnum)
	if [ -z "$bootslot" ]; then   # entry missing: add it (first in BootOrder)
		efibootmgr -q -c -d "/dev/$BOOTDEV" -p "$1" -L openwrt-uki -l '\EFI\BOOT\BOOTX64.EFI' || return 1
		return 0
	fi

	# entry is current, return
	efibootmgr 2>/dev/null | grep -qi "^Boot$bootslot\*\{0,1\} openwrt-uki${EFI_TAB}HD($1,GPT,$guid," && return 0

	# stale entry (a new build, a new GUID), restore BootOrder at the end
	order=$(efibootmgr 2>/dev/null | sed -n 's/^BootOrder: //p')
	efibootmgr -q -b "$bootslot" -B || return 1
	efibootmgr -q -C -b "$bootslot" -d "/dev/$BOOTDEV" -p "$1" -L openwrt-uki -l '\EFI\BOOT\BOOTX64.EFI' || return 1
	[ -z "$order" ] || efibootmgr -q -o "$order"
}
