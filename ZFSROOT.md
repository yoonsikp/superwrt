# Root in RAM, overlay on ZFS (RAM layout)

## Two images

`image.sh` makes two images from the same root filesystem (`-L disk|ram|both`, default both):

- `*-uki-efi.img.gz`: p1-p3, the root filesystem on disk (README "Disk Layout").
- `*-uki-ram-efi.img.gz`: p1-p2, the root filesystem in RAM, the overlay on ZFS: the boot
  disk can be pulled without taking the root with it.

Both are the same total size (64 MiB + `-r` + `-d`, 384 MiB with the defaults). In the RAM
layout p1 is `-r` + 64 MiB (the UKI carries the root filesystem), and p2 is the overlay's pool
(`-d`).

## Overlay on ZFS

`files-boot/lib/preinit/80_mount_root`: the pool is imported through `/dev/disk/by-partuuid`
with `failmode=wait`: a pulled disk pauses writes to the overlay, and `zfs-resume` carries on
when it's back. ZFS keeps min(half the pool, 128 MiB) in reserve: `-d 128` leaves about
55 MiB. If the pool can't be imported, preinit reboots after 120 s (`dmesg`) instead of
starting with default settings (no root password).

## Encrypted overlay

AES-128-GCM. The first boot waits for a passphrase, on the serial console and on the screen
at once (preinit starts desktop0 from `/rom`; Ctrl+Alt+0 opens the prompt). Nothing is stored
unless you choose (`/usr/libexec/overlay-key`, in `<pool>/keystore`):

- an empty passphrase stores a random key there: no protection for a stolen disk, but the
  overlay can be destroyed for good with that dataset;
- `seal` seals the key to the TPM instead (PCR 7: Secure Boot with your keys);
- `passphrase` sets a new one and removes what's stored.

A stored key unlocks by itself; when it doesn't (another board, Secure Boot changed), the
boot asks.

## Boot disks

Boot disks are the pool's ONLINE members on p2 of a disk whose ESP holds a superwrt UKI
(`\EFI\BOOT\superwrt.efi`, started by the `openwrt-uki` boot entry, or by GRUB at
`\EFI\BOOT\BOOTX64.EFI`); systemd-stub tells the system which one booted
(`LoaderDevicePartUUID`).

- `add-boot-disk /dev/sdX` adds one (asks before erasing a disk with data, refuses one in use):
  partitions, a copy of the ESP, p2 attached to the pool (mirror). On a disk already in the
  pool it only restores the ESP.
- Boot entries (`openwrt-uki`) are remade from the pool at the end of every boot (a firmware
  reset only costs one boot from the firmware's default path); entries of present disks that
  aren't boot disks are removed, and pool disks without a UKI are named in the log.
- Devices the firmware can't boot (a microSD, some USB) belong in the pool as plain mirrors
  (`zpool attach`), not as boot disks. Never `zpool add` a single device: without it the pool
  can't be imported and the box reboots every 120 s.

## Upgrades

`docs/UPGRADE.md`. The settings go into the new build's dataset first, then sysupgrade writes
the new UKI to another boot disk's ESP and tries it once (`BootNext`); the running build stays
the default until the new one has booted (`/etc/init.d/bootorder`).

- A power loss or a failed boot leaves the previous build and its overlay, and the new one is
  tried again at the next reboot (3 times).
- A disk the firmware never started it from is skipped by upgrades until it boots once.
- Preinit that can't mount the overlay reboots into the next boot disk.
- With one disk the ESP is written in place (said before writing).

Pools are created with the `openzfs-2.4` feature set, so `zpool upgrade` can't lock older
builds out. All the cases considered: `docs/RAM-LAYOUT-SCENARIOS.md`.

## Building

Extra host tools: `readelf` (binutils), `cpio` and `fsck.erofs` (erofs-utils). The UKI is also
saved next to the image (`*-uki-ram-efi.efi`).
