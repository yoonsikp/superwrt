# dm-verity (README "Disk layout") helpers for the running build's disk and UEFI boot entry

# export_verity_bootdevice: the disk under the verified root /dev/dm-0
export_verity_bootdevice() {
	local p; BOOTDEV=
	p=$(ls -d /sys/block/*/*/holders/dm-0 2>/dev/null)       # the partition holding dm-0
	[ -n "$p" ] || return 1
	BOOTDEV=$(basename "${p%/*/holders/dm-0}")
	export BOOTDEV_DISKSEQ="$(sed -n 's/^DISKSEQ=//p' "/sys/block/$BOOTDEV/uevent")"
}

# The UEFI boot entry "openwrt-uki"
efi_bootnum() { efibootmgr 2>/dev/null | sed -n 's/^Boot\([0-9A-F]\{4\}\)\*\{0,1\} openwrt-uki[[:space:]].*/\1/p'; }

efi_ensure_bootentry() {
	local guid bootslot order
	guid=$(sfdisk --part-uuid "/dev/$BOOTDEV" "$1" 2>/dev/null)     # compared with grep -i
	[ -n "$guid" ] || return 1
	bootslot=$(efi_bootnum)
	if [ -z "$bootslot" ]; then                               # missing: add it (-c: first in BootOrder)
		efibootmgr -q -c -d "/dev/$BOOTDEV" -p "$1" -L openwrt-uki -l '\EFI\BOOT\BOOTX64.EFI' || return 1
		return 0
	fi
	if efibootmgr | grep "^Boot$bootslot" | grep -qi "HD($1,GPT,$guid,"; then
		return 0                                              # there and current
	fi
	# stale (a new build, a new GUID): remade under the same number, in its place.
	# efibootmgr -B also takes it out of BootOrder, so BootOrder is written back as it was
	order=$(efibootmgr | sed -n 's/^BootOrder: //p')
	efibootmgr -q -b "$bootslot" -B || return 1
	efibootmgr -q -C -b "$bootslot" -d "/dev/$BOOTDEV" -p "$1" -L openwrt-uki -l '\EFI\BOOT\BOOTX64.EFI' || return 1
	if [ -n "$order" ]; then
		efibootmgr -q -o "$order"
	fi
}
