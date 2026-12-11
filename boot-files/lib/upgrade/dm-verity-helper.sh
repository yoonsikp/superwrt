# dm-verity (README "Disk layout") helpers for the running build's disk and UEFI boot entry
# The boot device is under the verified root (/dev/dm-0), the UEFI boot entry is "openwrt-uki"

# root_layout: "ram" (README "RAM layout": the root is in the UKI) or "disk"
root_layout() { grep -q ' ramroot\.verity=' /proc/cmdline && echo ram || echo disk; }

# ESP GUID of the running UKI (systemd-stub sets LoaderDevicePartUUID)
booted_esp() { tail -c +5 /sys/firmware/efi/efivars/LoaderDevicePartUUID-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f | tr -d '\0' | tr A-F a-f; }

# disk_of PARTUUID: the disk with that partition, via /dev/disk/by-partuuid (openzfs hotplug)
disk_of() { local p; p=$(readlink "/dev/disk/by-partuuid/$1") && basename "$(readlink -f "/sys/class/block/${p##*/}/..")"; }

export_verity_bootdevice() {
	local p; BOOTDEV=
	if [ "$(root_layout)" = ram ]; then
		BOOTDEV=$(disk_of "$(booted_esp)") || return 1
	else
	p=$(ls -d /sys/block/*/*/holders/dm-0 2>/dev/null); [ -n "$p" ] || return 1
	BOOTDEV=$(basename "${p%/*/holders/dm-0}")
	fi
	use_disk "$BOOTDEV"
}

# use_disk DISK: export_partdevice (common.sh) then finds DISK's partitions
use_disk() { BOOTDEV=$1; export BOOTDEV_DISKSEQ="$(sed -n 's/^DISKSEQ=//p' "/sys/block/$1/uevent")"; }

# efibootmgr: "Boot0006* openwrt-uki<TAB>HD(...)"; the tab ends the name (which may have spaces)
EFI_TAB=$(printf '\t')
EFI_LOADER='\EFI\BOOT\superwrt.efi'
efi_bootnum() { efibootmgr 2>/dev/null | sed -n "s/^Boot\([0-9A-F]\{4\}\)\*\{0,1\} openwrt-uki$EFI_TAB.*/\1/p" | sed -n 1p; }

efi_ensure_bootentry() {
	local guid bootslot order
	guid=$(sfdisk --part-uuid "/dev/$BOOTDEV" "$1" 2>/dev/null); [ -n "$guid" ] || return 1
	bootslot=$(efi_bootnum)
	if [ -z "$bootslot" ]; then   # entry missing: add it (first in BootOrder)
		efibootmgr -q -c -d "/dev/$BOOTDEV" -p "$1" -L openwrt-uki -l "$EFI_LOADER" || return 1
		return 0
	fi
	
	# entry is current, return
	efibootmgr 2>/dev/null | grep -i "^Boot$bootslot\*\{0,1\} openwrt-uki${EFI_TAB}HD($1,GPT,$guid," |
		grep -qiF 'superwrt.efi' && return 0

	# stale entry (a new build, a new GUID), restore BootOrder at the end
	order=$(efibootmgr 2>/dev/null | sed -n 's/^BootOrder: //p')
	efibootmgr -q -b "$bootslot" -B || return 1          
	efibootmgr -q -C -b "$bootslot" -d "/dev/$BOOTDEV" -p "$1" -L openwrt-uki -l "$EFI_LOADER" || return 1
	[ -z "$order" ] || efibootmgr -q -o "$order"
}

# RAM layout: the boot disks are the disks of the overlay pool's ONLINE members (the pool is
# the one with the boot disk's p2; ZFS keeps its members on the disks, not in the firmware)
overlay_pool() { local p; for p in $(zpool list -H -o name); do zpool status -P -L "$p" | grep -q "/dev/$1[[:space:]]" && echo "$p"; done; }
pool_members() {   # disks with a p2 ONLINE in the pool
	zpool status -P -L "$1" | awk '$1 ~ /^\/dev\// && $2 == "ONLINE" { print substr($1, 6) }' |
		while read -r p; do
			[ "$(cat "/sys/class/block/$p/partition" 2>/dev/null)" = 2 ] && basename "$(readlink -f "/sys/class/block/$p/..")"
		done
}
pool_disks() { local d; for d in $(pool_members "$1"); do has_uki "$d" && echo "$d"; done; }   # boot disks: our UKI on p1
has_uki() {   # has_uki DISK: p1 holds a UKI with ramroot.verity= on its command line (read-only check)
	local p m=/tmp/uki-check.$$ r=1
	p=$(readlink "/dev/disk/by-partuuid/$(esp_of "$1")") && mkdir -p $m && mount -t vfat -o ro "/dev/${p##*/}" $m || return 1
	grep -aq 'ramroot\.verity=' $m/EFI/BOOT/superwrt.efi 2>/dev/null && r=0
	umount $m; rmdir $m
	return $r
}
esp_of() { sfdisk --part-uuid "/dev/$1" 1 | tr A-F a-f; }
p2_of() { sfdisk --part-uuid "/dev/$1" 2 | tr A-F a-f; }

# Trials: sysupgrade sets org.openwrt:trial=<ESP GUID>:<try> on the pool, preinit of that build adds
# ":started" once it has the pool; a disk whose trial never started (3 tries) is listed (p2 GUID)
# in org.openwrt:noboot until it boots once (/etc/init.d/bootorder)
zprop() { zfs get -H -o value "org.openwrt:$1" "$2" | sed 's/^-$//'; }
build_dataset() { echo "build-$(grep -ao 'ramroot\.verity=[0-9]*:[0-9a-f]\{12\}' "$1" | head -n1 | cut -d: -f2)"; }

# Boot entries "openwrt-uki", one per boot disk, remade from the pool when missing (firmware reset)
efi_bootnum_of() { efibootmgr | grep -i "openwrt-uki${EFI_TAB}HD(1,GPT,$1," | sed -n 's/^Boot\([0-9A-F]\{4\}\).*/\1/p'; }
efi_entry() { [ -n "$(efi_bootnum_of "$(esp_of "$1")")" ] || efibootmgr -q -c -d "/dev/$1" -p 1 -L openwrt-uki -l "$EFI_LOADER"; }

# efi_first ESP: its entry first in BootOrder
efi_first() {
	local n o
	n=$(efi_bootnum_of "$1"); [ -n "$n" ] || return 0
	o=$(efibootmgr | sed -n 's/^BootOrder: //p' | sed "s/^/,/; s/$/,/; s/,$n,/,/; s/^,//; s/,$//")
	efibootmgr -q -o "$n${o:+,$o}"
}

# oldest_disk DISK...: the one whose entry is last in BootOrder (or has none): upgrades go there
oldest_disk() {
	local d n o pos max=-1 best=
	o=",$(efibootmgr | sed -n 's/^BootOrder: //p'),"
	for d in "$@"; do
		n=$(efi_bootnum_of "$(esp_of "$d")") pos=$o
		[ -z "$n" ] || pos=${o%%,$n,*}
		[ ${#pos} -gt $max ] && max=${#pos} best=$d
	done
	echo "$best"
}

# efi_try_once OLD_ESP: OLD_ESP's entry replaced by one for p1 of BOOTDEV, booted once (BootNext);
# the running build stays first in BootOrder until the new one has booted (/etc/init.d/bootorder)
efi_try_once() {
	local old
	old=$(efi_bootnum_of "$1")
	[ -z "$old" ] || efibootmgr -q -b "$old" -B || return 1
	efi_entry "$BOOTDEV" && efi_first "$(booted_esp)" && efibootmgr -q -n "$(efi_bootnum_of "$(esp_of "$BOOTDEV")")"
}

# efi_next: the boot entry of the next boot disk after the booted one in BootOrder (none: empty)
efi_next() {
	local n all=
	for n in $(efibootmgr | sed -n 's/^BootOrder: //p' | tr , ' '); do
		efibootmgr | grep -q "^Boot$n\*\{0,1\} openwrt-uki$EFI_TAB" && all="$all $n"
	done
	n=$(efi_bootnum_of "$(booted_esp)")
	echo $all $all | tr ' ' '\n' | sed -n "/^$n\$/{n;p;q}" | grep -vx "$n"
}
