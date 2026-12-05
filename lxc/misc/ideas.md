# Ideas: unprivileged containers

Desktops can be unprivileged now (`compositor.md`, "Unprivileged
desktop"; tested with desktop2); desktop0 and desktop1 are privileged:
their root is host root, so everything in `compositor.md` holds against a compromised *app or
user* in a desktop, but not against root in it. Unprivileged containers
(root mapped to an unprivileged host uid range) make the container the
actual boundary.

## Desktops (desktop1 … desktop6): the easy part

With the compositor in desktop0, a desktop needs almost nothing from the
host:

- its slot socket (`/run/display/desktopN/wayland-0`, mode 0777): works
  with any uid map;
- optionally `/dev/dri/renderD128` for GPU rendering: needs an owner/group
  the container has (below);
- no `card0`, `/dev/input`, `/dev/tty*` or seatd.

So: an `lxc.idmap` for the container, its rootfs shifted or idmapped
(below), and the render node made accessible.

## desktop0: harder, and less needed

desktop0 needs `card0`, `renderD128` and the built-in input nodes, and its
rootfs is the read-only squashfs from `/rom`, with every file owned by root.
It runs no apps and has no network, so it can stay privileged at first.
Unprivileged, it would need the device ownership below, and its root-owned
files would show up as `nobody` (readable through the "other" bits, but
not `/etc/shadow`, which `su` in `display-init` may need). Untested.

## Device ownership

Host uid/gid 0 isn't mapped into an unprivileged container, so host
`root:root` nodes show up as `nobody`, and `crw------- root root` devices
can't be opened, not even by container root. Give them a group the
container has:

**Map one host group 1:1** (e.g. gid 44 for video/render):

```
lxc.idmap = u 0 100000 65536
lxc.idmap = g 0 100000 44
lxc.idmap = g 44 44 1          # host gid 44 = container gid 44
lxc.idmap = g 45 100045 65491
```

and on the host, before the container starts:

```sh
chgrp 44 /dev/dri/renderD128 && chmod 660 /dev/dri/renderD128
```

`/dev` is rebuilt at boot and on hotplug, so this belongs in an
`lxc.hook.pre-start` script. For desktop0, the same hook can give gid 44
only to the DRM nodes and the built-in input devices (the bus list in
`udev-seat.sh`), so devices plugged in later stay `root 0600` and can't be
opened inside at all.

(Alternative: `chown 100000:100000 <node>`, i.e. hand the node to container
root; then anything using the GPU there has to run as root.)

Don't pass `/dev/uinput` (`c 10:223`): it creates virtual input devices.

## Rootfs ownership

An unprivileged container expects its files shifted by the map (uid 0 →
100000, …):

1. **Shift once** (`lxc-usernsexec` or a uid-shift script over the rootfs).
   Back it up first.
2. **Idmapped rootfs** (`lxc.rootfs.options = idmap=container`): the kernel
   translates on the fly; needs a filesystem that supports idmapped mounts
   (ext4 yes, ZFS ≥ 2.2). desktop0 uses it (its `/rom` rootfs); for the
   desktops, see the plan below.

## Plan: idmapped desktops, host IDs from the slot

Today a desktop's rootfs stores host IDs (desktop1: root 1000000, its user
1001000), so its map can never change. Instead: store the IDs it sees inside
(root 0, user 1000), as desktop0 does, and let the slot set the map. Untested.

**Create** privileged (no `lxc.idmap` in the create config: the download
template unpacks plain 0/1000; no `lxc-usernsexec`), then add:

```
lxc.include = /usr/share/lxc/config/userns.conf
lxc.idmap = u 0 2000000 65536        # rewritten by /etc/init.d/desktop
lxc.idmap = g 0 2000000 65536
lxc.rootfs.options = idmap=container
```

**Start:** for a config with `idmap=container`, `/etc/init.d/desktop`
rewrites the map from the slot in the config file itself (so LuCI and
`lxc-attach` see what runs), then starts it:

```sh
id=$((n * 1000000))
sed -i '/^[[:space:]]*lxc\.idmap[[:space:]]*=/d' "$LXCPATH/$c/config"
printf 'lxc.idmap = u 0 %s 65536\nlxc.idmap = g 0 %s 65536\n' "$id" "$id" >> "$LXCPATH/$c/config"
```

- The minimum-ID check goes away (no other map can run); `entry_point_up`
  chowns to `$id`.
- Extra `lxc.idmap` lines (pass-throughs such as `g 44 44 1`) are dropped
  at every start: the script owns the map.
- `/etc/subuid` and `/etc/subgid` ship one line for slots 1-6:
  `root:1000000:6000000` (lxc-unprivileged's newuidmap checks them, root
  included).
- Privileged desktops (no map, no `idmap=container`) are left alone.

**Gains:** a desktop moves slots by renaming its folder and changing N in
its slot mount (no chown); no collisions; a rootfs copied to another box
works with that box's ranges.

**Costs, checks:**
- The filesystem under `/srv/lxc` must support idmapped mounts (ext4,
  f2fs, btrfs, xfs, OpenZFS 2.2+): try once on a ZFS-backed `/srv`.
- On the host the rootfs holds real root-owned setuid files (as a
  privileged container's does): `/srv/lxc/desktopN` must stay root 0700.
- Migrating desktop1 (stored 1000000+): a chown loop clears setuid bits and
  leaves v3 file capabilities pointing at 1000000. Simpler: a fresh
  `lxc-create` as above, then copy `/home` over (owners shifted down by
  1000000; no setuid files there) with `rsync -a --numeric-ids`.

### Shared disks between desktops

One host mount, one idmapped bind per desktop, each with that desktop's
map; util-linux `mount` (`mount-utils`, packages.txt) makes them:

```sh
mount -o nosuid,nodev /dev/sdb1 /mnt/data                                      # once
mount --bind -o X-mount.idmap='b:1000:1001000:1' /mnt/data /srv/share/1/data   # desktop1
mount --bind -o X-mount.idmap='b:1000:2001000:1' /mnt/data /srv/share/2/data   # desktop2
```

- Files on disk belong to 1000; every desktop's user 1000 sees them as its
  own. No shared group (which the map rewrite would drop anyway), no chown;
  the disk reads the same on any machine.
- Only user 1000 is mapped: anything else shows as `nobody`, and a
  desktop's root can't write there (no root setuid files on the share).
- Hotplug: each desktop gets its folder once, with propagation
  (`lxc.mount.entry = /srv/share/N mnt/share none rbind,rslave,create=dir 0 0`,
  `/srv/share/N` a shared mount, owned by the desktop's root, 0711 (0700
  keeps its users out), under a root 0711 `/srv/share`); binds made there
  later arrive inside, still idmapped (the kernel copies the mapping with
  the mount). Tested on the box with tmpfs and ZFS 2.4.5 (desktop1, root
  at 300000: `b:1000:301000:1`).
- Writes need a mapped owner: a desktop user can only write in folders
  owned by 1000 on the disk (the kernel refuses writes to files and
  folders whose owner the idmap doesn't map, whatever their mode), so
  `chown 1000:1000` the disk's top folder once. Root in the desktop can't
  create files at all (`EOVERFLOW`: it has no mapping).
- FAT, exFAT, NTFS can't be idmapped (and a second mount reuses the
  first's `uid=`): `fmask=0111,dmask=0000,noexec` and plain binds;
  `nobody` inside, but writable. `/mnt` must be root 0700, so host users
  can't reach the disk directly.
- Needs: a script run when a disk is mounted, making the binds for the
  desktops listed for it (e.g. `list share 'data'` in `/etc/config/desktop`).

### A dataset owned by one desktop (`zfs zone`)

OpenZFS 2.2+ can hand a dataset to a user namespace: `zfs set zoned=on
card/x`, then `zfs zone /proc/PID/ns/user card/x` (PID: a process in the
desktop); `zfs unzone` takes it back. Root in the desktop then mounts it and
manages it itself (child datasets, snapshots, properties), through `/dev/zfs`
and ZFS tools of the box's version in the desktop. Untested here.

- Files are stored with host IDs (300000+), as in a shifted rootfs, not
  plain 0 and 1000 as with idmapped binds.
- Tied to one namespace: every start of the desktop makes a new one, so the
  box has to zone it again each time (e.g. from `/etc/init.d/desktop`).
- `/dev/zfs` gives the desktop ZFS's whole control interface: more to trust
  than a bind. For sharing between desktops, idmapped binds are simpler;
  this is for one desktop that should own its snapshots.

## To do

- [x] One desktop unprivileged: idmap, rootfs from `lxc-create -t download`,
      slot through `/run/lxc-slots` (`compositor.md`). Slot socket works.
- [ ] GPU rendering in an unprivileged desktop on the box (`renderD128`
      ownership, above, if it isn't 0666).
- [x] desktop0 unprivileged (host 100000, idmapped `/rom` rootfs).
- [ ] Idmapped desktops with slot-derived IDs (plan above): test idmapped
      `/srv/lxc` on ZFS, then the map rewrite, then desktop1's migration.
- [x] Shared disks (plan above): an idmapped bind survives propagation
      into a running desktop (tested: tmpfs, ZFS 2.4.5).
- [ ] Shared disks: the script that makes the binds when a disk is
      mounted (`list share` in `/etc/config/desktop`).
