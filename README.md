# superwrt
A lightweight container-based desktop OS built on **OpenWrt** and **LXC**. Why? OpenWrt is small enough that it can function on [32MB RAM](https://github.com/yoonsikp/openwrt-hap-lite), while providing the packages needed for this. Fork it, and build using Github Actions. Or download the .img in Releases.

After booting, it starts a minimal Wayland compositor (Sway) with tagged sockets (`security-context-v1`) for each container.
A secure key combo (i.e. `Ctrl+Alt+1`) will switch to the desired workspace, isolated from the others.

Includes GPU drivers for AMD and Intel (video transcoding support) and ALSA for PulseAudio sockets.
System upgrades take less than a minute, and it's designed to be reliable (ZFS hotplug, verified root, lockdown kernel).
Minimum GPU required : Intel HD Graphics 500, AMD GCN 1.0, or better. Has a software rendering fallback.

Perfect for a mini-lab or resurrecting an old laptop as your living room PC.

## Code Review and LLM Usage
All code outside of `./lxc/` folder has been thoroughly reviewed, tested, and is to the best of my knowledge secure.
The`./lxc/` folder is still under constant development, and does not have the same security guarantee, but is still thoroughly tested and will be reviewed as well. Feel free to replace desktop0 with your own!

## Quick Build
Use the GitHub Action if you don't want to build it on your own machine (~2 hours).
```
sudo apt install build-essential clang flex bison g++ gawk gcc-multilib g++-multilib gettext \
git libncurses-dev libssl-dev python3-setuptools rsync swig unzip zlib1g-dev file wget zstd \
gdisk dosfstools mtools f2fs-tools cryptsetup-bin systemd-ukify systemd-boot-efi uidmap grub-efi-amd64-bin

git clone https://github.com/yoonsikp/superwrt/ && cd superwrt

# Download OpenWrt and compile
./builder/build.sh  ./builder/openwrt/

# Generate desktop0 rootfs, for a minified build, use MESA_LLVM=0
MESA_LLVM=1 lxc/desktop0/build-rootfs.sh ./desktop0-out

# Create final image with specified packages
./builder/image.sh -F ./files-boot -F ./files-desktop -F ./desktop0-out -f ./firstboot/ec25.sh ./builder/openwrt
```

## desktop0: the trusted compositor
The `desktop` service will first start `desktop0`, the compositor service, and then start containers named `desktop[1-6]` from `/srv/lxc`. `desktop0` is quite simply, an Alpine container with just a few programs installed (Sway, foot, and a PulseAudio mixer). Each desktop container receives a tagged Wayland and PulseAudio socket, and receives an isolated `desktop[1-6]` workspace which starts in fullscreen - for direct GPU scanout. Pressing `Ctrl+Alt+<n>` switches to the `[n]`th workspace. Holding `Ctrl+Alt` will flash the current desktop number. Lastly, press `Ctrl+Alt+0` for a login shell.

Create a container, either from the Luci-LXC Page, or with the following command:

```
lxc-create -n $NAME -B best -t download -- -d debian -r trixie -a amd64
```

Edit the LXC config for desktop1:
```
# Add this mount, replacing /1/ with the desired workspace (e.g. 1 to 6)
lxc.mount.entry = /run/desktop-lxc/1/share mnt/slot none bind,create=dir 0 0

# Make sure it's bridged to the local network
lxc.net.0.link = br-lan

# For GPU acceleration add the following
lxc.cgroup2.devices.allow = c 226:128 rwm
lxc.mount.entry = /dev/dri/renderD128 dev/dri/renderD128 none bind,optional,create=file 0 0
```

Run `/etc/init.d/desktop restart` to load the new config. Then, inside the container:
```
# Wayland (mouse, keyboard, display)
export WAYLAND_DISPLAY=/mnt/slot/wayland/wayland-0

# PulseAudio (defaults to output-only)
export PULSE_SERVER=unix:/mnt/slot/pulse/native

# As a regular user (not-root)
brave-browser
```

The browser should appear on the screen. A graphical session can start at boot, with a systemd service:

```
# nano  /home/browser/.config/systemd/user/desktop-session.service
# systemctl --user daemon-reload; systemctl --user enable --now desktop-session; loginctl enable-linger browser

[Unit]
Description=Desktop Session (Sway)

[Service]
Environment=WAYLAND_DISPLAY=/mnt/slot/wayland/wayland-0
Environment=PULSE_SERVER=unix:/mnt/slot/pulse/native
Environment=XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=sway
ExecStart=/usr/bin/sway

Restart=always
RestartSec=2

[Install]
WantedBy=default.target
```

## Desktop Configuration
The configuration is read from `/etc/config/desktop`. You can disable autostart, disable insecure inputs (i.e. USB mouse, keyboard, etc.), and enable `full_audio '1'` for mic/monitor access.
```
# Desktop settings, after changing: /etc/init.d/desktop restart

config desktop 'desktop0'
	# Input devices desktop0's sway uses (lxc/desktop0/udev-seat.sh):
	#   0  built-in only (PS/2, I2C, SPI, ACPI/platform...)
	#   1  all: also USB, Bluetooth and virtual devices (uinput/uhid)
	# Enumerates when desktop0 starts; so no hotplug.
	option all_input '1'

# Desktops (desktop1 ... desktop6) start at boot if they exist;
# config desktop 'desktop2'
#	option autostart '0'
#	option full_audio '1'
```

The sway configuration can be changed at `/etc/sway/config`. See `./lxc/misc/` for more, and build scripts for the desktop containers (e.g. Debian 13 + Brave Browser, and Debian Sid + KDE).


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

## Bootable Image

### image.sh

```sh
./builder/image.sh [options] <openwrt-dir>
./builder/image.sh -n lab -f firstboot/example.sh ~/openwrt
./builder/image.sh -k ~/sb-keys -F files-boot -F ~/desktop0-out ~/openwrt   # with desktop0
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
  -s FILE    boot logo shown by the UKI (uncompressed BMP, e.g. splash.bmp)
  -d MB      overlay partition size in MB, 64-128 (default 128);
  -x         re-extract the ImageBuilder (done automatically when the
             archive is newer than the extracted copy, e.g. after a rebuild)

```
Example
```
SW_EFI_STUB=$(find ~/x86-stub -name linuxx64.efi.stub) ./builder/image.sh -n test7  \
-F ./files-boot -F ./files-desktop -F ~/desktop0-out  -f ./firstboot/ec25.sh -p ./packages.txt -s splash.bmp  ~/openwrt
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
SW_EFI_STUB=$(find ~/x86-stub -name linuxx64.efi.stub) ./builder/image.sh -k ~/sb-keys -F files-boot -F ~/desktop0-out ~/openwrt
```


`lxc/desktop0/build-rootfs.sh` runs x86-64 Alpine in a chroot, so it also needs qemu-user with binfmt:

```sh
sudo apt install qemu-user-static binfmt-support
```


## Files
```
builder/build.sh  - prepare an OpenWrt tree and build it
builder/image.sh  - create bootable images with the ImageBuilder from build.sh
builder/mkdisk.sh - the disk image itself (called by image.sh)
diffconfig    - build selection, based on the official x86/64 release 
kernel-config - extra kernel build flags (e.g. no VTs, lockdown mode)
packages.txt  - packages for image.sh (on top of the target defaults)

docs/         - documents for upgrade, security, TODO
feed/         - local package feed (backport hid-multitouch-custom, openzfs, zram-ecc)
files-boot/   - files added to every image (inittab, verified boot, sysupgrade)
files-desktop/ - files for the optional compositor (desktop0, desktops, PulseAudio, backlight)
firstboot/    - sample first-boot (uci-defaults) scripts
patches/      - kernel patches (backport disable `kmod-fb`, kernel module signing, DRM: no EBUSY for a hidden cursor plane, PARTUUID in partition events)
lxc/          - secure compositor, desktop patches, and container builder
```

## TODO
- Ephemeral ZFS LXC starts
- ZFS LXC cloning
- ZFS Encryption / PBKDF
- ZFS Root?
- FIDO2 Key support
- tpm2-pkcs11 (SSH key for openwrt in TPM)


