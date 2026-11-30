# superwrt (README "Disk layout"): the running build's disk and UEFI boot entry,
# for sysupgrade, preinit and superwrt-boot. Only tools sysupgrade's RAM root has.
. /lib/upgrade/superwrt-disk-ids.sh

# export_verity_bootdevice: the disk under the verified root /dev/dm-0 (OpenWrt's
# export_bootdevice goes by root=): SW_DISK and BOOTDEV_DISKSEQ (export_partdevice)
export_verity_bootdevice() {
	local p; SW_DISK=
	for p in /sys/block/*/*/holders/dm-0; do
		[ -e "$p" ] || continue
		SW_DISK=$(basename "${p%/*/holders/dm-0}")
	done
	[ -n "$SW_DISK" ] || return 1
	export BOOTDEV_DISKSEQ="$(sed -n 's/^DISKSEQ=//p' "/sys/block/$SW_DISK/uevent")"
}

sw_entry() { efibootmgr 2>/dev/null | sed -n 's/^Boot\([0-9A-F]\{4\}\)\*\{0,1\} superwrt[[:space:]].*/\1/p'; }
# sw_ensure_entry N: "superwrt" starts the UKI on partition N by its GUID (new with
# every build); remade in its BootOrder place if stale, added last if missing
sw_ensure_entry() {
	local guid e order new
	guid=$(sfdisk --part-uuid "/dev/$SW_DISK" "$1" 2>/dev/null | awk '{ print tolower($0) }'); e=$(sw_entry)
	[ -n "$guid" ] || return 1
	[ -n "$e" ] && efibootmgr | grep "^Boot$e" | grep -qi "HD($1,GPT,$guid," && return 0
	order=$(efibootmgr | sed -n 's/^BootOrder: //p'); [ -z "$e" ] || efibootmgr -q -b "$e" -B || return 1
	efibootmgr -q -C -d "/dev/$SW_DISK" -p "$1" -L superwrt -l '\EFI\BOOT\BOOTX64.EFI' || return 1  # -C: BootOrder as is
	new=$(sw_entry)
	efibootmgr -q -o "$(echo "$order" | awk -F, -v o="$e" -v n="$new" '{ for (i = 1; i <= NF; i++) { if ($i == o) { $i = n; f = 1 } s = s (s == "" ? "" : ",") $i } print f ? s : s (s == "" ? "" : ",") n }')"
}
