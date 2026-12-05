# files-boot

Added to every image (`image.sh -F files-boot`): the verified boot, the overlay and sysupgrade for the
superwrt disk layout (README "Disk Layout").

```
etc/inittab                    login on the serial console only (no VTs)
etc/init.d/efivarfs            mounts efivarfs for efibootmgr (the boot entry)
etc/init.d/zram                replaces zram-swap's: zram swap with error correction (dm-integrity + RAID1)
lib/preinit/30_failsafe_wait   replaces OpenWrt's: failsafe is off, so no wait at boot
lib/preinit/78_overlay_device  extroot mounts p3 of the boot disk (not a clone's)
lib/preinit/79_move_config     restores sysupgrade's settings backup from p1
lib/upgrade/platform.sh        sysupgrade: writes p1-p3 (same layout) or the whole disk
lib/upgrade/dm-verity-helper.sh  finds the boot disk under /dev/dm-0, keeps the UEFI boot entry
```
