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

# The boot entry "openwrt-uki" (efibootmgr; BootOrder kept as raw efivarfs bytes)
EFI_BOOTORDER=/sys/firmware/efi/efivars/BootOrder-8be4df61-93ca-11d2-aa0d-00e098032b8c
efi_bootnum() { efibootmgr 2>/dev/null | sed -n 's/^Boot\([0-9A-F]\{4\}\)\*\{0,1\} openwrt-uki[[:space:]].*/\1/p'; }
# efi_ensure_bootentry N: "openwrt-uki" starts the UKI on partition N by its GUID (new with
# every build); remade in its BootOrder place if stale, added last if missing
efi_ensure_bootentry() {
	local guid e
	guid=$(sfdisk --part-uuid "/dev/$BOOTDEV" "$1" 2>/dev/null | awk '{ print tolower($0) }')
	[ -n "$guid" ] || return 1
	e=$(efi_bootnum)
	[ -n "$e" ] && efibootmgr | grep "^Boot$e" | grep -qi "HD($1,GPT,$guid," && return 0
	cp "$EFI_BOOTORDER" /tmp/sw.order 2>/dev/null                    # efibootmgr -B changes BootOrder
	[ -z "$e" ] || efibootmgr -q -b "$e" -B || return 1
	efibootmgr -q -C ${e:+-b "$e"} -d "/dev/$BOOTDEV" -p "$1" -L openwrt-uki -l '\EFI\BOOT\BOOTX64.EFI' || return 1
	if [ -n "$e" ] && [ -s /tmp/sw.order ]; then           # the same number, back in its place
		dd if=/tmp/sw.order of="$EFI_BOOTORDER" bs="$(wc -c < /tmp/sw.order)" conv=notrunc 2>/dev/null
	else
		e=$(efibootmgr | sed -n 's/^BootOrder: //p'); efibootmgr -q -o "${e:+$e,}$(efi_bootnum)"
	fi
	rm -f /tmp/sw.order
}
