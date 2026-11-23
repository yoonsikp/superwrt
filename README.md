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
| `feed/` | local package feed: `hid-multitouch-custom`, `openzfs` |
| `firstboot/` | first-boot (uci-defaults) scripts for `image.sh -f` |
| `files/` | files overlay for `image.sh -F files`: the tty1 desktop session |
| `lxc/` | scripts for the GUI container (`udev-seat.sh`) and notes |
| `kernel-config` | optional extra kernel symbols (`CONFIG_FOO=y` lines) |
| `patches/` | optional patches applied to the OpenWrt tree |
| `zfs.md` | how the OpenZFS packages fit together |
| `TODO.md` | open items |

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
4. **`/dev/fb0`.** Before the upstream fbdev split (all 25.12 releases)
   `kmod-fb` provides it; after it (main since 2026-09-26)
   `CONFIG_FB_DEVICE=y` goes into `env/kernel-config`. That file is only
   rewritten when its contents change.
5. **Config.** `diffconfig` → `.config` → `make defconfig`. If the result is
   identical to the previous `.config`, the old file (and its timestamp) is
   kept.
6. **Checks:** x86/64 target, the hid-multitouch module, `/dev/fb0` settings.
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
```

| Option | |
|---|---|
| `-p FILE` | package list (default `packages.txt`) |
| `-f FILE` | first-boot script → `/etc/uci-defaults/99-<name>` |
| `-F DIR` | extra files to put in the image |
| `-n NAME` | variant name: output in `<openwrt-dir>/ib-work/images/NAME/`, name in file names |
| `-r MB` | rootfs partition size (keep it the same across upgrades) |
| `-P NAME` | profile (default `generic`) |
| `-a FILE` | use a specific ImageBuilder archive |
| `-o DIR` | work dir (default `<openwrt-dir>/ib-work`, so this repo is only read) |
| `-x` | force re-extracting the ImageBuilder (automatic when the archive is newer than the extracted copy) |

It copies this build's kmods and the local feed's packages into the
ImageBuilder, because a custom kernel's kmods aren't on the official
servers; other packages come from the official 25.12 repositories. Run it on
the same kind of host that ran `build.sh` (the ImageBuilder carries that
host's tools).

### Desktop session on the console (`files/`)

`./image.sh -F files ...` replaces OpenWrt's tty1 login (which gives a root
shell without a password) with a desktop session. There is no local shell
or menu:

- `/etc/inittab` (shipped in the overlay, so procd reads it on the first
  boot; a first-boot script can't do this, procd reads inittab before the
  boot scripts run): `tty1::respawn:/usr/libexec/desktop-session.sh`, and
  `ttyS0`/`hvc0` on `/bin/login`, which always asks for the root password.
  `/etc/uci-defaults/95-desktop-session` fixes the `tty1` line on boxes
  whose old inittab was kept by sysupgrade (from the next boot).
- The session clears the screen and hides the cursor, then holds the
  console under `vtguard` (local
  feed, `feed/utils/vtguard`) for as long as the system runs: VT switching
  locked and the console keyboard off (`K_OFF`). The screen stays black and
  deaf. sway never takes over the VT from inside a container, so without
  this every key typed in sway would also reach the console, and Ctrl+C,
  Ctrl+Alt+Fn and Ctrl+Alt+Del would act on it. sway still gets all keys
  (it reads evdev directly). Kernel messages still appear on the console
  (loglevel unchanged). `vtguard` logs to syslog (`logread -e vtguard`):
  the lock, errors, and when it ends.
- procd starts `respawn` entries before the boot scripts, so the console
  is locked from the start of boot.
- `/etc/init.d/desktop` starts the desktop container (`CONTAINER`, default
  `jellyfin`) at `START=99`: after S95 `done` (which runs `/etc/rc.local`),
  so kmods, `fstab` mounts and the network are up. The container boots its
  own GUI. **Disabled by default**: turn on autostart once with
  `/etc/init.d/desktop enable` (also `start|stop|restart|disable`). The
  enable state survives sysupgrade (`/lib/upgrade/keep.d/desktop` keeps the
  `/etc/rc.d` links).

Admin access: SSH, the serial console (password), or the kernel command
line in GRUB (e.g. `init=/bin/sh`). Set a root password with `passwd`: with
an empty one `login` lets anyone in. `vtguard` is in `packages.txt`; it comes from your build,
like the kmods.

Only `base-files`, `libc`, the kernel, your kmods and the local feed come
from your build; other packages (busybox included) come from the official
repositories. So changing a regular package's build options in `diffconfig`
does not affect images; ship your own package in `feed/` instead.

### Boot-time console hardening (`diffconfig`)

- `# CONFIG_KERNEL_MAGIC_SYSRQ is not set`: SysRq is compiled out of the
  kernel. A `kernel.sysrq = 0` sysctl only takes effect at S11, so SysRq
  (e.g. Alt+SysRq+B) would still work during early boot.
- `CONFIG_TARGET_PREINIT_DISABLE_FAILSAFE=y`: no failsafe mode. Otherwise
  preinit offers "press [f] + enter" (a root shell without password) on
  every boot, and GRUB's "OpenWrt (failsafe)" entry does the same via
  `failsafe=true`; with this set, preinit ignores both. Recovery is then by
  reflashing, not failsafe.
- Still open: GRUB lets anyone at the console edit the kernel command line
  (e.g. `init=/bin/sh`). Closing that means a signed UKI booted directly by
  EFI with the command line built in, plus a firmware password / boot
  order lock against booting other media.

For installs and `sysupgrade`, use
`*-squashfs-combined-efi.img.gz`. Settings in `/etc/config` survive an
upgrade; packages added later with `apk add` don't, so keep everything in
`packages.txt`.
