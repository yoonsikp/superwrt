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

# The boot entry "superwrt", written straight into the UEFI variables (efivarfs)
EV=/sys/firmware/efi/efivars GV=8be4df61-93ca-11d2-aa0d-00e098032c8c
sw_hex() { hexdump -v -e '/1 "%02x"' "$@"; }                            # file -> hex
sw_le() { awk -v n="$1" -v b="$2" 'BEGIN { for (; b > 0; b--) { printf "%02x", n % 256; n = int(n / 256) } }'; }
sw_utf16() { printf '%s' "$1" | hexdump -v -e '/1 "%02x00"'; echo 0000; }  # "ab" -> 610062000000
sw_put() {                                                               # sw_put VAR HEX
	printf "$(echo "$2" | awk '{ h = "0123456789abcdef"; for (i = 1; i < length($0); i += 2)
		printf "\\%03o", (index(h, substr($0, i, 1)) - 1) * 16 + index(h, substr($0, i + 1, 1)) - 1 }')" > /tmp/sw.var
	dd if=/tmp/sw.var of="$EV/$1-$GV" bs="$(wc -c < /tmp/sw.var)" conv=notrunc 2>/dev/null; rm -f /tmp/sw.var
}
# sw_ensure_entry N: "superwrt" starts the UKI on partition N by its GUID (new with
# every build); rewritten in place if stale, added last in BootOrder if missing
sw_ensure_entry() {
	local q=/sys/block/$SW_DISK guid lbs p file desc want f n
	grep -q " $EV efivarfs " /proc/mounts || return 1
	guid=$(sfdisk --part-uuid "/dev/$SW_DISK" "$1" 2>/dev/null | awk -F- '{ g = tolower($0); split(g, x, "-")
		for (i = 7; i > 0; i -= 2) r = r substr(x[1], i, 2); for (i = 3; i > 0; i -= 2) r = r substr(x[2], i, 2)
		for (i = 3; i > 0; i -= 2) r = r substr(x[3], i, 2); print r x[4] x[5] }')
	[ -n "$guid" ] || return 1
	lbs=$(($(cat "$q/queue/logical_block_size") / 512)); p=$(grep -lx "$1" "$q"/*/partition); p=${p%/partition}; p=${p##*/}
	file=$(sw_utf16 '\EFI\BOOT\BOOTX64.EFI'); desc=$(sw_utf16 superwrt)
	want=0700000001000000$(sw_le $((42 + ${#file} / 2 + 4 + 4)) 2)$desc
	want=${want}0401$(sw_le 42 2)$(sw_le "$1" 4)$(sw_le $(($(cat "$q/$p/start") / lbs)) 8)$(sw_le $(($(cat "$q/$p/size") / lbs)) 8)${guid}0202
	want=${want}0404$(sw_le $((4 + ${#file} / 2)) 2)${file}7fff0400
	for f in "$EV"/Boot[0-9A-F][0-9A-F][0-9A-F][0-9A-F]-$GV; do
		[ -e "$f" ] && [ "$(sw_hex "$f" | cut -c21-$((20 + ${#desc})))" = "$desc" ] || continue
		[ "$(sw_hex "$f")" = "$want" ] && return 0
		n=${f##*/Boot}; sw_put "Boot${n%%-*}" "$want"; return       # same number: same BootOrder place
	done
	n=0; while [ -e "$EV/Boot$(printf %04X $n)-$GV" ]; do n=$((n + 1)); done
	sw_put "Boot$(printf %04X $n)" "$want" || return 1
	sw_put BootOrder "07000000$( [ -e "$EV/BootOrder-$GV" ] && sw_hex "$EV/BootOrder-$GV" | cut -c9-)$(sw_le $n 2)"
}
