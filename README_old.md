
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

