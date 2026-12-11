# Ideas:

Ideas not built yet.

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
`lxc.hook.pre-start` script. (d0 needs none of this: the host's
`/usr/libexec/d0-devices` hands its device files to its root group.)

(Alternative: `chown 100000:100000 <node>`, i.e. hand the node to container
root; then anything using the GPU there has to run as root.)

Don't pass `/dev/uinput` (`c 10:223`): it creates virtual input devices.

## Plan: a desktop's host IDs from its slot

A desktop's rootfs stores the IDs it sees inside (root 0, user 1000) and is
idmapped (`README.md`, "Create"; works on ZFS), so its map can be any range.
The map is still typed into its config by hand. Instead `/etc/init.d/d0`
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
  box has to zone it again each time (e.g. from `/etc/init.d/d0`).
- `/dev/zfs` gives the desktop ZFS's whole control interface: more to trust
  than a bind. For sharing between desktops, idmapped binds are simpler;
  this is for one desktop that should own its snapshots.

## Security keys (FIDO)

Not built. The branch `fido` has an older version (a hotplug script, a
folder per desktop, an `lxc.hook.autodev` for the links in `/dev`); it
predates `d0-sanitize`.

**The rule, as for shares:** `list allow 'fido'` in a slot decides who gets
the key. A desktop that has it is trusted with it entirely: it can reset it
or use up its PIN tries, as a desktop with a writable share can delete
everything in it. What it sends to the key is not filtered.

**One desktop allowed the key:** it gets the device itself. The host puts a
device file for each key into the slot's `dev` folder when one is plugged in
(only keys: HID usage page 0xF1D0, never a keyboard), `d0-sanitize` adds the
device rule and the hook that links `/dev/hidrawN` to it.

**Several desktops allowed the same key:** sharing the device file is not
enough. Each program gets its own channel from the key, but every opener
reads every reply, can send on another's channel, and a touch approves
whichever request is waiting: you can't tell whose. The design for that:

- A daemon on the host makes one virtual key per slot (`uhid`) and passes
  the packets between it and the real key. Which desktop a packet is from
  is known from which virtual key it arrived on.
- Only the desktop on display can have the key. A hidden one never gets it.
- A request that will want a touch (log in, register: one byte of the
  request says so) makes d0 show "exclusive" over that desktop. It is passed
  to the key only once d0 confirms the overlay is up, and until the key has
  answered (or the request is cancelled or times out) every other desktop is
  blocked. Other traffic ("what can you do?", opening a channel) passes with
  no overlay: nothing is shown unless a touch is likely to be asked for.
- On a switch of desktops the key is taken from the old one.
- **Always true:** "exclusive" on the screen in front of you means the
  key's answer goes to that desktop. This holds in a lag or hang too, where
  the old desktop may keep the key a moment longer: the new one shows
  nothing. No overlay, no touch.
- Nice to have: when the overlay comes down because of a switch, the daemon
  cancels that desktop's pending request at the key, so it stops blinking.

It needs a piece in d0 (the overlay, drawn where no desktop can draw; which
desktop is displayed), so a new d0 build; `uhid` in the kernel; and a real
key for the last test.

Looked at and left: holding the key's reply until a click on a prompt
(more machinery: the daemon has to keep the browser waiting itself), and
refusing requests that change the key (reset, PIN, stored logins), which
the rule above makes the allowed desktop's own business.

About the protocol (from the specification, to be checked against it):
packets are 64 bytes; a message is all or nothing, and the key gives up on
one whose packets stall; between messages a program may wait as long as the
key keeps sending "still waiting" (about ten a second); a login is some 10
to 20 packets; unplugged, the key forgets every channel.

## To do

- [ ] A desktop's map from its slot (plan above): the rewrite in
      `/etc/init.d/d0`.
- [ ] Shared disks: the script that makes the binds when a disk is
      mounted (`list share` in `/etc/config/d0`).
- [ ] Security keys: one desktop first (the `fido` branch, ported to the
      slot's `dev` folder and `list allow 'fido'`); then the daemon.
