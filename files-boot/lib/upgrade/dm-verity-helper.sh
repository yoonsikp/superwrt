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

# RAM layout: the overlay pool (the one with the boot disk's p2), and the build's dataset in it
overlay_pool() { local p; for p in $(zpool list -H -o name); do zpool status -P -L "$p" | grep -q "/dev/$1[[:space:]]" && echo "$p"; done; }
build_dataset() { echo "build-$(grep -ao 'ramroot\.verity=[0-9]*:[0-9a-f]\{12\}' "$1" | head -n1 | cut -d: -f2)"; }

# ESP GUIDs of the openwrt-uki boot entries (one per boot disk)
efi_esps() { efibootmgr | sed -n "s/^Boot[0-9A-F]\{4\}\*\{0,1\} openwrt-uki${EFI_TAB}HD(1,GPT,\([^,]*\),.*/\1/p" | tr A-F a-f; }
efi_bootnum_of() { efibootmgr | grep -i "openwrt-uki${EFI_TAB}HD(1,GPT,$1," | sed -n 's/^Boot\([0-9A-F]\{4\}\).*/\1/p'; }

# efi_current_first: the running entry (BootCurrent) first in BootOrder
efi_current_first() {
	local c o
	c=$(efibootmgr | sed -n 's/^BootCurrent: //p') o=$(efibootmgr | sed -n 's/^BootOrder: //p')
	case ",$o," in *",$c,"*) [ "${o%%,*}" = "$c" ] || efibootmgr -q -o "$c$(echo ",$o" | sed "s/,$c//")" ;; esac
}

# efi_try_once OLD_ESP: replace OLD_ESP's entry by one for p1 of BOOTDEV, boot it once (BootNext);
# BootOrder keeps the running build first until the new one has booted (/etc/init.d/bootorder)
efi_try_once() {
	local old
	old=$(efi_bootnum_of "$1")
	[ -z "$old" ] || efibootmgr -q -b "$old" -B || return 1
	efibootmgr -q -c -d "/dev/$BOOTDEV" -p 1 -L openwrt-uki -l '\EFI\BOOT\BOOTX64.EFI' && efi_current_first &&
		efibootmgr -q -n "$(efi_bootnum_of "$(sfdisk --part-uuid "/dev/$BOOTDEV" 1 | tr A-F a-f)")"
}
