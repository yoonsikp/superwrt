# superwrt

Custom OpenWrt x86/64 build: the official release config, every kmod built,
a local package feed (hid-multitouch, OpenZFS) and an ImageBuilder for
making images from a package list.

| File | Purpose |
|---|---|
| `build.sh` | prepare an OpenWrt tree and build it |
| `image.sh` | build images with the ImageBuilder from `build.sh` |
| `diffconfig` | build selection, based on the official release `config.buildinfo` |
| `packages.txt` | packages for `image.sh` (on top of the target defaults) |
| `feed/` | local package feed: `hid-multitouch-custom`, `openzfs` (`vtguard`: source kept, no longer built) |
| `firstboot/` | first-boot (uci-defaults) scripts for `image.sh -f` |
| `files/` | host overlay for `image.sh -F files`: inittab (serial login only), desktop init, desktop0's LXC config |
| `lxc/` | display: `desktop0` compositor ([`lxc/compositor.md`](lxc/compositor.md)), `udev-seat.sh`, unprivileged ideas; audio plan ([`lxc/audio.md`](lxc/audio.md)) |
| `kernel-config` | extra kernel symbols (`CONFIG_FOO=y`, `# CONFIG_FOO is not set`): no VTs |
| `patches/` | patches applied to the OpenWrt tree: backport of the upstream fbdev split (no `kmod-fb` with DRM) |
| `zfs.md` | how the OpenZFS packages fit together |
| `TODO.md` | open items |

## Disk layout

Built by `image.sh` (`mkdisk.sh`) as `*-superwrt-efi.img.gz`: the whole
disk as a GPT image, three partitions. No GRUB: the firmware starts the UKI
on the ESP directly. An upgrade writes the image's three partitions over the
running ones (from sysupgrade's RAM root, as stock OpenWrt does).

```
disk (GPT)
├── p1  kernel   64 MiB ESP (FAT): \EFI\BOOT\BOOTX64.EFI = UKI: kernel +
│                command line (verity table with the root hash), signed for
│                Secure Boot with image.sh -k; the settings backup on the
│                way through an upgrade
├── p2  rootfs   image.sh -r (default 256 MiB): the erofs (lz4hc), verified
│                by dm-verity (/ is /dev/dm-0, read-only), its hash tree
│                right after it
└── p3  data     image.sh -d (64-128 MiB, default 128): f2fs, /overlay,
                 mounted by extroot (/etc/config/fstab in the image, by the
                 build's filesystem UUID)
/ = overlayfs: /rom (verified) + /overlay (new with every upgrade;
sysupgrade keeps listed files)
```

- **IDs per build**: every `image.sh` run makes new GUIDs for the three
  partitions and a new filesystem UUID for the overlay. The UKI finds its
  rootfs by GUID (`dm-mod.create`), extroot its overlay by UUID, and
  sysupgrade and preinit the running disk as the one under `/dev/dm-0`.
  sysupgrade puts the new build's GUIDs on p1-p3 before writing them
  (`sfdisk`), so a disk cloned from an older build doesn't collide with the
  running one.
- **Boot entry** (UEFI variable, `efibootmgr`): `superwrt`, pointing at p1
  by its GUID, first in `BootOrder`. sysupgrade remakes it for the new p1;
  `/etc/init.d/superwrt-boot` checks it at the end of every boot (new disk,
  cleared NVRAM) and removes the older A/B layout's `superwrt-a`/`-b`. It
  passes no command line: with Secure Boot off, the UKI's stub uses a
  command line the firmware passes instead of its own, and some firmwares
  pass one with their own disk or stick entries (seen on an HP; there,
  start the first boot with the firmware's "Boot from EFI file").
- **dm-verity**: the kernel sets up the verified root itself (`dm-init`, no
  initramfs). Every read of `/rom` is checked against the root hash in the
  UKI's command line; a changed block gives a read error. The hash tree is
  in the rootfs partition, not the ESP: dm-verity holds its devices
  exclusively, and the ESP must stay mountable (preinit, sysupgrade).
- **Why a UKI**: with Secure Boot, the firmware checks the signature of the
  file it starts, not a command line it passes. The command line carries
  the root hash, so it has to be inside the signed file, and the root hash
  only exists once the rootfs is built (after the kernel), so it can't be
  compiled into the kernel. `ukify` combines systemd's EFI stub, the kernel
  and the command line; with Secure Boot on, the stub ignores a command line
  passed by the firmware.
- **Duplicate IDs**: sysupgrade refuses an image whose build is already on
  another disk (the same image twice: build a new one), and refuses to run
  while one of the running build's IDs is on more than one disk (a clone, a
  stick: unplug it).
- **No fallback**: a build that doesn't boot (or a power cut while
  sysupgrade writes) needs the image written again from another system.

Other disks (e.g. one mounted on `/srv` for LXC containers) are yours.
desktop0's root filesystem is part of the erofs
(`/usr/share/superwrt/desktop0`) and is used from `/rom`.

Files: `mkdisk.sh` (the image), `files/lib/upgrade/platform.sh`
(sysupgrade, replaces OpenWrt's x86 one), `files/lib/upgrade/superwrt-disk.sh`
(helpers), `files/lib/preinit/79_move_config` (settings backup from the
ESP), `files/etc/init.d/superwrt-boot` (the boot entry).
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

## build.sh

```sh
./build.sh [-u] [openwrt-dir]            # set up the tree, then build everything (default)
./build.sh [-u] [openwrt-dir] prep       # set up the tree only, no make
./build.sh [openwrt-dir] pkg NAME...     # rebuild just these packages
TAG=v25.12.7 ./build.sh ...              # use a different tag or branch
./build.sh -h                            # help
```

`openwrt-dir` defaults to `./openwrt` next to the script (cloned if missing).

| Option | What it does |
|---|---|
| `-u` | update all feeds and re-check every download, even if nothing changed |
| `pkg NAME...` | rebuild only the named packages, e.g. `pkg openzfs`. Uses all cores; on failure reruns once with `-j1 V=s` so the error is readable. Needs a tree that has been fully built once (toolchain, kernel). |
| `-h` | show usage |

### What happens on each run

1. **Pin the tree** to `TAG` (default `v25.12.6`). Refuses if the tree has
   uncommitted changes. Only contacts the git server if the tag isn't in the
   clone yet (or with `-u`).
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

### Why repeat builds are faster

- The network feed update and the ~1500-package download check no longer
  run every time.
- The kernel isn't reconfigured for nothing. OpenWrt decides that from file
  timestamps, and `.config` / `env/kernel-config` now keep theirs when their
  contents don't change.
- Measured: the setup steps take ~9 s with nothing changed vs ~37 s with a
  feed update.

What stays: a full build with nothing changed still takes a couple of
minutes, because `make` checks all ~1500 packages, runs the kernel's
incremental build and rebuilds the images and the ImageBuilder archive. Use
`pkg` when only one package changed.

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

## image.sh

```sh
./image.sh [options] <openwrt-dir>
./image.sh -n lab -f firstboot/example.sh ~/openwrt
./image.sh -k ~/sb-keys -F files -F ~/desktop0-out ~/openwrt   # with desktop0
```

| Option | |
|---|---|
| `-p FILE` | package list (default `packages.txt`) |
| `-f FILE` | first-boot script → `/etc/uci-defaults/99-<name>`; runs again after every sysupgrade, so make it safe to repeat or once-only with a marker (see `firstboot/example.sh`) |
| `-F DIR` | extra files to put in the image; repeatable, applied in order (later ones win) |
| `-n NAME` | variant name: output in `<openwrt-dir>/ib-work/images/NAME/`, name in file names |
| `-r MB` | rootfs partition size (default 256: room for desktop0 and the AMD GPU firmware; keep it the same across upgrades); also holds the hash tree (~1/128 of the erofs) |
| `-k DIR` | sign the UKI for Secure Boot with `DIR/db.key` + `DIR/db.crt` (your db key, enrolled in the box's firmware) |
| `-s FILE` | boot logo shown by the UKI, centered on black (uncompressed BMP; `splash.bmp`: the OpenWrt logo, 160 × 192 on a 160 × 240 canvas, 48 px black below: 24 px above center) |
| `-d MB` | overlay partition size, 64-128 (default 128; keep it the same across upgrades). f2fs keeps about a third for itself: 86 MiB usable at 128 |
| `-P NAME` | profile (default `generic`) |
| `-a FILE` | use a specific ImageBuilder archive |
| `-o DIR` | work dir (default `<openwrt-dir>/ib-work`, so this repo is only read) |
| `-x` | force re-extracting the ImageBuilder (automatic when the archive is newer than the extracted copy) |

From your build come `base-files`, `libc`, the kernel, the kmods (copied
into the ImageBuilder: a custom kernel's kmods aren't on the official
servers) and the local feed; everything else (busybox included) comes from
the official 25.12 repositories. So changing a regular package's build
options in `diffconfig` doesn't affect images: ship your own package in
`feed/` instead. Run `image.sh` on the same kind of host that ran
`build.sh` (the ImageBuilder carries that host's tools).

Output: `*-superwrt-efi.img.gz` (README "Disk layout"). The
ImageBuilder only makes what `mkdisk.sh` needs, the kernel and the erofs
rootfs (lz4hc: about 1.5× the size of xz squashfs, about 4× less CPU to
read): `image.sh` (and `diffconfig`, for future ImageBuilders) turn off
OpenWrt's x86 extras, the ext4 rootfs (uncompressed: it doesn't fit the
rootfs partition), the rootfs tarballs and the GRUB `*-combined*` images
(old layout; an older ImageBuilder's are moved to `grub-layout/`).

## Console and boot (`files/`, `diffconfig`)

### No console on the screen

The kernel is built without virtual terminals (`kernel-config`:
`# CONFIG_VT is not set`; the framebuffer text console goes with it): no
tty1…tty63, no login or shell on the screen, no kernel keyboard handling
(Ctrl+Alt+Fn, Ctrl+Alt+Del do nothing), and nothing typed in sway can reach
a console. The screen stays dark until desktop0's sway starts, and stays
dark if it stops; boot and kernel messages only go to the serial console.
(This replaces `vtguard`, which held and locked tty1; its source stays in
`feed/utils/vtguard`, it's no longer built or installed.)

On OpenWrt 25.12 this also needs
`patches/0001-kernel-cut-fbdev-out-of-the-DRM-kmod-chain.patch`, a backport
of the upstream change of that name: in 25.12 `kmod-drm` depends on
`kmod-fb`, and `kmod-fb` forces `CONFIG_VT=y`, `CONFIG_VT_CONSOLE` and the
framebuffer console; package settings are applied after `kernel-config`, so
they won. With the backport `kmod-fb` isn't pulled in (nor selectable on
x86/64). `kernel-config` also turns off the DRM fbdev emulation and the
fbdev layer: no `/dev/fb0` (otherwise drm and i915 would need fbdev helper
modules no package ships any more). `build.sh` checks all of it. On the box:
`zcat /proc/config.gz | grep -E '^CONFIG_VT=|^CONFIG_FRAMEBUFFER_CONSOLE=|^CONFIG_FB='`
prints nothing, and there's no `/dev/tty1` or `/dev/fb0`. Checked with `build.sh … prep` on a
v25.12.6 tree: the backport applies, `kmod-drm`, `kmod-drm-kms-helper`,
`kmod-drm-i915` and `kmod-backlight` stay selected, no `kmod-fb*` package
is, and the merged kernel config has the three symbols off (the kernel
itself not built there).

`files/etc/inittab` (shipped in the image; procd reads it before any boot
script runs) has only `/bin/login` (always asks for the password) on
`ttyS0`/`hvc0`. sysupgrade keeps `/etc/inittab`: a box first installed
from an older image keeps its old lines. A leftover `tty1` line is harmless
(no `/dev/tty1`; procd skips entries for missing devices), but a stock
`::askconsole:/usr/libexec/login.sh` line only asks for a password with
`ttylogin=1` in `/etc/config/system`; check with `cat /etc/inittab`.

Without a local console, admin access is SSH, the serial console or
Ctrl+Alt+0 in desktop0 (that one needs desktop0 running); debugging boot
problems needs the serial console.

The desktops (`/etc/init.d/desktop`, desktop0, Ctrl+Alt+0…6):
[`lxc/compositor.md`](lxc/compositor.md).

### Boot hardening (`diffconfig`)

- `# CONFIG_KERNEL_MAGIC_SYSRQ is not set`: SysRq is compiled out of the
  kernel. A `kernel.sysrq = 0` sysctl only takes effect at S11, so SysRq
  (e.g. Alt+SysRq+B) would still work during early boot.
- `CONFIG_TARGET_PREINIT_DISABLE_FAILSAFE=y`: no failsafe mode. Otherwise
  preinit offers "press [f] + enter" (a root shell without password) on
  every boot (and `failsafe=true` on the command line would do the same);
  with this set, preinit ignores both. Recovery is then by reflashing, not
  failsafe. OpenWrt's preinit still waits 4 s for a debug-level key with
  failsafe off; `files/lib/preinit/30_failsafe_wait` replaces it with no
  wait (remove the file if failsafe is turned back on).
- No GRUB, no editable command line: the firmware starts the UKI on the
  ESP,
  whose command line is part of the (signed) file. With Secure Boot (your
  own keys, `image.sh -k`) only your signed UKI boots, and the verified root
  can't be swapped. Still needed on the box: a firmware password and boot
  order lock, or anyone at the keyboard can switch Secure Boot off or boot
  other media.
- Kernel lockdown, confidentiality mode, from early boot (`kernel-config`,
  and `CONFIG_KERNEL_SECURITY=y` here: OpenWrt applies `.config`'s
  `CONFIG_KERNEL_*` after `kernel-config`). Root, including root in a
  privileged desktop, can't change the running kernel: no `/dev/mem`,
  `/dev/kmem`, `/dev/port`, `iopl`/`ioperm`, MSR writes, unsigned kexec,
  hibernation, ACPI table overrides, BPF kernel writes, and no unsigned
  kernel modules. Nor can it read kernel memory: no debugfs at all (a read
  gives "debugfs access is restricted"), no eBPF kernel reads (bpftrace,
  most of bcc), no `perf` on the kernel (kprobes and tracefs aren't in
  OpenWrt's kernel; `/proc/kcore` went with kexec, below). Networking, nftables, LXC (its cgroup
  device filters are eBPF without kernel reads), ZFS, efibootmgr and signed
  modules work as before (QEMU: booted, boot entry made, debugfs read refused).
- No kexec (`# CONFIG_KERNEL_KEXEC is not set`, `# CONFIG_KERNEL_CRASH_DUMP
  is not set` here; OpenWrt's x86 default has both on): no booting another
  kernel from the running one, so no way around Secure Boot that way, and
  no `/proc/kcore`. No kdump either (not used here).
- KASLR (`CONFIG_RANDOMIZE_BASE`, `CONFIG_RANDOMIZE_MEMORY`, off in
  OpenWrt): the kernel lands at a random address on every boot. `dmesg`
  is root only (`CONFIG_SECURITY_DMESG_RESTRICT`, an OpenWrt default), and
  OpenWrt's kernel has no `/proc/kallsyms` (`# CONFIG_KERNEL_KALLSYMS is
  not set`).
- Signed kmods: lockdown selects `CONFIG_MODULE_SIG` and refuses every
  unsigned module, and OpenWrt doesn't sign its kmods.
  `patches/0002-build-sign-kernel-modules-when-packaging.patch` signs every
  `.ko` when it is packaged (after stripping, which would drop the
  signature), with the kernel build's own key (`certs/signing_key.pem` in
  the kernel build directory: keep the build host safe; the key is made
  once and reused until the kernel is rebuilt from scratch, so single
  packages can still be rebuilt with `build.sh pkg`).
  `CONFIG_MODULE_SIG_FORCE=y` refuses unsigned modules in the signature
  check itself, not only through lockdown. Kmods from
  OpenWrt's servers are unsigned and won't load. The build host needs
  OpenSSL headers (e.g. `libssl-dev`) for the kernel's `sign-file`.
- Without Secure Boot all of this holds until the next reboot: root can
  change the boot partition. With it, only your signed UKI boots. `build.sh` checks the merged config, `.config`,
  the signing patch and the OpenSSL headers. On the box (no securityfs in
  OpenWrt's kernel, so no `/sys/kernel/security/lockdown`):
  `dmesg | grep -i 'locked down'` shows "Kernel is locked down from Kernel
  configuration". Signed modules still load at any time (e.g. dm-crypt
  when a LUKS disk is opened); `kernel.modules_disabled=1` would stop that
  too, but is off for now.

### Admin access

SSH, the serial console, Ctrl+Alt+0 in desktop0 (all ask for the root
password; set one with `passwd`, an empty one lets anyone in). There's no
boot menu or editable command line.

## FIDO keys

FIDO security keys (USB HID, e.g. YubiKey) for browsers in the desktops,
privileged or unprivileged. Only FIDO keys are passed (HID report descriptor
with usage page `0xF1D0`), never a keyboard or mouse.

- List the desktops: `uci set superwrt.fido=fido; uci set
  superwrt.fido.desktops='desktop1 desktop2'; uci commit superwrt`.
- In each one's LXC config:
  `lxc.mount.entry = /run/lxc-slots/desktopN/fido mnt/fido none bind,create=dir 0 0`
- `/etc/init.d/desktop restart`.

How: `/usr/libexec/superwrt/fido sync` (on every hidraw plug/unplug,
`/etc/hotplug.d/hidraw/50-fido`, and when a desktop starts) puts a node for
each key into the host folder `/run/lxc-slots/desktopN/fido`, mounted in the
desktop at `/mnt/fido`. At start the desktop gets `/dev/hidraw0..63` linked
there (a key's number is whatever the kernel hands out, 0-63) and, for a
desktop with its own device list (`lxc.cgroup2.devices.deny = a`), hidraw
allowed in it. The browser sees every hidraw device in `/sys/class/hidraw`
but can only open the keys. Browsers learn about new devices through udev
events, which a container doesn't get: plug the key in before starting the
browser (or restart it). Tested with LXC 5.0.3 (privileged and
unprivileged containers, a stand-in node); not yet with a real key.

## Install and upgrade

Use `*-superwrt-efi.img.gz` for installs and `sysupgrade`. Keep `-r` and
`-d` the same across upgrades (they are the partition sizes). Settings in
`/etc/config` and files on the keep lists survive an upgrade (the backup
goes through the ESP); packages added later with `apk add` don't, so keep
everything in `packages.txt`.

- **Install**: write the image to the disk (`dd`, from another system), or
  `sysupgrade` a box with another layout (the old GRUB or A/B one): it
  writes the whole image (asks first). The three partitions take 64 MiB +
  `-r` + `-d`, 448 MiB with the defaults; the rest of the disk stays free
  (partitions you add after p3 survive upgrades).
- **Upgrade** (`sysupgrade IMAGE`, a new build each time):
  1. checks: the image's build isn't on another disk, the running build's
     IDs are on one disk only, and the partition sizes match;
  2. stage 2 (RAM root): sets the new build's GUIDs on p1-p3 (`sfdisk`;
     the first time this also moves the backup GPT to the disk's end, where
     a `dd` install left it at the image's end), writes the image's p1-p3,
     puts the settings backup on p1, remakes the boot entry;
  3. reboot: the new build restores the settings into its fresh overlay.
- **From the A/B layout** (a box installed before this): its sysupgrade is
  still the A/B one and writes the new image into the other slot (p4-p6);
  the new build starts from there and the next upgrade writes the whole disk
  (the three-partition layout). With `sysupgrade -p` the A/B code writes the
  whole disk right away. Settings come along either way.
- **Different sizes** (`-r`, `-d`) or `sysupgrade -p`: the whole image is
  written (asks first), the old overlay is gone; the settings backup still
  comes back.
- **`/etc/config/fstab`** in the overlay comes from the settings backup,
  so after an upgrade its overlay UUID is the previous build's. That's
  harmless: extroot reads the image's own fstab (`/rom`) at boot, and
  normal mounts skip the `/overlay` entry. Edit mounts for other disks
  there as usual.
- **Secure Boot**: create a PK, KEK and db key once (e.g. `sbctl`, or
  `openssl` + efitools), enroll them in the box's firmware (setup mode),
  build with `-k` pointing at the db key, then switch Secure Boot on and
  set a firmware password. Keep the private keys off the box.
- **sysupgrade refuses**: an image whose build is on another disk ("already
  on /dev/…": build a new image), or a running build's ID on more than one
  disk ("found N times": unplug the clone or stick).

Tested in QEMU (OVMF, Secure Boot with own keys; kernel 6.12.112 from
OpenWrt 25.12.6's config plus `kernel-config`; OpenWrt 25.12.6 userspace
with its `sfdisk` and `efibootmgr`; erofs; 128 MiB rootfs and overlay):
- install by `dd` onto a bigger disk with an extra partition p4 added
  after p3; first boot from the firmware's removable path,
  `superwrt-boot` makes the `superwrt` entry, first in `BootOrder`;
- two sysupgrades (N1 → N2 → N3): p1-p3 written with new GUIDs, the
  entry remade for the new p1, settings kept, fresh overlay, p4 and its
  contents untouched; `sysupgrade -T` of the running build passes;
- from the A/B layout: the A/B code writes N2 into slot B (p4-p6), N2
  boots from p5 and its `superwrt-boot` replaces `superwrt-a` with
  `superwrt` (on p4); the next sysupgrade writes the whole disk, three
  partitions, entry on p1, settings kept through both steps.

Not tested yet: the box itself, a real OpenWrt-built kernel and
ImageBuilder run of this layout.
