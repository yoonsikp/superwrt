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

Built by `image.sh` (`mkdisk.sh`) as `*-superwrt-efi.img.gz`, a whole-disk
GPT image. No GRUB: the firmware starts the UKI on p1 directly.

```
disk (GPT, the box's fixed disk GUID)
├── p1  kernel        64 MiB ESP (FAT): \EFI\BOOT\BOOTX64.EFI = UKI: kernel +
│                     command line (verity table with the root hash), signed
│                     for Secure Boot with image.sh -k; sysupgrade's
│                     settings backup on the way through
├── p2  rootfs        size image.sh -r (1024+ with desktop0): the squashfs,
│                     verified by dm-verity (/ is /dev/dm-0, read-only),
│                     its hash tree right after it
└── p3  rootfs_data   size image.sh -d (default 1024 MiB): f2fs, /overlay,
                      mounted by extroot (/etc/config/fstab in the image,
                      by the box's filesystem UUID)
/ = overlayfs: /rom (verified) + /overlay (your changes; sysupgrade keeps
listed files)
```

- **Fixed IDs per box** (`image.sh -b FILE`): the disk GUID, the three
  partition GUIDs and p3's filesystem UUID. The kernel finds p2 by its GUID
  (`dm-mod.create` in the UKI), extroot p3 by its UUID, sysupgrade and
  preinit the disk by its GUID. Every image of a box must use the same file;
  a second box needs its own.
- **dm-verity**: the kernel sets up the verified root itself (`dm-init`, no
  initramfs). Every read of `/rom` is checked against the root hash in the
  UKI's command line; a changed block gives a read error. The hash tree is
  in p2, not p1: dm-verity holds its devices exclusively, and p1 must stay
  mountable (preinit, sysupgrade).
- **Why a UKI**: with Secure Boot, the firmware checks the signature of the
  file it starts, not a command line it passes. The command line carries
  the root hash, so it has to be inside the signed file, and the root hash
  only exists once the rootfs is built (after the kernel), so it can't be
  compiled into the kernel. `ukify` combines systemd's EFI stub, the kernel
  and the command line; with Secure Boot on, the stub ignores a command line
  passed by the firmware.
- **Duplicate IDs**: a second disk with the same IDs (a clone, a stick with
  this box's image) could be taken at boot. sysupgrade refuses to run while
  any of the box's IDs is on more than one disk, and refuses an image for
  another box (different disk GUID).

Other disks (e.g. one mounted on `/srv` for LXC containers) are yours.
desktop0's root filesystem is part of the squashfs
(`/usr/share/superwrt/desktop0`) and is used from `/rom`.

Files: `mkdisk.sh` (the image), `files/lib/upgrade/platform.sh`
(sysupgrade, replaces OpenWrt's x86 one), `files/lib/upgrade/superwrt-disk.sh`
(helpers), `files/lib/preinit/79_move_config` (settings backup from p1).
Build-host tools for `mkdisk.sh`: `sgdisk`, `mkfs.fat` + mtools,
`mkfs.f2fs`, `veritysetup`, `ukify` + systemd's `linuxx64.efi.stub` (Debian:
gdisk, dosfstools, mtools, f2fs-tools, cryptsetup-bin, systemd-ukify,
systemd-boot-efi).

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
./image.sh -b BOXFILE [options] <openwrt-dir>
./image.sh -b ~/box1.ids -n lab -f firstboot/example.sh -r 1024 ~/openwrt
./image.sh -b ~/box1.ids -k ~/sb-keys -F files -F ~/desktop0-out -r 1024 ~/openwrt   # with desktop0
```

| Option | |
|---|---|
| `-p FILE` | package list (default `packages.txt`) |
| `-f FILE` | first-boot script → `/etc/uci-defaults/99-<name>`; runs again after every sysupgrade, so make it safe to repeat or once-only with a marker (see `firstboot/example.sh`) |
| `-F DIR` | extra files to put in the image; repeatable, applied in order (later ones win) |
| `-n NAME` | variant name: output in `<openwrt-dir>/ib-work/images/NAME/`, name in file names |
| `-r MB` | rootfs partition size, p2 (keep it the same across upgrades); also holds the hash tree (~1/128 of the squashfs) |
| `-b FILE` | the box's fixed disk IDs (required); created with fresh IDs if missing: keep it, one per box |
| `-k DIR` | sign the UKI for Secure Boot with `DIR/db.key` + `DIR/db.crt` (your db key, enrolled in the box's firmware) |
| `-d MB` | overlay partition size, p3 (default 1024; keep it the same across upgrades) |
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

Output: `*-superwrt-efi.img.gz` (README "Disk layout"). The ImageBuilder's
own `*-combined*` images (GRUB, old layout) are moved to `grub-layout/`;
they don't fit the box any more.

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
  failsafe.
- No GRUB, no editable command line: the firmware starts the UKI on p1,
  whose command line is part of the (signed) file. With Secure Boot (your
  own keys, `image.sh -k`) only your signed UKI boots, and the verified root
  can't be swapped. Still needed on the box: a firmware password and boot
  order lock, or anyone at the keyboard can switch Secure Boot off or boot
  other media.
- Kernel lockdown, integrity mode, from early boot (`kernel-config`, and
  `CONFIG_KERNEL_SECURITY=y` here: OpenWrt applies `.config`'s
  `CONFIG_KERNEL_*` after `kernel-config`). Root, including root in a
  privileged desktop, can't change the running kernel: no `/dev/mem`,
  `/dev/kmem`, `/dev/port`, `iopl`/`ioperm`, MSR writes, unsigned kexec,
  hibernation, ACPI table overrides, BPF kernel writes, most of debugfs, and
  no unsigned kernel modules.
- Signed kmods: lockdown selects `CONFIG_MODULE_SIG` and refuses every
  unsigned module, and OpenWrt doesn't sign its kmods.
  `patches/0002-build-sign-kernel-modules-when-packaging.patch` signs every
  `.ko` when it is packaged (after stripping, which would drop the
  signature), with the kernel build's own key (`certs/signing_key.pem` in
  the kernel build directory: keep the build host safe). Kmods from
  OpenWrt's servers are unsigned and won't load. The build host needs
  OpenSSL headers (e.g. `libssl-dev`) for the kernel's `sign-file`.
- On top, `/etc/init.d/desktop` sets `kernel.modules_disabled=1` before it
  starts any desktop: no more modules, signed or not, until reboot
  (`kmodloader` has loaded every installed module at boot; a kmod installed
  later needs a reboot).
- Without Secure Boot all of this holds until the next reboot: root can
  change the boot partition. With it, only your signed UKI boots. `build.sh` checks the merged config, `.config`,
  the signing patch and the OpenSSL headers. On the box (no securityfs in
  OpenWrt's kernel, so no `/sys/kernel/security/lockdown`):
  `dmesg | grep -i 'locked down'` shows "Kernel is locked down from Kernel
  configuration", and `sysctl kernel.modules_disabled` shows 1 once the
  desktops have started.

### Admin access

SSH, the serial console, Ctrl+Alt+0 in desktop0 (all ask for the root
password; set one with `passwd`, an empty one lets anyone in). There's no
boot menu or editable command line.

## Install and upgrade

Use `*-superwrt-efi.img.gz` for installs and `sysupgrade`. Keep `-b` (the
box's ID file), `-r` and `-d` the same across upgrades. Settings in
`/etc/config` and files on the keep lists survive an upgrade (the backup
goes through p1); packages added later with `apk add` don't, so keep
everything in `packages.txt`.

- **First install of this layout**, on a box with the old GRUB layout: the
  partition table changes, so sysupgrade writes the whole disk (it asks
  first), or write the image with `dd` from another system. The old overlay
  is replaced; settings kept by sysupgrade come back.
- **Secure Boot**: create a PK, KEK and db key once (e.g. `sbctl`, or
  `openssl` + efitools), enroll them in the box's firmware (setup mode),
  build with `-k` pointing at the db key, then switch Secure Boot on and
  set a firmware password. Keep the private keys off the box.
- **sysupgrade refuses**: an image for another box ("Image is for another
  box"), or any of the box's IDs on more than one disk ("found N times":
  unplug the clone or stick).

Tested in QEMU (OVMF, Secure Boot with own keys; kernel 6.12.112 from
OpenWrt 25.12.6's config plus `kernel-config`; OpenWrt 25.12.6 userspace):
signed UKI boots and an unsigned one is refused; verified root, a changed
squashfs byte gives a read error; overlay on p3 by extroot, persistent;
sysupgrade with kept settings (p1-p3 written, settings back, new version);
refusals for another box's image and for a cloned disk. Not tested yet:
the box itself, the full-image path (layout change), a real OpenWrt-built
kernel and ImageBuilder run.
