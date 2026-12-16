# Desktops from an image

How to make a desktop (desktop1 … desktop6) from an image built by one of
the scripts here, with an idmapped rootfs: its files keep the owners they
have inside (root 0, user 1000), and LXC maps them to the desktop's host
range at start.

| Script | Image |
|---|---|
| `build-brave-rootfs.sh` | Debian sid, Brave Origin on d0 (patched wlroots: sharp at a fractional scale), as user `brave` |
| `build-kde-rootfs.sh` | Debian sid, KDE Plasma at boot, as user `user` |
| `build-sway-rootfs.sh` | Debian 13, sway and Alacritty, behind a login screen (gtkgreet) |
| `build-uxplay-rootfs.sh` | Alpine, UxPlay (AirPlay mirroring) on d0 at boot, as user `uxplay`; no OpenRC (94 MB) |

Each writes `NAME.rootfs.tar.xz` and `NAME.meta.tar.xz`; it runs as a normal
user (mmdebstrap, uidmap, a range in `/etc/subuid` and `/etc/subgid`; see its
header; `build-uxplay-rootfs.sh`: Alpine's minirootfs instead of mmdebstrap). Copy both files to the box.

## Create

The example is desktop1, whose root is host uid 1000000 (to prevent conflict, desktop N:
N * 1000000).

1. **Network default** (once): `lxc-create` without `-f` takes
   `/etc/lxc/default.conf`, and OpenWrt's points at `lxcbr0`, which isn't
   used here:

   ```sh
   sed -i 's/^lxc.net.0.link = lxcbr0/lxc.net.0.link = br-lan/' /etc/lxc/default.conf
   ```

2. **Unpack, without a map,** into the desktops' folder (`option desktops`
   in `/etc/config/d0`; not LXC's own `/srv/lxc`, whose tools read
   every config there). No `-f`: the files are unpacked with their plain owners.

   ```sh
   lxc-create -P /srv/private/lxc -n desktop1 -t local -- --metadata NAME.meta.tar.xz --fstree NAME.rootfs.tar.xz
   ```

3. **Its slot:** `option container_name 'desktop1'` in slot '1' of
   `/etc/config/d0`. Nothing to add to the desktop's config: LXC never
   reads that file. The `d0` service gives LXC what `/usr/libexec/d0-sanitize`
   makes of it: unprivileged with the slot's ID range (N * 1000000), the
   rootfs (always `idmap=container,nodev`), the slot's folders, and of the
   file itself the network (`veth` on `br-lan`), MAC, host name and a render
   node's mount. The log names every other line (`logread -e d0`).
   Of LXC's stock files only `common.conf` is used: what `userns.conf` adds
   for an unprivileged container is written out, without its return of every
   capability to the container's root.
   Devices are allowed by rule, not by what files exist: the basics
   (`/dev/null`, terminals, ...) for every desktop. A further device needs
   two entries. The desktop's file asks for it, with its rule and its mount
   (`lxc.cgroup2.devices.allow = c 226:128 rwm` and the `renderD128` line),
   and the slot allows it by name in `/etc/config/d0`: `list allow 'gpu'`
   (also `fuse`, `tun`, `kvm`; `none` blocks them all). The default config
   allows `gpu` in every slot.
   A rootfs whose files are already owned by the slot's IDs on disk doesn't
   fit that: start it with `d0-start NAME --unsafe` and its own config.

4. **Start and check:**

   ```sh
   /etc/init.d/d0 restart
   lxc-attach -P /run/d0-lxc/lxc -n desktop1
   ```

## By hand

The `d0` service writes the lines below itself for a desktop in `/srv/private/lxc`. To
see how it works, or for a container you trust and run with LXC's own tools
(in `/srv/lxc`, `lxc-start -n NAME`), the same in its config, for slot 1; its
slot must be free in `/etc/config/d0` and the `d0` service started:

   ```
   # Guards against accidental starts as privileged
   lxc.mount.entry = /run/d0-lxc/guard mnt/unpriv none bind,ro,idmap=container,create=dir 0 0

   # Standard import for unprivileged containers
   lxc.include = /usr/share/lxc/config/userns.conf
   # Unique UID and GID
   lxc.idmap = u 0 1000000 65536
   lxc.idmap = g 0 1000000 65536
   # Make the rootfs appear with expected permissions; nodev: device files in it aren't opened
   # (a default: the container's root can remount without it, so keep device files out of a rootfs)
   lxc.rootfs.options = idmap=container,nodev
   # Our Wayland/PulseAudio mount, and devices mount
   lxc.mount.entry = /run/d0-lxc/1/slot mnt/slot none bind,create=dir 0 0
   lxc.mount.entry = /run/d0-lxc/1/dev mnt/dev none bind,ro,create=dir 0 0
   ```

   Take out the first five lines, then it becomes privileged again (container root becomes host root, with only namespace separation).

   A `reboot` inside such a container stops it (an LXC bug). The `d0` service works around that
   only for the desktops it starts itself.

## The UxPlay image

`build-uxplay-rootfs.sh` makes a desktop with no login and no desktop of its
own: BusyBox's init starts dhcpcd and UxPlay, which shows the phone's screen
fullscreen on the slot's workspace and plays its sound through the slot. It
decodes with VA-API on Intel (iHD, i965; also `xe`) and AMD (radeonsi), else
in software; `allow 'gpu'` in the slot. Its window keeps d0's screen on while
mirroring (`../patches/gstreamer`). `/etc/init.d/uxplay` picks the mode at
each start and logs it to the console (`lxc-console`). Settings (name, mode,
size, delay): `/etc/uxplay.conf`, then `pkill uxplay` (init starts it again).
There is no apk: rebuild to update.

Phones find it through Avahi (with D-Bus, started by init), on every
interface. The network is dhcpcd's (`/etc/dhcpcd.conf`): `eth0` and d0's
extra interfaces, `d0-DEVICE` (on the host's DEVICE, e.g. `d0-phy0-sta0`),
also one that appears later. An extra interface gets an address on its
network but no default route or DNS (those stay `eth0`'s, through OpenWrt):
phones on both networks see it.
IPv6 link-local addresses aren't made from the MAC (a dhcpcd hook), so an
ipvlan, which shares the host's MAC, doesn't take the host's.

## Notes

- The filesystem under `/srv/private/lxc` must support idmapped mounts: ext4,
  btrfs, xfs, OpenZFS 2.2+. Mount the desktops' disk there (the image makes
  `/srv/private`, mode 700). Only root may enter `/srv/private`: a desktop's
  files keep the IDs it sees, so its setuid programs (`sudo`) are root's on the
  host too, and no host service may reach them. `/etc/init.d/d0` logs a warning
  if no folder on the way to `option desktops` is root-only.
- Moving data from an older desktop whose files are shifted (e.g. owned by
  3001000): `rsync -a --chown=1000:1000 OLD/rootfs/home/USER/ /srv/private/lxc/desktopN/rootfs/home/USER/`.

## Disks for desktops

A slot's desktop gets a folder of the host by a line in its slot in
`/etc/config/d0`, not in its own config (a mount line there is left out):
`list share 'movies:/mnt/media'` is `/mnt/d0/movies` in the desktop,
`list share '/mnt/media'` is `/mnt/d0/media`. It is writable; `d0-start`
reports a share it can't use and starts the desktop without it.
`/etc/hotplug.d/block/05-mnt-shared` makes `/mnt` a shared mount at boot, so the
desktop sees disks mounted inside a shared folder of it later, and loses
them on unplug, without a restart. Mount disks inside such a folder
(`/mnt/X/disk`), never on it, or a replug won't reach the desktop; a folder
listed by several slots is shared between them.

A disk without owners (FAT, exFAT, NTFS) is the same for every desktop:
mount it with `fmask=0000,dmask=0000,nosuid,nodev`, and it shows as `nobody`
inside, readable and writable by all.

A disk with owners (ext4, btrfs, ZFS 2.2+) shows them as `nobody` through
`share`. `list share_idmap 'data:/mnt/data'` gives the slot's desktop that
one disk with its owners as the desktop's own: its user 1000 is the disk's
1000, its root the disk's root, in every slot that lists it. The path has
to be where the disk is mounted, and mounted with `nosuid,nodev`, or the
share isn't used: a setuid file made by one desktop's root would work in
the next. It is the disk as mounted when the desktop starts: one mounted
later, or inside it, isn't there (restart the desktop), and the desktop
keeps the disk in use until it stops, also after `umount` on the host.

Only some owners, or a disk that comes and goes while the desktop runs: an
idmapped bind per desktop, made on the box with util-linux mount inside a
folder the slot has as `share`; for desktop3 (root 3000000) and user 1000:
`/usr/bin/mount --bind -o X-mount.idmap='b:1000:3001000:1' /mnt/data /mnt/X/data`.
Only the mapped IDs work there: folders written to must be owned by 1000 on
the disk (`chown 1000:1000` the top once), and root inside can't create
files (`EOVERFLOW`). To allow root too, as root on the disk (so only with
`nosuid,nodev`): `X-mount.idmap='b:0:3000000:1 b:1000:3001000:1'`. Mount
the disk itself `nosuid,nodev`, and unmount the binds before the disk when
it goes. Tested on the box with tmpfs and ZFS 2.4.5.

For a group on such a disk, map the users who write as well as the group
(a new file needs a mapped owner): for desktop3,
`X-mount.idmap='u:1000:3001000:1000 g:1000:3001000:1000 g:2000:3002000:1'`
(users and groups 1000-1999, group 2000). On the disk, a folder owned by
`1000:2000`, mode `2775` (new files get group 2000); in the desktop,
`groupadd -g 2000 share`, `usermod -aG share USER`, and umask 002 for those
users so their files stay group-writable.

Read-only isn't offered for a slot's desktop yet: its root can make a
read-only bind writable again (tested). For a desktop started with
`--unsafe`, read-only is simplest without hotplug: a line in its config,
`lxc.mount.entry = /mnt/data mnt/data none bind,ro,idmap=container,optional,create=dir 0 0`
(LXC makes it read-only before the desktop sees it; `idmap=container` maps
the owners through the desktop's own map). A `ro` bind made into a shared
folder instead arrives writable, since the read-only switch comes after the
copy. After an unplug that desktop keeps a dead, read-only copy until it
restarts, and sees the disk again after a restart. ZFS is the exception:
its pool is suspended on unplug, not unmounted (programs reading it wait),
and resumed on replug (`90-zfs-resume`), so the same bind works again
without a restart, unless the pool was exported or imported anew.
