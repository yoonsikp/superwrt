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

x86 `squashfs-combined-efi` image:

```
disk
├── p1  boot     ext4, ~16 MB: GRUB + kernel
└── p2  rootfs   size: image.sh -r (1024+ with desktop0)
     ├── squashfs       the image, read-only, mounted at /rom
     └── rootfs_data    rest of p2, created on first boot: /overlay
/ = overlayfs: /rom + /overlay (your changes; sysupgrade keeps listed files)
```

Other disks (e.g. one mounted on `/srv` for LXC containers) are yours.
desktop0's root filesystem is part of the squashfs
(`/usr/share/superwrt/desktop0`) and is used from `/rom`.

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
./image.sh -n lab -f firstboot/example.sh -r 1024 ~/openwrt
./image.sh -F files -F ~/desktop0-out -r 1024 ~/openwrt   # with desktop0
```

| Option | |
|---|---|
| `-p FILE` | package list (default `packages.txt`) |
| `-f FILE` | first-boot script → `/etc/uci-defaults/99-<name>`; runs again after every sysupgrade, so make it safe to repeat or once-only with a marker (see `firstboot/example.sh`) |
| `-F DIR` | extra files to put in the image; repeatable, applied in order (later ones win) |
| `-n NAME` | variant name: output in `<openwrt-dir>/ib-work/images/NAME/`, name in file names |
| `-r MB` | rootfs partition size (keep it the same across upgrades) |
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
  every boot, and GRUB's "OpenWrt (failsafe)" entry does the same via
  `failsafe=true`; with this set, preinit ignores both. Recovery is then by
  reflashing, not failsafe.
- Still open: GRUB lets anyone at the keyboard edit the kernel command
  line. Without VTs, `init=/bin/sh` no longer gives a shell on the screen
  (only on the serial console), but other parameters still change how the
  box boots. Closing that means a signed UKI booted directly by EFI with
  the command line built in, plus a firmware password / boot order lock
  against booting other media.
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
  change the boot partition. `build.sh` checks the merged config, `.config`,
  the signing patch and the OpenSSL headers. On the box (no securityfs in
  OpenWrt's kernel, so no `/sys/kernel/security/lockdown`):
  `dmesg | grep -i 'locked down'` shows "Kernel is locked down from Kernel
  configuration", and `sysctl kernel.modules_disabled` shows 1 once the
  desktops have started.

### Admin access

SSH, the serial console, Ctrl+Alt+0 in desktop0 (all ask for the root
password; set one with `passwd`, an empty one lets anyone in), or the
kernel command line in GRUB (`init=/bin/sh`, on the serial console since
there are no VTs), until that's closed.

## Install and upgrade

Use `*-squashfs-combined-efi.img.gz` for installs and `sysupgrade`. Keep
`-r` the same across upgrades. Settings in `/etc/config` and files on the
keep lists survive an upgrade; packages added later with `apk add` don't,
so keep everything in `packages.txt`.
