# dm-verity (README "Disk layout") helpers for the running build's disk and UEFI boot entry
# The boot device is under the verified root (/dev/dm-0), the UEFI boot entry is "openwrt-uki"

# root_layout: "ram" (README "RAM layout": the root is in the UKI, ramroot.verity= on its command line) or "disk"
root_layout() { grep -q ' ramroot\.verity=' /proc/cmdline && echo ram || echo disk; }

# RAM layout: the boot disk is the one whose p1 has the GUID in ramroot.esp= (sysfs has no partition GUIDs)
export_verity_bootdevice() {
	local p d; BOOTDEV=
	if [ "$(root_layout)" = ram ]; then
		p=$(sed -n 's/.* ramroot\.esp=\([^ ]*\).*/\1/p' /proc/cmdline)
		for d in $(ls /sys/block | grep -v -e '^loop' -e '^dm-' -e '^zd'); do
			[ "$(sfdisk --part-uuid "/dev/$d" 1 2>/dev/null)" = "$p" ] && BOOTDEV=$d
		done
		[ -n "$BOOTDEV" ] || return 1
	else
	p=$(ls -d /sys/block/*/*/holders/dm-0 2>/dev/null); [ -n "$p" ] || return 1
	BOOTDEV=$(basename "${p%/*/holders/dm-0}")
	fi
	export BOOTDEV_DISKSEQ="$(sed -n 's/^DISKSEQ=//p' "/sys/block/$BOOTDEV/uevent")"
}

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
