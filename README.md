# superwrt

Custom OpenWrt x86/64 build: Secure Boot, UKI, lockdown kernel, verified root with dm-verity, built-in
Wayland compositor with security-tagged sockets, multitouch trackpad support, Intel/AMD GPU drivers,
ZFS, PulseAudio (hotplug), custom boot splash, sysupgrade

```
build.sh      - prepare an OpenWrt tree and build it
image.sh      - create bootable images with the ImageBuilder from build.sh
packages.txt  - packages for image.sh (on top of the target defaults)
diffconfig    - build selection, based on the official x86/64 release 
kernel-config - extra kernel build flags (e.g. no VTs, lockdown mode)

feed/         - local package feed (hid-multitouch-custom, openzfs)
files/        - files added/overwritten after build (e.g. inittab, pulseaudio, LXC configs)
firstboot/    - sample first-boot (uci-defaults) scripts
patches/      - kernel patches (backport disable `kmod-fb`, kernel module signing)
lxc/          - secure compositor, desktop patches, and container builder
```

## Disk layout

```
disk (GPT)
├── p1  kernel   /boot/ (64 MiB): ESP (FAT16), \EFI\BOOT\BOOTX64.EFI = UKI:
│                kernel + command line (verity root hash), temporary upgrade files
├── p2  rootfs   /rom/ (192 MiB): EROFS (lz4hc), verified by dm-verity,
|                the hash tree is appended after the EROFS 
└── p3  data     /overlay/ (128 MiB): F2FS overlay, mounted by extroot

/ = overlayfs:   /rom/ + /overlay/
```

- **UEFI Boot entry**: `openwrt-uki`, pointing at p1's GUID.
  Some firmwares pass their own command line to the kernel, causing initial boot to hang.
  Can be bypassed with "Boot from EFI file". Install the boot entry after a fresh `dd` install with:
  ```
  . /lib/upgrade/dm-verity-helper.sh
  export_verity_bootdevice
  efi_ensure_bootentry 1
  ```
  You only have to do this once (or never depending on your firmware), sysupgrade will upsert accordingly.

- **Unified Kernel Image**: with Secure Boot, the firmware checks the signature of the
  file, but not the command line it passes. The command line carries
  the root hash, which must be inside the signed file, thus a UKI is used. The command line is:
  ```
  root=/dev/dm-0 rootwait noinitrd console=ttyS0,115200n8
  dm-mod.waitfor=PARTUUID=<p2 GUID>
  dm-mod.create="vroot,,,ro,0 <blocks * 8> verity 1 PARTUUID=<p2 GUID> PARTUUID=<p2 GUID>
  4096 4096 <blocks> <blocks> sha256 <root hash> <salt>"
  ```
- **dm-verity**: the kernel sets up the verified root itself (`dm-init`, no
  initramfs). Every read of `/rom` is checked against the root hash in the
  UKI's command line; a changed block gives a read error. The hash tree is
  within the rootfs partition, since dm-verity holds its devices exclusively
- **IDs per build**: every `image.sh` run makes new GUIDs for the three
  partitions and a new filesystem UUID for the overlay. The UKI finds its
  rootfs by GUID (`dm-mod.create`); preinit, extroot and sysupgrade then use
  the relative disk under `/dev/dm-0` (prevents issues with cloned GUIDs).
  sysupgrade puts the new build's GUIDs on p1-p3 when writing them
  (`sfdisk`), which further prevents collisions.

## Build OpenWrt

```
./build.sh [-u] [openwrt-dir]            # set up the tree, then build everything (default)
TAG=v25.12.7 ./build.sh ...              # use a different tag or branch
./build.sh -h                            # help
```

1. **Pin the tree** to `TAG` (default `v25.12.6`). 
2. **Apply `patches/`**; patches already applied are skipped.
3. **Feeds.** `feeds.conf` = the release's feeds + `src-link custom <repo>/feed`.
   A checksum of `feeds.conf` and the local feed is kept in `.superwrt-feeds`:
   - `feeds.conf` changed, first run, or `-u`: full `feeds update -a` +
     `install -a` (network);
   - only the local feed changed: just `custom` is re-indexed (no network);
   - nothing changed: skipped.

   `src-link` means the tree uses `feed/` in place (symlinks), so edits to a
   package here are seen by the build immediately; adding or removing a
   package needs one `build.sh` run to re-index.

   It also picks the hid-multitouch module: the upstream `kmod-hid-multitouch`
   if the tree has it (main since 2026-11-11), else the custom one.
4. **Kernel symbols.** `kernel-config` → `env/kernel-config` (merged after
   OpenWrt's generic/target configs). Only rewritten when its contents
   change.
5. **Config.** `diffconfig` → `.config` → `make defconfig`. If the result is
   identical to the previous `.config`, the old file (and its timestamp) is
   kept.
6. **Checks:** x86/64 target, the hid-multitouch module; no VTs: the tree
   has the fbdev split (upstream or `patches/`), `kmod-fb` isn't selected,
   and the merged kernel config has `CONFIG_VT`, `CONFIG_DRM_FBDEV_EMULATION`
   and `CONFIG_FB` off. Stops otherwise.
7. **Build.** The full `make download` pass runs once per feed update
   (stamp `.superwrt-downloaded`); after that `make` fetches anything new
   itself. Then `make -j<cores> IGNORE_ERRORS=m`: like the official builders,
   a failing `=m` package is skipped instead of stopping the build.
