# OpenZFS on this OpenWrt build

Package: `feed/kernel/openzfs/` (OpenZFS 2.4.4, supports Linux 4.18 – 7.2).

## Architecture: kernel vs userspace

ZFS is split like Alpine's `zfs` + `zfs-lts`, but built in one
`--with-config=all` pass against this build's kernel (`$(LINUX_DIR)`).

| Package    | Runs in   | Contents                                              |
|------------|-----------|-------------------------------------------------------|
| `kmod-zfs` | kernel    | `spl.ko` (Solaris Porting Layer), `zfs.ko` (the filesystem, ARC, pools) |
| `zfs`      | userspace | `zfs`, `zpool`, `mount.zfs`, `zgenhostid`, libzfs libraries, init script |
| `zfs-zdb`  | userspace | `zdb`, `zhack`, `zinject`, `zstream` + `libzpool` (debug/repair, send streams) |

```
 zpool / zfs / mount.zfs          (userspace, libzfs)
          │  ioctl on /dev/zfs
          ▼
 zfs.ko ── spl.ko                 (kernel: pools, datasets, ARC cache)
          │
          ▼
 disks (/dev/sdX, /dev/nvmeX)
```

- All real work (I/O, checksums, compression, the ARC cache) happens in
  `zfs.ko`. The tools only send commands through `/dev/zfs`.
- `spl.ko` is a compatibility layer `zfs.ko` needs; it is loaded first.
- `kmod-zfs` is tied to this exact kernel (vermagic): it only loads on a
  kernel from the same build. `build.sh` rebuilds it with every kernel
  (`ALL_KMODS=y`); official OpenWrt kmods and other builds won't match.
- The userspace packages are ordinary programs and only need a matching
  OpenZFS version, not a matching kernel.

## Boot: inittab → init scripts

OpenWrt's `/etc/inittab` (read by procd) starts the whole init sequence:

```
::sysinit:/etc/init.d/rcS S boot        # run /etc/rc.d/S* in order
::shutdown:/etc/init.d/rcS K shutdown   # run /etc/rc.d/K* in order
::askconsole:/usr/libexec/login.sh
```

`rcS` runs the `/etc/rc.d/S??name` links in number order. For ZFS:

| Order | Script            | What happens                                       |
|-------|-------------------|----------------------------------------------------|
| S10   | `boot`            | `kmodloader` loads `/etc/modules.d/40-zfs` (`spl`, `zfs`); then the uci-defaults run, including `90-zfs-hostid` (first boot only: creates `/etc/hostid`) |
| S11   | `fstab`           | `block mount`: mounts the entries in `/etc/config/fstab` |
| S45   | `zfs`             | `zpool import -a -N`, then `zfs mount -a`          |
| S95   | `done`            | boot finished                                      |

Shutdown goes the other way: `K85zfs` runs `zfs unmount -a`, before
`umount` (`K90`) unmounts everything else. Pools aren't exported: the next
import recognizes them by `/etc/hostid`; to move a pool to another machine,
`zpool export` it by hand first.

You don't edit `inittab` for ZFS; the init script is enabled with:

```sh
/etc/init.d/zfs enable    # creates /etc/rc.d/S45zfs and K85zfs
/etc/init.d/zfs start     # or: restart / stop
```

To start something that depends on ZFS (e.g. LXC containers stored on a
pool), give its init script a `START` above 45.

## fstab and ZFS

`/etc/config/fstab` is handled by `block-mount`, which mounts **block
devices** (by UUID, label or `/dev` path). A ZFS dataset (`tank/data`) is
not a block device, so `fstab` doesn't mount ZFS. There are two ways:

1. **Native mountpoints (recommended).** ZFS stores the mountpoint in the
   dataset itself and the init script mounts it with `zfs mount -a`:

   ```sh
   zfs set mountpoint=/srv/data tank/data
   ```

   Nothing goes in `fstab`.

2. **Legacy mountpoints**, if you want to mount it yourself:

   ```sh
   zfs set mountpoint=legacy tank/data
   mount -t zfs tank/data /srv/data
   ```

   Put the `mount` line in a script started after `S45zfs`, not in
   `fstab`: the pool isn't imported yet when `fstab` (S11) runs.

Ordering rule: `fstab` mounts run **before** ZFS. A ZFS dataset can be
mounted inside an `fstab` mount, but not the other way around. Keep
`fstab` for the boot/EFI partitions and any ext4/vfat data disks, and keep
ZFS datasets on native mountpoints.

The root filesystem and overlay stay on squashfs/ext4. Booting from ZFS
(root on ZFS, extroot on ZFS) is not supported by this setup.

## Memory (ARC)

By default (OpenZFS 2.3+) the ARC may grow to all RAM minus 1 GiB, or 5/8
of RAM if that is larger. It gives memory back under pressure, but on a
router that's slow to react. Cap it on small machines by adding the
parameter to the module's line in `/etc/modules.d/40-zfs` (512 MiB here):

```
spl
zfs zfs_arc_max=536870912
```

or set it at runtime:

```sh
echo 536870912 > /sys/module/zfs/parameters/zfs_arc_max
```

## Upgrades

- `sysupgrade` keeps `/etc/hostid` (`/lib/upgrade/keep.d/zfs`), so pools
  still recognise the machine after a flash. A new hostid makes
  `zpool import` refuse pools "in use by another system" (`-f` overrides).
- Pools live on their own disks or partitions; a flash doesn't touch them.
- After an upgrade the new image's `kmod-zfs` must come from the same build
  as its kernel, which `build.sh` + `image.sh` already ensure.

## Licence

OpenZFS is CDDL-1.0; loading it marks the kernel "tainted". That's fine for
your own builds and is why OpenWrt doesn't ship ZFS itself.
