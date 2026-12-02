# files-boot

Added to every image (`image.sh -F files-boot`): the verified boot, the overlay and sysupgrade for the
superwrt disk layouts, p1-p3 and the RAM layout (README "Disk Layout"); one root filesystem serves both.

```
etc/inittab                    login on the serial console only (no VTs)
etc/init.d/efivarfs            mounts efivarfs for efibootmgr (the boot entry)
lib/preinit/30_failsafe_wait   replaces OpenWrt's: failsafe is off, so no wait at boot
lib/preinit/78_overlay_device  extroot mounts p3 of the boot disk (not a clone's; p1-p3 layout)
lib/preinit/79_move_config     restores sysupgrade's settings backup from p1
lib/preinit/80_mount_root      replaces OpenWrt's: RAM layout, the overlay on the ZFS pool in p2
lib/upgrade/platform.sh        sysupgrade: writes p1-p3 (RAM layout: p1) or the whole disk
lib/upgrade/dm-verity-helper.sh  finds the boot disk (under /dev/dm-0, or by sw.esp=), keeps the UEFI boot entry
```
