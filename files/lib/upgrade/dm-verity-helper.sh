# dm-verity (README "Disk layout"): the running build's disk and UEFI boot entry,
# for sysupgrade, preinit and superwrt-boot. Only tools sysupgrade's RAM root has.
. /lib/upgrade/superwrt-disk-ids.sh

# export_verity_bootdevice: the disk under the verified root /dev/dm-0 (OpenWrt's
# export_bootdevice goes by root=): BOOTDEV and BOOTDEV_DISKSEQ (export_partdevice)
export_verity_bootdevice() {
	local p; BOOTDEV=
	for p in /sys/block/*/*/holders/dm-0; do
		[ -e "$p" ] || continue
		BOOTDEV=$(basename "${p%/*/holders/dm-0}")
	done
	[ -n "$BOOTDEV" ] || return 1
	export BOOTDEV_DISKSEQ="$(sed -n 's/^DISKSEQ=//p' "/sys/block/$BOOTDEV/uevent")"
}

# The boot entry "openwrt-uki" (efibootmgr)
efi_bootnum() { efibootmgr 2>/dev/null | sed -n 's/^Boot\([0-9A-F]\{4\}\)\*\{0,1\} openwrt-uki[[:space:]].*/\1/p'; }
# efi_ensure_bootentry N: "openwrt-uki" starts the UKI on partition N by its GUID (new with
# every build); remade in its BootOrder place if stale, added last if missing
efi_ensure_bootentry() {
	local guid bootnum order
	guid=$(sfdisk --part-uuid "/dev/$BOOTDEV" "$1" 2>/dev/null | awk '{ print tolower($0) }')
	[ -n "$guid" ] || return 1
	order=$(efibootmgr | sed -n 's/^BootOrder: //p')
	bootnum=$(efi_bootnum)
	if [ -z "$bootnum" ]; then                                # missing: add it, last in BootOrder
		efibootmgr -q -C -d "/dev/$BOOTDEV" -p "$1" -L openwrt-uki -l '\EFI\BOOT\BOOTX64.EFI' || return 1
		efibootmgr -q -o "${order:+$order,}$(efi_bootnum)"
		return
	fi
	if efibootmgr | grep "^Boot$bootnum" | grep -qi "HD($1,GPT,$guid,"; then
		return 0                                              # there and current
	fi
	# stale (a new build, a new GUID): remade under the same number. efibootmgr -B
	# also takes it out of BootOrder, so BootOrder is written back as it was
	efibootmgr -q -b "$bootnum" -B || return 1
	efibootmgr -q -C -b "$bootnum" -d "/dev/$BOOTDEV" -p "$1" -L openwrt-uki -l '\EFI\BOOT\BOOTX64.EFI' || return 1
	if [ -n "$order" ]; then
		efibootmgr -q -o "$order"
	fi
}
