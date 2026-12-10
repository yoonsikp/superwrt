# How to Build

## Build OpenWrt

```
./builder/build.sh                       # defaults to v25.12.6 and ./builder/openwrt/
./builder/build.sh [-u] [openwrt-dir]    # [-u] update feeds, set openwrt directory
TAG=v25.12.7 ./builder/build.sh ...      # use a different tag or branch
```

1. **Pin the tree** to `TAG` (default `v25.12.6`). 
2. **Apply patches**; patches already applied are skipped.
3. **Package Feeds** `feeds.conf` = the release's feeds + `src-link custom <repo>/feed`.
   Run with `-u` to update feeds (uses network), local feed is re-indexed on every run.
   Note: upstream `master` has `kmod-hid-multitouch` since 2026-11-11.
4. **Kernel config** `kernel-config` → `env/kernel-config` (to override OpenWrt kernel config options).
5. **Config** `diffconfig` → `.config` → `make defconfig` (creates the full build config). Change to `# CONFIG_AUTOREMOVE is not set`
   in diffconfig to speed up future builds (uses more disk).
7. **Build.** make download (fast when everything is there), then `make -j<cores> IGNORE_ERRORS=m`,
   a failing =m package is skipped, like the official builders. If the build
   still fails, it runs again as `make -j1 V=s` (one job, full output), so the
   error is the last thing on screen. 

## Generate d0 rootfs
```
# For a minified build, use MESA_LLVM=0, saves about 50MB
MESA_LLVM=1 lxc/desktop0/build-rootfs.sh ./d0-out
```
`./d0-out/files` goes into the image with `image.sh -F ./d0-out/files`: the rootfs and d0's LXC config.

As a package instead (`feed/utils/d0-base`): the script also writes `./d0-out/d0-base-VERSION.tar.zst`
and prints the `PKG_VERSION` and `PKG_HASH` lines for the package's Makefile. Upload the archive as a
release asset (tag `d0-base-VERSION`), or copy it into `<openwrt-dir>/dl/`; add `d0-base` to
`packages.txt` and `CONFIG_PACKAGE_d0-base=m` to `diffconfig`, and leave out the `-F`.

## Bootable Image

### image.sh

```sh
./builder/image.sh [options] <openwrt-dir>
./builder/image.sh -n lab -f firstboot/example.sh ~/openwrt
./builder/image.sh -k ~/sb-keys -F files-boot -F ~/d0-out/files ~/openwrt   # with d0
```
Output: `*-uki-efi.img.gz` (README "Disk layout"). 

```
Usage: ./builder/image.sh [options] <openwrt-dir>
  -p FILE    package list (default: packages.txt in this repo)
  -f FILE    first-boot script, installed as /etc/uci-defaults/99-<name>
  -F DIR     extra files to put in the image (overlay, like OpenWrt FILES=);
             repeatable, applied in order (later ones win)
  -n NAME    variant name: outputs go to <out>/images/NAME and image file
             names get NAME added (default: default)
  -o DIR     work dir (default: <openwrt-dir>/ib-work)
  -a FILE    ImageBuilder archive (default: newest in <openwrt-dir>/bin/targets)
  -r MB      rootfs partition size in MB (default 192);
  -k DIR     sign the UKI for Secure Boot with DIR/db.key + DIR/db.crt
  -s FILE    boot logo shown by the UKI (uncompressed BMP, e.g. builder/splash.bmp)
  -d MB      overlay partition size in MB, 64-128 (default 128);
  -x         re-extract the ImageBuilder (done automatically when the
             archive is newer than the extracted copy, e.g. after a rebuild)

```
Example
```
SW_EFI_STUB=$(find ~/x86-stub -name linuxx64.efi.stub) ./builder/image.sh -n test7  \
-F ./files-boot -F ~/d0-out/files -f ./firstboot/ec25.sh -p ./packages.txt -s builder/splash.bmp  ~/openwrt
```


## Disk Layout

```
disk (GPT)
├── p1  kernel   /boot/ (64 MiB): ESP (FAT32), \EFI\BOOT\superwrt.efi = UKI (BOOTX64.EFI: GRUB chainloads it):
│                kernel + command line (verity root hash), temporary upgrade files
├── p2  rootfs   /rom/ (192 MiB): EROFS (lz4hc), verified by dm-verity,
|                the hash tree and FEC data are appended after the EROFS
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
  If you are using Secure Boot, set a strong firmware password after enrolling your keys.

- **Unified Kernel Image**: with Secure Boot, the firmware checks the signature of the
  file, but not the command line it passes. The command line carries the root hash,
  so the command line is instead placed inside a signed UKI. The command line is:
  ```
  root=/dev/dm-0 rootwait noinitrd panic=30 console=ttyS0,115200n8
  dm-mod.waitfor=PARTUUID=<p2 GUID>
  dm-mod.create="vroot,,,ro,0 <blocks * 8> verity 1 PARTUUID=<p2 GUID> PARTUUID=<p2 GUID>
  4096 4096 <blocks> <blocks> sha256 <root hash> <salt>
  8 use_fec_from_device PARTUUID=<p2 GUID> fec_roots 2 fec_blocks <F> fec_start <F>"
  ```
  (`<F>`: the block after the hash tree, where the FEC data starts)
- **dm-verity**: the kernel sets up the verified root itself. Every read of
  `/rom` is checked against the root hash in the UKI's command line; a changed
  block gives a read error. The hash tree is in the same rootfs partition, since
  dm-verity holds its devices exclusively.
- **FEC** (forward error correction): after the hash tree, Reed-Solomon parity over
  the EROFS and the hash tree (`mkdisk.sh`, `SW_FEC_ROOTS`, default 2: about 0.8%
  of the EROFS). A block that fails its hash is rebuilt from the parity and the
  other blocks, and must then match its hash, so a worn or damaged flash block
  doesn't stop the boot or a program, and FEC can't be used to change `/rom`.
  Codewords interleave blocks across the partition: any 2 bad blocks per codeword
  are corrected, which includes about 2 x (blocks / 253) bad blocks in a row
  (about 1 MiB for a 128 MiB EROFS).
- **IDs per build**: every `image.sh` run makes new GUIDs and a new filesystem UUID
  for the overlay. The UKI finds its rootfs by GUID; preinit, extroot and sysupgrade use
  partitions p1 & p3 from the same disk as `/dev/dm-0` (p2) for any operations.
  sysupgrade changes to the new build's GUIDs on p1-p3 when writing them


## Build host on an ARM machine
Its ImageBuilder is `…Linux-aarch64`): the UKI needs systemd's **x86-64** EFI stub, and the
host's own `systemd-boot-efi` only has its own architecture's
(`linuxaa64.efi.stub` on ARM), so `mkdisk.sh` stops with "systemd EFI stub
not found". The stub is only a file that goes into the UKI (it never runs
on the build host): take it from Debian's amd64 package, the same Debian
release as the host's `ukify`, and point `SW_EFI_STUB` at it:

```sh
dpkg --add-architecture amd64 && apt update    # once, so apt knows amd64 packages
apt download systemd-boot-efi:amd64            # or fetch the .deb from packages.debian.org
dpkg-deb -x systemd-boot-efi_*_amd64.deb ~/x86-stub
SW_EFI_STUB=$(find ~/x86-stub -name linuxx64.efi.stub) ./builder/image.sh -k ~/sb-keys -F files-boot -F ~/d0-out/files ~/openwrt
```


`lxc/desktop0/build-rootfs.sh` runs x86-64 Alpine in a chroot, so it also needs qemu-user with binfmt:

```sh
sudo apt install qemu-user-static binfmt-support
```

## Delete Kernel Module signing key
After you have finished signing the modules, you can delete the key from `certs/signing_key.pem` in the kernel build folder.
