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
| S45   | `zfs`             | `zpool import -a -N`, then mounts what `/etc/config/zfs` lists |
| S95   | `done`            | boot finished                                      |

Shutdown goes the other way: `K85zfs` unmounts the datasets listed in
`/etc/config/zfs` (not on a suspended pool), before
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

## fstab and ZFS: /etc/config/zfs

`/etc/config/fstab` is handled by `block-mount`, which mounts **block
devices** (by UUID, label or `/dev` path). A ZFS dataset (`tank/data`) is
not a block device, so `fstab` doesn't mount ZFS. `/etc/config/zfs` does,
in the same style:

```
config mount
	option dataset 'tank/data'
	option target '/srv/data'
	option options 'noatime'          # optional
	option enabled '1'                # optional, default 1
```

`/etc/init.d/zfs` imports all pools (`-N`, nothing mounted), then mounts
only the datasets listed there, at the target listed there; a dataset's
own `mountpoint` property is never used for that (no `zfs mount -a`): it
comes from the disk, and a planted disk could name `/etc` or `/srv/lxc`.
Datasets with a normal mountpoint get `zfsutil` (`mount.zfs` wants it),
legacy ones don't. Apply changes with `/etc/init.d/zfs restart`; a
missing dataset or a failed mount is logged (`logread | grep zfs`) and
skipped. At shutdown the listed datasets are unmounted, except on a
suspended pool (that would hang).

Ordering rule: `fstab` mounts run **before** ZFS. A ZFS dataset can be
mounted inside an `fstab` mount, but not the other way around. Keep
`fstab` for the boot/EFI partitions and any ext4/vfat data disks, and
`/etc/config/zfs` for ZFS datasets.

The root filesystem and overlay stay on squashfs/ext4. Booting from ZFS
(root on ZFS, extroot on ZFS) is not supported by this setup.

## Pulled disks (USB)

A pool on a USB disk can survive the disk being pulled and plugged back in:
with `failmode=wait`, every read and write waits while the disk is gone
(programs freeze instead of failing), and the pool carries on once it's
back. The package does the rest:

| Script | When | What |
|---|---|---|
| `/etc/hotplug.d/block/20-by-partuuid` | a partition appears / goes | keeps `/dev/disk/by-partuuid/<PARTUUID>` pointing at it (OpenWrt has no udev to make these). On add, `blkid` (a read from the disk) runs in the background, so the event returns at once even on a card that stops answering; a remove (no disk access) drops the links right away, records the PARTUUIDs as gone (for `90-zfs-resume`) and voids a pending add; a partition already gone is never linked |
| `/etc/init.d/zfs` (S45) | boot | makes the links for the partitions already there (synchronously: `BY_PARTUUID_SYNC=1`), imports through them (`-d /dev/disk/by-partuuid`): the pool remembers the links as its disk paths |
| `/etc/hotplug.d/block/90-zfs-resume` | a partition appears / goes | a pool's disk is back: debounced per partition (each add restarts its 2 s timer, a remove cancels it; a flapping card gives one action). Then, in the background: `blkid` reads the partition's ZFS label (pool name, pool GUID); if that pool is imported here with that GUID, a suspended pool gets `zpool clear` (reopens its disks, `patches/101-*`; fails at once while the disk is still missing, `patches/102-*`), an `ONLINE` one `zpool reopen`, but only if that disk really went away before (`20-by-partuuid` records each removed PARTUUID; not for the add events replayed at boot or a partition table re-read: reopening a healthy pool pauses its I/O for nothing) (ZFS may not have noticed the disk was gone: a pulled disk gives `ENXIO`, only `EIO` makes ZFS check, so the pool stays `ONLINE` on the dead device and piles up errors). Only with disks that have everything the pool wrote: all of its data disks back (not cache, spares or logs), or, for an `ONLINE` pool of mirrors and single disks, another of them still there that never went away; otherwise it logs how many are back and waits (after a full outage, carrying on with part of the disks would continue from a stale base, and the disks still out would hold another history). A returning disk that was imported and written on another system is refused by ZFS itself (`patches/103-*`). One action per pool at a time (a disk arriving meanwhile gets one more round). The event itself does no disk reads and no `zpool` commands: hotplug runs its scripts one after another, and a card that stops answering would hold up every later event. A failed clear is logged, not retried: the disk's next add tries again |

`block` (`10-mount`) leaves ZFS alone: it can't mount a `zfs_member`
partition and doesn't detach ZFS mounts. Setting up a disk (erases it;
`tank` is the pool's name, `/srv/lxc` an example):

```sh
zpool create -f -o ashift=12 -o failmode=wait -O compression=lz4 -O atime=off \
    -O mountpoint=none tank /dev/sdX
zfs create tank/lxc
uci add zfs mount && uci set zfs.@mount[-1].dataset=tank/lxc \
    && uci set zfs.@mount[-1].target=/srv/lxc && uci commit zfs
zpool export tank && zpool import -d /dev/disk/by-partuuid tank
```

ZFS partitions the whole disk itself (part 1 the pool, part 9 reserved;
`patches/100-label-wait-without-udevd.patch` makes that work without
udevd). The export and import switch the pool to its `by-partuuid` path
right away; the init script imports that way at every boot.

While the disk is out, everything touching the pool hangs (`ls /srv/lxc`
too); if it never comes back, only a reboot ends that. `zpool clear` while
the disk is still missing fails ("no such device or address") instead of
hanging (`patches/102-*`: without it, the clear retried the stuck I/O,
which suspended the pool again, and waited for it forever). A disk that
comes back after being imported and written on another system (`zpool
import -f` there) isn't taken back (`patches/103-*`: its newest label has
another hostid, or a txg this pool hasn't reached); the kernel log names
it. Without that, the pool here would carry on over the other system's
writes. Better still: `zpool export` before moving a disk, or import it
read-only elsewhere (`-o readonly=on`).

None of this can rescue a pool that holds the root filesystem (not a
superwrt setup: its root is the verified erofs image): with that pool
suspended, `hotplug-call`, `sh`, `blkid` and `zpool` can't be loaded from
it, unless still in memory. A root pool belongs on disks that don't drop
out, mirrored. `zpool status tank`
shows `SUSPENDED` meanwhile, but can hang itself (and then holds ZFS's lock,
so later `zpool` commands wait too). Hang-free: `cat
/proc/spl/kstat/zfs/tank/state` (`ONLINE`, `SUSPENDED`, ...). `logread | grep
zfs` shows the resume, or why it gave up. A suspended pool can't be exported
and usually stops a normal shutdown: `reboot -f` (no `sync` first: it would
hang on the pool).
`zpool version` fails with "zfs_version_kernel() failed": OpenWrt's kernel
strips module versions (`CONFIG_MODULE_STRIPPED`), ZFS itself works.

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
