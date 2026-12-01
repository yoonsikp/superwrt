
Other disks (e.g. one mounted on `/srv` for LXC containers) are yours.
desktop0's root filesystem is part of the erofs
(`/usr/share/superwrt/desktop0`) and is used from `/rom`.

Files: `mkdisk.sh` (the image), `files/lib/upgrade/platform.sh`
(sysupgrade, replaces OpenWrt's x86 one), `files/lib/upgrade/dm-verity-helper.sh`
(helpers, the boot entry), `files/lib/preinit/79_move_config` (settings
backup from the ESP).
On the box: `sfdisk`, `efibootmgr`, and efivarfs (`kmod-fs-efivarfs`,
mounted by `files/etc/init.d/efivarfs` once the modules have loaded).
Built into the kernel (`kernel-config`): device-mapper, dm-verity, dm-init,
sha256 and DAX (device-mapper is only built in if DAX is). dm-crypt, LVM
RAID (dm-raid) and md RAID are modules, with `cryptsetup`, `lvm2` and
`mdadm` in `packages.txt`. `build.sh` checks the built kernel's final
config, since OpenWrt adds every kmod's options on top of `kernel-config`.
Build-host tools for `mkdisk.sh`: `sgdisk`, `mkfs.fat` + mtools,
`mkfs.f2fs`, `veritysetup`, `ukify` + systemd's `linuxx64.efi.stub` (Debian:
gdisk, dosfstools, mtools, f2fs-tools, cryptsetup-bin, systemd-ukify,
systemd-boot-efi). Several are in `/usr/sbin`, outside a normal user's
`PATH` on Debian; `mkdisk.sh` adds it itself, and none of them needs root.

**Build host that isn't x86-64** (e.g. an ARM machine: its ImageBuilder is
`…Linux-aarch64`): the UKI needs systemd's **x86-64** EFI stub, and the
host's own `systemd-boot-efi` only has its own architecture's
(`linuxaa64.efi.stub` on ARM), so `mkdisk.sh` stops with "systemd EFI stub
not found". The stub is only a file that goes into the UKI (it never runs
on the build host): take it from Debian's amd64 package, the same Debian
release as the host's `ukify`, and point `SW_EFI_STUB` at it:

```sh
dpkg --add-architecture amd64 && apt update    # once, so apt knows amd64 packages
apt download systemd-boot-efi:amd64            # or fetch the .deb from packages.debian.org
dpkg-deb -x systemd-boot-efi_*_amd64.deb ~/x86-stub
SW_EFI_STUB=$(find ~/x86-stub -name linuxx64.efi.stub) ./image.sh -k ~/sb-keys -F files -F ~/desktop0-out ~/openwrt
```

### CONFIG_AUTOREMOVE

`diffconfig` comes from the official release config, which has
`CONFIG_AUTOREMOVE=y`: each package's build directory is deleted once the
package is built. That keeps `build_dir/` small, but any rebuild of a
package starts from scratch (unpack, configure, compile). That hurts when
iterating on a package with a long configure step, like `openzfs`.

While working on a package, switch it off in `diffconfig`:

```
# CONFIG_AUTOREMOVE is not set
```

Build directories then stay and rebuilds are incremental, at the cost of a
much larger `build_dir/`. Switch it back on to save disk.

## Install and upgrade

Use `*-superwrt-efi.img.gz` for installs and `sysupgrade`. Keep `-r` and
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
- **Secure Boot**: create a PK, KEK and db key once (e.g. `sbctl`, or
  `openssl` + efitools), enroll them in the box's firmware (setup mode),
  build with `-k` pointing at the db key, then switch Secure Boot on and
  set a firmware password. Keep the private keys off the box.

Tested in QEMU (OVMF, Secure Boot with own keys; kernel 6.12.112 from
OpenWrt 25.12.6's config plus `kernel-config`; OpenWrt 25.12.6 userspace
with its `sfdisk` and `efibootmgr`; erofs; 128 MiB rootfs and overlay):
- install by `dd` onto a bigger disk with an extra partition p4 added
  after p3; first boot from the firmware's removable path,
  `superwrt-boot` makes the `superwrt` entry, first in `BootOrder`;
- two sysupgrades (N1 → N2 → N3): p1-p3 written with new GUIDs, the
  entry remade for the new p1, settings kept, fresh overlay, p4 and its
  contents untouched; `sysupgrade -T` of the running build passes;

Not tested yet: the box itself, a real OpenWrt-built kernel and
ImageBuilder run of this layout.
