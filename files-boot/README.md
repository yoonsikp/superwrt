# files-boot

Added to every image (`image.sh -F files-boot`): the verified boot, the overlay and sysupgrade for the
disk layouts, p1-p3 and the RAM layout (README "Disk Layout"); one root filesystem serves both.

```
etc/inittab                    login on the serial console only (no VTs)
run -> var/run                 /run from the start (OpenWrt links it at S10): preinit's desktop0 and LXC need it
etc/init.d/bootorder           RAM layout: trial check, boot entries, a build that booted becomes the default
etc/init.d/rom-hotplug         RAM layout: bind-mounts /dev /proc /sys /tmp into /rom for hotplug.json's chroot
etc/init.d/efivarfs            mounts efivarfs for efibootmgr (the boot entry)
etc/sysctl.d/50-swappiness.conf  vm.swappiness 120: reclaim prefers zram swap to dropping cached files
etc/hotplug.json               procd's, plus (RAM layout, once init.d/rom-hotplug has bind-mounted /dev /proc /sys
                               /tmp into /rom): block events run openzfs' 20-by-partuuid and 90-zfs-resume chrooted
                               in /rom, so what resumes the overlay never looks anything up through it (they skip
                               the normal run then)
etc/hotplug.d/block/01-media-poll  card readers polled every 500 ms (fstools: 2 s): a pulled card is seen
                               as gone (feed/kernel/openzfs/SCENARIOS.md "Card readers")
lib/preinit/30_failsafe_wait   replaces OpenWrt's: failsafe is off, so no wait at boot
lib/preinit/78_overlay_device  extroot mounts p3 of the boot disk (not a clone's; p1-p3 layout)
lib/preinit/79_move_config     restores sysupgrade's settings backup from p1
lib/preinit/80_mount_root      replaces OpenWrt's: RAM layout, the overlay on the ZFS pool in p2
lib/upgrade/platform.sh        sysupgrade: writes p1-p3, or (RAM layout) the other boot disk's p1
lib/upgrade/dm-verity-helper.sh  finds the boot disk (under /dev/dm-0, or the booted ESP), keeps the UEFI boot entries
usr/libexec/overlay-key        RAM layout: the overlay passphrase prompt (preinit)
usr/sbin/add-boot-disk         RAM layout: a boot disk more (ZFS mirror, its own ESP), or its ESP restored
```
