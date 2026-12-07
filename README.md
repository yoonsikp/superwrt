# superwrt

Custom OpenWrt x86/64 build: Secure Boot, UKI, lockdown kernel, verified root with dm-verity, built-in
Wayland compositor with security-tagged sockets and direct scanout, multitouch trackpad support, Intel/AMD GPU drivers,
ZFS hotplug, PulseAudio (hotplug), PREEMPT, huge pages, custom boot splash, VT console disabled, sysupgrade

```
build.sh      - prepare an OpenWrt tree and build it
diffconfig    - build selection, based on the official x86/64 release 
kernel-config - extra kernel build flags (e.g. no VTs, lockdown mode)

image.sh      - create bootable images with the ImageBuilder from build.sh
packages.txt  - packages for image.sh (on top of the target defaults)

docs/         - documents for upgrade, security, TODO
feed/         - local package feed (backport hid-multitouch-custom, openzfs)
files-boot/   - files added to every image (inittab, verified boot, sysupgrade)
initramfs/    - the RAM layout's /init
files-desktop/ - files for the optional compositor (desktop0, desktops, PulseAudio, backlight)
firstboot/    - sample first-boot (uci-defaults) scripts
patches/      - kernel patches (backport disable `kmod-fb`, kernel module signing, DRM: no EBUSY for a hidden cursor plane, PARTUUID in partition events)
lxc/          - secure compositor, desktop patches, and container builder
```

## Quick Build
```
sudo apt install build-essential clang flex bison g++ gawk gcc-multilib g++-multilib gettext \
git libncurses-dev libssl-dev python3-setuptools rsync swig unzip zlib1g-dev file wget zstd \
gdisk dosfstools mtools f2fs-tools cryptsetup-bin systemd-ukify systemd-boot-efi erofs-utils cpio uidmap

git clone https://github.com/yoonsikp/superwrt/ && cd superwrt

# Download OpenWrt and compile
./build.sh  ./openwrt/

# Generate trusted compositor rootfs (desktop0), as a normal user (uidmap: a user
# namespace); for a quick test build, skip the Mesa rebuild (up to an hour) with:
# MESA_LLVM=1 lxc/desktop0/build-rootfs.sh ./desktop0-out
lxc/desktop0/build-rootfs.sh ./desktop0-out

# Create the final images (both layouts, below) with specified packages
./image.sh -F ./files-boot -F ./files-desktop -F ./desktop0-out -f ./firstboot/ec25.sh ./openwrt
```

## Disk Layout

`image.sh` makes two images from the same root filesystem (`-L disk|ram|both`, default both):

- `*-uki-efi.img.gz`: p1-p3, the root filesystem on disk (below).
- `*-uki-ram-efi.img.gz`: p1-p2, the root filesystem in RAM, the overlay on ZFS
  ("RAM layout", below): the boot disk can be pulled without taking the root with it.

Both are the same total size (64 MiB + `-r` + `-d`, 384 MiB with the defaults).

```
disk (GPT)
├── p1  kernel   /boot/ (64 MiB): ESP (FAT32), \EFI\BOOT\BOOTX64.EFI = UKI:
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
  If you are using Secure Boot, set a strong firmware password after enrolling your keys.

- **Unified Kernel Image**: with Secure Boot, the firmware checks the signature of the
  file, but not the command line it passes. The command line carries the root hash,
  so the command line is instead placed inside a signed UKI. The command line is:
  ```
  root=/dev/dm-0 rootwait noinitrd console=ttyS0,115200n8
  dm-mod.waitfor=PARTUUID=<p2 GUID>
  dm-mod.create="vroot,,,ro,0 <blocks * 8> verity 1 PARTUUID=<p2 GUID> PARTUUID=<p2 GUID>
  4096 4096 <blocks> <blocks> sha256 <root hash> <salt>"
  ```
- **dm-verity**: the kernel sets up the verified root itself. Every read of
  `/rom` is checked against the root hash in the UKI's command line; a changed
  block gives a read error. The hash tree is in the same rootfs partition, since
  dm-verity holds its devices exclusively.
- **IDs per build**: every `image.sh` run makes new GUIDs and a new filesystem UUID
  for the overlay. The UKI finds its rootfs by GUID; preinit, extroot and sysupgrade use
  partitions p1 & p3 from the same disk as `/dev/dm-0` (p2) for any operations.
  sysupgrade changes to the new build's GUIDs on p1-p3 when writing them

### RAM layout

```
disk (GPT), one or two of them
├── p1  kernel   /boot/ (-r + 64 MiB): ESP (FAT32), \EFI\BOOT\BOOTX64.EFI = UKI:
│                kernel + command line (verity root hash) + initramfs:
│                /init and /rootfs.img = the erofs + hash tree, as in p2 above
└── p2  data     ZFS pool openwrt-<8 hex digits> (a mirror with two disks), made at first boot:
                 <pool>/overlay (encrypted), <pool>/overlay/build-<root hash> per build at /overlay/

/ = overlayfs:   /rom/ (the erofs, in RAM) + /overlay/ (ZFS)
```

- **Root in RAM, still verified**: the initramfs is part of the signed UKI. `/init`
  (`initramfs/init`) attaches `/rootfs.img` to a read-only loop device, sets up the same
  dm-verity as p2 above and starts OpenWrt from it: `/rom` can't be changed, not even by
  root. After boot only the overlay is on disk.
- **Overlay on ZFS** (`files-boot/lib/preinit/80_mount_root`): the pool is imported through
  `/dev/disk/by-partuuid` with `failmode=wait`: a pulled disk pauses writes to the overlay,
  and `zfs-resume` carries on when it's back. ZFS keeps min(half the pool, 128 MiB) in
  reserve: `-d 128` leaves about 55 MiB. If the pool can't be imported, preinit reboots
  after 120 s (`dmesg`) instead of starting with default settings (no root password).
- **Encrypted overlay** (AES-128-GCM): the first boot waits for a passphrase, on the serial
  console and on the screen at once (preinit starts desktop0 from `/rom`; Ctrl+Alt+0 opens
  the prompt). Nothing is stored unless you choose (`/usr/libexec/overlay-key`, in
  `<pool>/unlock`): an empty passphrase stores a random key there (no protection for a
  stolen disk, but the overlay can be destroyed for good with that dataset); `seal` seals
  the key to the TPM (PCR 7: Secure Boot with your keys) instead; `passphrase` sets a new
  one and removes what's stored. A stored key unlocks by itself; when it doesn't (another
  board, Secure Boot changed), the boot asks.
- **Boot disks** are the pool's ONLINE members on p2 of a disk whose ESP holds a superwrt UKI;
  systemd-stub tells the system which one booted (`LoaderDevicePartUUID`). `add-boot-disk
  /dev/sdX` adds one (asks before erasing a disk with data, refuses one in use): partitions, a
  copy of the ESP, p2 attached to the pool (mirror). On a disk already in the pool it only
  restores the ESP. Boot entries ("openwrt-uki") are remade from the pool at the end of every
  boot (a firmware reset only costs one boot from the firmware's default path), entries of
  present disks that aren't boot disks are removed, and pool disks without a UKI are named in
  the log. Devices the firmware can't boot (a microSD, some USB) belong in the pool as plain
  mirrors (`zpool attach`), not as boot disks. Never `zpool add` a single device: without it
  the pool can't be imported and the box reboots every 120 s.
- **Fresh install**: only a fresh image (its ESP has `fresh-install`) may make a pool. If
  exactly one other overlay pool is there (the surviving half of a mirror, e.g. on a
  microSD), it's taken over and mirrored onto the new disk: settings and passphrase are the
  old ones; afterwards `zpool detach` the dead disk. `add-boot-disk` on a new disk offers to
  replace a missing pool member. Two disks with the same ESP GUID (a clone, or one image `dd`'d twice) stop the boot.
- **Upgrades** (`docs/UPGRADE.md`): the settings go into the new build's dataset first, then
  sysupgrade writes the new UKI to another boot disk's ESP and tries it once (`BootNext`); the
  running build stays the default until the new one has booted (`/etc/init.d/bootorder`). A
  power loss or a failed boot (`panic=10`) leaves the previous build and its overlay, and the
  new one is tried again at the next reboot (3 times); a disk the firmware never started it
  from is skipped by upgrades until it boots once. Preinit that can't mount the overlay
  reboots into the next boot disk. With
  one disk the ESP is written in place (said before writing). Pools are created with the
  `openzfs-2.4` feature set, so `zpool upgrade` can't lock older builds out. All the cases
  considered: `docs/RAM-LAYOUT-SCENARIOS.md`.
- **Host tools**: `readelf` (binutils), `cpio` and `fsck.erofs` (erofs-utils). The UKI is
  also saved next to the image (`*-uki-ram-efi.efi`).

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

## Secure Wayland/PulseAudio Sockets
Runs the Sway compositor in a read-only (`/rom`) Alpine Container, with security-tagged Wayland sockets shared to individual containers.
The windows are strictly displayed on their respective `desktop[1-6]` workspaces, which are fullscreen by default (no borders).
Press `Ctrl+Alt+n` to access the respective `desktop[n]` workspace. Start on `desktop1` by default.
Press `Ctrl+Alt+0` to access a login shell on the SYSTEM (trusted) workspace.
Disable insecure inputs (USB mouse, keyboard, etc.) by editing `/etc/config/desktop --> all_input 0`. Any changes to input require
a restart of the desktop service (`/etc/init.d/desktop restart`). There is no hotplug support for inputs.
Modify the sway configuration at `/etc/sway/config`. Audio is one-way (output only), which prevents mic/monitor access. 
To build the trusted compositor:
```
lxc/desktop0/build-rootfs.sh ~/desktop0-out # used by image.sh later
```

Inside the untrusted container, mount:
```
# LXC Mount, replace <n> with the desired slot (e.g. 1 to 6)
lxc.mount.entry = /run/desktop-lxc/<n>/share mnt/slot none bind,create=dir 0 0

# Wayland Environment (mouse, keyboard, display)
WAYLAND_DISPLAY=/mnt/slot/wayland/wayland-0

# PulseAudio Environment (output-only)
PULSE_SERVER=unix:/mnt/slot/pulse/native

# For GPU acceleration
lxc.mount.entry = /dev/dri/renderD128 dev/dri/renderD128 none bind,optional,create=file 0 0

# For Mic / Monitor Access (same socket, unfiltered), on the host in /etc/config/desktop:
#   config desktop 'desktop<n>'
#       option full_audio '1'
# then /etc/init.d/desktop restart
```
## Bootable Image

### image.sh

```sh
./image.sh [options] <openwrt-dir>
./image.sh -n lab -f firstboot/example.sh ~/openwrt
./image.sh -k ~/sb-keys -F files-boot -F ~/desktop0-out ~/openwrt   # with desktop0
```
Output: `*-uki-efi.img.gz` and `*-uki-ram-efi.img.gz` (README "Disk Layout"). 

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
  -d MB      overlay partition size in MB, 64-128 (default 128): p3, or p2 (ZFS) in the
             RAM layout
  -L LAYOUT  disk (p1-p3), ram (p1-p2, root in RAM, ZFS overlay) or both (default);
             the RAM layout's p1 is -r + 64 MB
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

