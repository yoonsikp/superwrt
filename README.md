# superwrt

Trusted minimal Wayland compositor with security-tagged sockets for untrusted containers.
Secure GPU-acceleration and audio for containers. Blazing fast system upgrades (<30 seconds).
Battle-tested in harsh environments (ZFS hotplug, verified root, lockdown kernel)

The perfect couch web browser and mini-lab combo based on OpenWrt and LXC.

## Quick Build
```
sudo apt install build-essential clang flex bison g++ gawk gcc-multilib g++-multilib gettext \
git libncurses-dev libssl-dev python3-setuptools rsync swig unzip zlib1g-dev file wget zstd \
gdisk dosfstools mtools f2fs-tools cryptsetup-bin systemd-ukify systemd-boot-efi uidmap

git clone https://github.com/yoonsikp/superwrt/ && cd superwrt

# Download OpenWrt and compile
./build.sh  ./openwrt/

# Generate trusted compositor rootfs (desktop0), smaller (but slower) build with MESA_LLVM=0
MESA_LLVM=1 lxc/desktop0/build-rootfs.sh ./desktop0-out

# Create final image with specified packages
./image.sh -F ./files-boot -F ./files-desktop -F ./desktop0-out -f ./firstboot/ec25.sh ./openwrt
```


## Secure Compositor (desktop0)
The `desktop` service starts Sway from a read-only Alpine rootfs, and creates a tagged Wayland and PulseAudio socket for each desktop container.
It will autostart containers named `desktop[1-6]` (usually from `/srv/lxc`).
The container GUIs are displayed only on their permitted `desktop[1-6]` workspaces, fullscreen by default.
Press `Ctrl+Alt+<n>` to access the respective `[n]` workspace.  Hold `Ctrl+Alt` to see the current workspace.
Press `Ctrl+Alt+0` to access a login shell on the SYSTEM workspace.

Inside the LXC configuration, mount:
```
# LXC Mount, replace <n> with the desired slot (e.g. 1 to 6)
lxc.mount.entry = /run/desktop-lxc/<*n*>/share mnt/slot none bind,create=dir 0 0

# For GPU acceleration
lxc.mount.entry = /dev/dri/renderD128 dev/dri/renderD128 none bind,optional,create=file 0 0
```

Inside the container 
```
# Wayland Environment (mouse, keyboard, display)
WAYLAND_DISPLAY=/mnt/slot/wayland/wayland-0

# PulseAudio Environment (defaults to output-only)
PULSE_SERVER=unix:/mnt/slot/pulse/native
```

Insecure inputs (i.e. USB mouse, keyboard, etc.) can be disabled with `/etc/config/desktop ... desktop<n> ... all_input '0'`, then `/etc/init.d/desktop restart` (no hotplug support for inputs).
The sway configuration can be changed at `/etc/sway/config`.
Audio is output-only, use `full_audio '1'` for full mic/monitor access.
See `./lxc/misc/` for more, and build scripts for the desktop containers (e.g. Debian 13 + Brave Browser, and Debian Sid + KDE).


## Disk Layout

```
disk (GPT)
├── p1  kernel   /boot/ (64 MiB): ESP (FAT32), \EFI\BOOT\BOOTX64.EFI = UKI:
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
  root=/dev/dm-0 rootwait noinitrd console=ttyS0,115200n8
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

## Build OpenWrt

```
./build.sh                               # defaults to v25.12.6 and ./openwrt/
./build.sh [-u] [openwrt-dir]            # [-u] update feeds, set openwrt directory
TAG=v25.12.7 ./build.sh ...              # use a different tag or branch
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

## Bootable Image

### image.sh

```sh
./image.sh [options] <openwrt-dir>
./image.sh -n lab -f firstboot/example.sh ~/openwrt
./image.sh -k ~/sb-keys -F files-boot -F ~/desktop0-out ~/openwrt   # with desktop0
```
Output: `*-uki-efi.img.gz` (README "Disk layout"). 

```
Usage: ./image.sh [options] <openwrt-dir>
  -p FILE    package list (default: packages.txt next to this script)
  -f FILE    first-boot script, installed as /etc/uci-defaults/99-<name>
  -F DIR     extra files to put in the image (overlay, like OpenWrt FILES=);
             repeatable, applied in order (later ones win)
  -n NAME    variant name: outputs go to <out>/images/NAME and image file
             names get NAME added (default: default)
  -o DIR     work dir (default: <openwrt-dir>/ib-work)
  -a FILE    ImageBuilder archive (default: newest in <openwrt-dir>/bin/targets)
  -r MB      rootfs partition size in MB (default 192);
  -k DIR     sign the UKI for Secure Boot with DIR/db.key + DIR/db.crt
  -s FILE    boot logo shown by the UKI (uncompressed BMP, e.g. splash.bmp)
  -d MB      overlay partition size in MB, 64-128 (default 128);
  -x         re-extract the ImageBuilder (done automatically when the
             archive is newer than the extracted copy, e.g. after a rebuild)

```
Example
```
SW_EFI_STUB=$(find ~/x86-stub -name linuxx64.efi.stub) ./image.sh -n test7  \
-F ./files-boot -F ./files-desktop -F ~/desktop0-out  -f ./firstboot/ec25.sh -p ./packages.txt -s splash.bmp  ~/openwrt
```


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
SW_EFI_STUB=$(find ~/x86-stub -name linuxx64.efi.stub) ./image.sh -k ~/sb-keys -F files-boot -F ~/desktop0-out ~/openwrt
```


`lxc/desktop0/build-rootfs.sh` runs x86-64 Alpine in a chroot, so it also needs qemu-user with binfmt:

```sh
sudo apt install qemu-user-static binfmt-support
```

## TODO
- Ephemeral ZFS LXC starts
- ZFS LXC cloning
- ZFS Encryption / PBKDF
- ZFS Root?
- FIDO2 Key support
- tpm2-pkcs11 (SSH key for openwrt in TPM)

## Code Review
Every line of code outside of `./lxc/` has been thoroughly reviewed, tested, and is to the best of my knowledge secure.
The`./lxc/` folder is still under constant development, and does not have the same security guarantee.

## Files
```
build.sh      - prepare an OpenWrt tree and build it
diffconfig    - build selection, based on the official x86/64 release 
kernel-config - extra kernel build flags (e.g. no VTs, lockdown mode)

image.sh      - create bootable images with the ImageBuilder from build.sh
packages.txt  - packages for image.sh (on top of the target defaults)

docs/         - documents for upgrade, security, TODO
feed/         - local package feed (backport hid-multitouch-custom, openzfs, zram-ecc)
files-boot/   - files added to every image (inittab, verified boot, sysupgrade)
files-desktop/ - files for the optional compositor (desktop0, desktops, PulseAudio, backlight)
firstboot/    - sample first-boot (uci-defaults) scripts
patches/      - kernel patches (backport disable `kmod-fb`, kernel module signing, DRM: no EBUSY for a hidden cursor plane, PARTUUID in partition events)
lxc/          - secure compositor, desktop patches, and container builder
```

## Kernel vs stock OpenWrt
Compared with the official v25.12.6 x86/64 kernel (Linux 6.12). Set in `kernel-config`
unless marked `diffconfig`.

Added, built in:
- **Verified root**: device-mapper (a module in stock, `kmod-dm`), dm-verity and dm-init
  (not in OpenWrt at all), with DAX and SHA-256 built in so that device-mapper can be too.
  dm-crypt, dm-mirror and md RAID stay modules.
- **EROFS** (the rootfs, `diffconfig`: `TARGET_ROOTFS_EROFS`); stock uses squashfs/ext4.
- **Lockdown LSM**, confidentiality mode from early boot (stock has `CONFIG_SECURITY` off;
  `diffconfig`: `KERNEL_SECURITY`). No other LSMs (SELinux, IPE, network hooks).
- **Module signing**, forced (`MODULE_SIG_FORCE`), SHA-512 with the build's own RSA key;
  brings in the system keyring and the X.509/PKCS#7 parsers. Modules are signed when
  packaged (`patches/0002-*`).
- **KASLR** (`RANDOMIZE_BASE`, `RANDOMIZE_MEMORY`), off in stock.
- **simpledrm** (`SYSFB_SIMPLEFB`, `DRM_SIMPLEDRM`): a DRM device on the firmware
  framebuffer for GPUs without a driver.
- **DRM: no EBUSY for a plane that was off** (`patches/0003-*`, a kernel patch): with
  the pointer hidden or just shown again, i915 refused sway's next frame ("cursor A busy with a previous
  commit") and the screen kept its old picture until something else changed.
- **PARTUUID in partition events** (`patches/0004-*`, a backport from Linux 6.13): a
  partition's hotplug event carries its PARTUUID, so the ZFS package makes
  `/dev/disk/by-partuuid` links without reading the disk.

Changed:
- **Pre-emption**: full (`PREEMPT`, switchable at boot with `preempt=` through
  `PREEMPT_DYNAMIC`); stock has `PREEMPT_NONE`, the server model.
- **Transparent huge pages**, `madvise` by default (changeable in
  `/sys/kernel/mm/transparent_hugepage/enabled`); off in stock.

On in stock, now off:
- **VT, fbdev (`FB`), fbcon, DRM fbdev emulation**: no console on the screen, no `/dev/fb0`
  (needs `patches/0001-*`, as `kmod-fb` would force them back on).
- **SysRq, kexec, crash dump, RT group scheduling, kallsyms** (`diffconfig`).

