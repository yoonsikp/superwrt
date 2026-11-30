# superwrt (README "Disk layout"): the running build's disk and UEFI boot entry,
# for sysupgrade, preinit and superwrt-boot. Only tools sysupgrade's RAM root has.
. /lib/upgrade/superwrt-disk-ids.sh

# export_verity_bootdevice: the disk under the verified root /dev/dm-0 (OpenWrt's
# export_bootdevice goes by root=): SW_DISK, root_partnum, esp_partnum, BOOTDEV_DISKSEQ
export_verity_bootdevice() {
	local p line DISKSEQ; SW_DISK=
	for p in /sys/block/*/*/holders/dm-0; do
		[ -e "$p" ] || continue
		p=${p%/holders/dm-0}; SW_DISK=${p%/*}; SW_DISK=${SW_DISK##*/}
		root_partnum=$(cat "$p/partition"); esp_partnum=$((root_partnum - 1))
	done
	[ -n "$SW_DISK" ] || return 1
	while read line; do case "$line" in DISKSEQ=*) export -n "$line" ;; esac; done < "/sys/block/$SW_DISK/uevent"
	export BOOTDEV_DISKSEQ="$DISKSEQ"
}

sw_entry() { efibootmgr 2>/dev/null | sed -n 's/^Boot\([0-9A-F]\{4\}\)\*\{0,1\} superwrt[[:space:]].*/\1/p'; }
# sw_ensure_entry N: "superwrt" starts the UKI on partition N by its GUID, first in BootOrder
sw_ensure_entry() {
	local guid e order
	guid=$(sfdisk --part-uuid "/dev/$SW_DISK" "$1" 2>/dev/null | awk '{ print tolower($0) }'); e=$(sw_entry)
	[ -n "$guid" ] || return 1
	if [ -n "$e" ] && ! efibootmgr | grep "^Boot$e" | grep -qi "HD($1,GPT,$guid,"; then efibootmgr -q -b "$e" -B || return 1; e=; fi
	[ -n "$e" ] || { efibootmgr -q -c -d "/dev/$SW_DISK" -p "$1" -L superwrt -l '\EFI\BOOT\BOOTX64.EFI'; return; }  # -c: first
	order=$(efibootmgr | sed -n 's/^BootOrder: //p'); case "$order" in "$e"|"$e",*) return 0 ;; esac
	efibootmgr -q -o "$(echo "$order" | awk -F, -v e="$e" '{ o = e; for (i = 1; i <= NF; i++) if ($i != e) o = o "," $i; print o }')"
}
