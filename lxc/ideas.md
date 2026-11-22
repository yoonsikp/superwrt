# Ideas: GUI container as unprivileged LXC

Not implemented yet. Notes for moving the GUI container from privileged to
unprivileged while keeping `/dev/dri` and input working.

## Why bother

`lxc/udev-seat.sh` decides which input devices the GUI *uses* (built-in
only by default). It doesn't limit what a process in the container can
*open*:

- **Privileged container:** container root is host root. Restricting
  `/dev/input` adds little; a root attacker can create nodes, load
  modules, remount.
- **Unprivileged container:** container root is a mapped user. The nodes
  LXC passes in, the `devices.allow` rules and the node ownership are then
  the actual limit. A compromised service running as container root
  (e.g. jellyfin) can only reach the devices given to it.

Either way: run GUI apps as a normal user; input nodes are `root 0600`, so
they can't read them directly. The compositor gets them via logind/seatd.

## The problem: ownership

Host uid/gid 0 isn't mapped into an unprivileged container, so host
`root:root` nodes show up as `nobody` and even container root can't open
`crw------- root root` devices. The nodes need an owner or group the
container has.

### Option A: map one host group 1:1 (preferred)

Pass host gid 44 straight through (use it as video/render), shift the rest:

```
lxc.idmap = u 0 100000 65536
lxc.idmap = g 0 100000 44
lxc.idmap = g 44 44 1          # host gid 44 = container gid 44
lxc.idmap = g 45 100045 65491

lxc.cgroup2.devices.allow = c 226:* rwm      # /dev/dri (card0, renderD128)
lxc.mount.entry = /dev/dri dev/dri none bind,optional,create=dir
```

On the host, before the container starts:

```sh
chgrp 44 /dev/dri/card0 /dev/dri/renderD128
chmod 660 /dev/dri/card0 /dev/dri/renderD128
```

In the container, put the GUI user (and `jellyfin`, for VA-API transcoding
on `renderD128`) in gid 44.

### Option B: give nodes to container root

`chown 100000:100000 <node>` on the host. Simpler, but only container root
gets access, so anything using the GPU has to run as root.

## OpenWrt specifics

- **Permissions don't persist.** `/dev` is rebuilt at boot and on hotplug
  (kernel devtmpfs + procd), so the `chgrp`/`chmod` must run each time:
  put it in an `lxc.hook.pre-start` script (runs on the host, as root,
  just before the container starts).
- **The hook can enforce the input policy.** Give gid 44 only to built-in
  devices: the DRM card(s) plus the input nodes on non-hotpluggable buses,
  using the same bus list as `udev-seat.sh`
  (`0010 0011 0018 0019 001c 001d 001f 0020`). Devices plugged in later stay
  `root 0600`, which no container user is mapped to, so they can't be
  opened inside the container at all. No hard-coded `eventN` numbers needed
  (they change between builds and boots; OpenWrt has no udev, so no
  `/dev/input/by-path`).
- **Input nodes:** same pattern as `/dev/dri`:
  ```
  lxc.cgroup2.devices.allow = c 13:* rwm
  lxc.mount.entry = /dev/input dev/input none bind,optional,create=dir
  ```
  `c 13:*` is fine here because ownership is the real gate: only nodes the
  hook gave gid 44 are usable.
- **Don't pass `/dev/uinput`** (`c 10:223`) unless something needs it: it
  lets a process create virtual input devices.
- **DRM master.** The compositor must become DRM master. On kernel 6.12 the
  first opener gets it without `CAP_SYS_ADMIN`, so one compositor works.
  Handing master back and forth between processes needs `CAP_SYS_ADMIN` in
  the host namespace, which an unprivileged container doesn't have. Fine for
  a single-seat GUI.

## Converting the existing rootfs

The rootfs files are owned by uid 0, 1, …; an unprivileged container with
the map above expects them shifted by 100000. Two ways:

1. **Shift ownership once,** e.g. with `lxc-usernsexec` or a uid-shift
   script over `/srv/lxc/<name>/rootfs`. Back it up first.
2. **Idmapped rootfs** (`lxc.rootfs.options = idmap=container`): the kernel
   translates ownership on the fly and files stay as they are. Needs kernel
   5.12+ and a filesystem that supports idmapped mounts (ext4 does; ZFS
   since 2.2). Not yet tried with OpenWrt's LXC 7.0 build.

## To do

- [ ] `lxc/pre-start.sh`: host hook that `chgrp 44` + `chmod 660` the DRM
      nodes and the built-in input nodes (bus list shared with
      `udev-seat.sh`).
- [ ] Try the idmapped rootfs; fall back to a one-time uid shift.
- [ ] Check that the compositor gets DRM master and libinput opens the
      touchpad as the GUI user.
- [ ] Check jellyfin hardware transcoding on `renderD128`.
