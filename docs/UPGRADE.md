## Install and upgrade

Use `*-uki-efi.img.gz` for installs and `sysupgrade`. Keep `-r` and
`-d` the same across upgrades (they are the partition sizes). Settings in
`/etc/config` and files on the keep lists survive an upgrade (the backup
goes through the ESP); packages added later with `apk add` don't, so keep
everything in `packages.txt`.

- **Install**: write the image to the disk (`dd`, from another system), or
  `sysupgrade` a box with another layout (the old GRUB one): it
  writes the whole image (asks first). The three partitions take 64 MiB +
  `-r` + `-d`, 384 MiB with the defaults; the rest of the disk stays free
  (partitions you add after p3 survive upgrades).
- **Upgrade** (`sysupgrade IMAGE`, a new build each time):
  1. checks: the partition sizes match;
  2. stage 2 (RAM root): sets the new build's GUIDs on p1-p3 (`sfdisk`;
     the first time this also moves the backup GPT to the disk's end, where
     a `dd` install left it at the image's end), writes the image's p1-p3,
     puts the settings backup on p1, remakes the boot entry;
  3. reboot: the new build restores the settings into its fresh overlay.
- **Different sizes** (`-r`, `-d`) or `sysupgrade -p`: the whole image is
  written (asks first), the old overlay is gone; the settings backup still
  comes back.
- **`/etc/config/fstab`** in the overlay comes from the settings backup,
  so after an upgrade its overlay UUID is the previous build's. That's
  harmless: extroot reads the image's own fstab (`/rom`) at boot, with
  p3 of the boot disk for its UUID (`78_overlay_device`), and
  normal mounts skip the `/overlay` entry. Edit mounts for other disks
  there as usual.
- **RAM layout** (`*-uki-ram-efi.img.gz`, README "RAM layout"):
  1. stage 2 puts the settings backup into `<pool>/overlay/build-<new root hash>/upper/`
     (ZFS, not the ESP); if it can't, nothing is written;
  2. it writes the image's p1 (the UKI), with the image's GUID, to the ESP of another boot disk
     (the one that already has that GUID, else the one last in `BootOrder`, not one the
     firmware couldn't boot; with none, its own ESP, said first), makes a boot entry for it
     used once (`BootNext`) and records the trial (`org.openwrt:trial` on the pool); p2 is not
     written. A dataset of that build from before (a rollback, or the running image again) is
     renamed `...-old`: the new build starts from the backup only;
  3. the new build's preinit restores the backup as usual; `/etc/init.d/bootorder` (end of
     boot) makes it the default and, with all boot disks there (pool ONLINE), deletes
     datasets of builds on none of their ESPs.

  If the new build doesn't come up (power loss, panic: `panic=10` reboots, firmware that
  can't boot that disk), the firmware starts the previous build with its own dataset;
  `bootorder` reports it and tries the new build again at the next reboot, 3 times. A disk
  that never started the new build in 3 tries is skipped by upgrades (`org.openwrt:noboot`)
  until it boots once; a build that started but didn't finish is only reported. A hang needs
  a hardware watchdog or a power cycle. To go back after a successful upgrade:
  `efibootmgr -n <previous openwrt-uki entry>` and `reboot`. sysupgrade stays within a
  layout: to change layouts, `dd`.
- **Secure Boot**: create a PK, KEK and db key once (e.g. `sbctl`, or
  `openssl` + efitools), enroll them in the box's firmware (setup mode),
  build with `-k` pointing at the db key, then switch Secure Boot on and
  set a firmware password. Keep the private keys off the box.

Tested in QEMU (OVMF, Secure Boot with own keys; kernel 6.12.112 from
OpenWrt 25.12.6's config plus `kernel-config`; OpenWrt 25.12.6 userspace
with its `sfdisk` and `efibootmgr`; erofs; 128 MiB rootfs and overlay):
- install by `dd` onto a bigger disk with an extra partition p4 added
  after p3; first boot from the firmware's removable path, then the
  boot entry made first in `BootOrder` (then by `superwrt-boot`, now by
  hand with `efi_ensure_bootentry`, README "Disk Layout");
- two sysupgrades (N1 → N2 → N3): p1-p3 written with new GUIDs, the
  entry remade for the new p1, settings kept, fresh overlay, p4 and its
  contents untouched; `sysupgrade -T` of the running build passes;

Not tested yet: the box itself, a real OpenWrt-built kernel and
ImageBuilder run of this layout.
