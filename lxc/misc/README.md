# Desktops from an image

How to make a desktop (desktop1 … desktop6) from an image built by one of
the scripts here, with an idmapped rootfs: its files keep the owners they
have inside (root 0, user 1000), and LXC maps them to the desktop's host
range at start. How desktop0 and the slots work: `compositor.md`.

| Script | Image |
|---|---|
| `build-brave-rootfs.sh` | Debian 13, Brave straight on desktop0, as user `brave` |
| `build-kde-rootfs.sh` | Debian sid, KDE Plasma at boot, as user `user` |
| `build-sway-rootfs.sh` | Debian 13, sway and Alacritty, behind a login screen (gtkgreet) |

Each writes `NAME.rootfs.tar.xz` and `NAME.meta.tar.xz`; it runs as a normal
user (mmdebstrap, uidmap, a range in `/etc/subuid` and `/etc/subgid`; see its
header). Copy both files to the box.

## Create

The example is desktop3, whose root is host uid 3000000 (desktop N:
N * 1000000).

1. **Its range for root**, in `/etc/subuid` and `/etc/subgid` (newuidmap and
   newgidmap check them when it starts, root included); once per desktop,
   if not there already:

   ```sh
   grep -q '^root:3000000:65536$' /etc/subuid || echo root:3000000:65536 >> /etc/subuid
   grep -q '^root:3000000:65536$' /etc/subgid || echo root:3000000:65536 >> /etc/subgid
   ```

2. **Network default** (once): `lxc-create` without `-f` takes
   `/etc/lxc/default.conf`, and OpenWrt's points at `lxcbr0`, which isn't
   used here (LuCI's create uses it too):

   ```sh
   sed -i 's/^lxc.net.0.link = lxcbr0/lxc.net.0.link = br-lan/' /etc/lxc/default.conf
   ```

3. **Unpack, without a map.** No `-f`: the container is privileged for now,
   so the files are unpacked with their plain owners.

   ```sh
   lxc-create -n desktop3 -t local -- --metadata NAME.meta.tar.xz --fstree NAME.rootfs.tar.xz
   chmod 700 /srv/lxc/desktop3
   ```

   The `chmod` matters: the rootfs now holds real root-owned (setuid)
   files on the box, so only root may get in. Check the owners:
   `ls -ln /srv/lxc/desktop3/rootfs/home` shows the user as 1000.

4. **Make it unprivileged, and its slot.** The image brought LXC's base and
   the devices (`desktop.conf`); the config also has the network, a MAC and
   the hostname from step 2. Append to `/srv/lxc/desktop3/config`:

   ```
   lxc.include = /usr/share/lxc/config/userns.conf
   lxc.idmap = u 0 3000000 65536
   lxc.idmap = g 0 3000000 65536
   lxc.rootfs.options = idmap=container
   lxc.mount.entry = /run/desktop-lxc/3/share mnt/slot none bind,create=dir 0 0
   ```

   Don't start it before this: until then it's privileged, its root the
   box's root. On purpose, for finding out whether a problem comes from the
   map: take out the first four lines; the files' owners fit either way.

5. **Start and check:**

   ```sh
   lxc-start -n desktop3
   ls -ln /srv/lxc/desktop3/rootfs/home     # on disk: 1000
   ps | grep brave                          # running: 3001000
   ```

   `/etc/init.d/desktop` starts it at boot from then on.

## Notes

- The filesystem under `/srv/lxc` must support idmapped mounts: ext4,
  btrfs, xfs, OpenZFS 2.2+. Tested with ZFS 2.4.5 (desktop3, Brave).
- Moving data from an older desktop whose files are shifted (e.g. owned by
  3001000): `rsync -a --chown=1000:1000 OLD/rootfs/home/USER/ /srv/lxc/desktopN/rootfs/home/USER/`.

## Disks for desktops

`/etc/init.d/mount_propagate` makes `/mnt` a shared mount at boot, so a
desktop given a folder of it sees disks mounted inside that folder later,
and loses them on unplug, without a restart:
`lxc.mount.entry = /mnt/X mnt/X none rbind,rslave,create=dir 0 0` in its
config. Mount disks inside such a folder (`/mnt/X/disk`), never on it, or a
replug won't reach the desktop; a folder listed by several desktops is
shared between them. A disk without owners (FAT, exFAT, NTFS) is the same
for every desktop: mount it with `fmask=0000,dmask=0000,nosuid,nodev`, and
it shows as `nobody` inside, readable and writable by all. A disk with
owners (ext4, btrfs, ZFS 2.2+) gets an idmapped bind per desktop, made on
the box with util-linux mount, so its user 1000 owns the files as on the
disk; for desktop3 (root 3000000):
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

Read-only for one desktop is simplest without hotplug: a line in its config,
`lxc.mount.entry = /mnt/data mnt/data none bind,ro,idmap=container,optional,create=dir 0 0`
(LXC makes it read-only before the desktop sees it; `idmap=container` maps
the owners through the desktop's own map). A `ro` bind made into a shared
folder instead arrives writable, since the read-only switch comes after the
copy. After an unplug that desktop keeps a dead, read-only copy until it
restarts, and sees the disk again after a restart. ZFS is the exception:
its pool is suspended on unplug, not unmounted (programs reading it wait),
and resumed on replug (`90-zfs-resume`), so the same bind works again
without a restart, unless the pool was exported or imported anew.
