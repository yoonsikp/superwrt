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
   (ext4 yes, ZFS ≥ 2.2). Not tried with OpenWrt's LXC.

## To do

- [x] One desktop unprivileged: idmap, rootfs from `lxc-create -t download`,
      slot through `/run/lxc-slots` (`compositor.md`). Slot socket works.
- [ ] GPU rendering in an unprivileged desktop on the box (`renderD128`
      ownership, above, if it isn't 0666).
- [ ] Decide whether desktop0 stays privileged.
