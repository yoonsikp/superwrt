# Ideas: unprivileged containers

Ideas not built yet. What is done: desktop0 and the desktops unprivileged
(`compositor.md`), shared disks (`README.md`).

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
`lxc.hook.pre-start` script. (desktop0 needs none of this: the host's
`/usr/libexec/desktop0-devices` hands its device files to its root group.)

(Alternative: `chown 100000:100000 <node>`, i.e. hand the node to container
root; then anything using the GPU there has to run as root.)

Don't pass `/dev/uinput` (`c 10:223`): it creates virtual input devices.

## Plan: a desktop's host IDs from its slot

A desktop's rootfs stores the IDs it sees inside (root 0, user 1000) and is
idmapped (`README.md`, "Create"; works on ZFS), so its map can be any range.
The map is still typed into its config by hand. Instead `/etc/init.d/desktop`
could write it from the slot number at every start, in the config file
itself (so LuCI and `lxc-attach` see what runs). Not built.

```sh
id=$((n * 1000000))
sed -i '/^[[:space:]]*lxc\.idmap[[:space:]]*=/d' "$LXCPATH/$c/config"
printf 'lxc.idmap = u 0 %s 65536\nlxc.idmap = g 0 %s 65536\n' "$id" "$id" >> "$LXCPATH/$c/config"
```

- Only for a config with `idmap=container`; privileged desktops (no map)
  are left alone.
- The minimum-ID check goes away (no other map can run); `entry_point_up`
  chowns to `$id`.
- Extra `lxc.idmap` lines (pass-throughs such as `g 44 44 1`) are dropped
  at every start: the script owns the map.

**Gains:** a desktop moves slots by renaming its folder and changing N in
its slot mount; no collisions; a rootfs copied to another box works with
that box's ranges.

An older desktop whose files are stored shifted (1000000+): a chown loop
clears setuid bits and leaves v3 file capabilities pointing at 1000000.
Simpler: a fresh `lxc-create` (`README.md`), then copy `/home` over (owners
shifted down by 1000000; no setuid files there) with `rsync -a --numeric-ids`.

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

- [ ] A desktop's map from its slot (plan above): the rewrite in
      `/etc/init.d/desktop`.
- [ ] Shared disks: the script that makes the binds when a disk is
      mounted (`list share` in `/etc/config/desktop`).
