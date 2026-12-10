# OpenZFS on this OpenWrt build

Package: `feed/kernel/openzfs/` (OpenZFS 2.4.5, supports Linux 4.18 – 7.3).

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

## Pulled disks (USB, SD cards)

A pool on removable storage survives its disk being pulled and plugged back
in: with `failmode=wait`, reads and writes wait while the disk is gone
(programs freeze instead of failing), and the pool carries on once it's
back. **Every case (one disk, mirrors, raidz, a disk that visited another
machine), what you notice and what to do: [SCENARIOS.md](SCENARIOS.md).**

| Part | When | What |
|---|---|---|
| `/etc/hotplug.d/block/20-by-partuuid` | a partition appears / goes | keeps `/dev/disk/by-partuuid/<PARTUUID>` pointing at it (OpenWrt has no udev to make these); records which ones went away. The PARTUUID comes with the kernel's event (superwrt's `patches/0004`, upstream since Linux 6.13): no disk read, so it runs right away. A second partition with the same PARTUUID (a `dd` copy) doesn't take over the link. |
| `/etc/hotplug.d/block/01-media-poll` | a disk appears | card readers are asked every 500 ms whether their card changed (fstools: 2 s), so a pulled card is seen as gone |
| `/etc/init.d/zfs` (S45) | boot | makes the links for the partitions already there, imports through them: the pool remembers the links as its disk paths |
| `/etc/hotplug.d/block/90-zfs-resume` | a partition appears / goes, a card reader's medium changes | 2 s after a pool's disk is back (debounced per partition): `zpool clear` if the pool is suspended, `zpool reopen -n` if it's `ONLINE` and that disk really went away. ZFS decides whether enough disks are back (every mirror one, raidzN all but N); if not, the next disk back tries again, and ZFS resilvers the rest as they return. Its one disk read (`blkid`, for the pool's name) and `zpool` run in the background. A card reader's media change (the partitions stay while ZFS holds one): `zpool reopen -n` at once, and `zpool clear` if the pool is suspended. Card readers are polled every 500 ms in every image (`files-boot`'s `01-media-poll`, instead of fstools' 2 s), so a card out for that long is seen as gone. |
| `patches/101-*` | `zpool clear` | reopens the disks of a suspended pool |
| `patches/102-*` | `zpool clear` | fails at once while a mirror, raidz or single disk of the pool can't write, instead of hanging |
| `patches/103-*` | reopening a disk | refuses a disk that was written by another system meanwhile |
| `patches/104-*` | any `zpool` command | doesn't read the pool's disks for its stats (error count): with a disk gone that read would wait, holding a lock every `zpool` command needs, `zpool clear` included |
| `patches/105-*` | every transaction group | before writing, checks that each disk still holds one of the pool's uberblocks (one 128 KiB read per disk, all at once); a disk whose medium changed (another card in a card reader) is taken out before anything is written to it. Off upstream, on here: `zfs_vdev_verify_uberblock=1` in `/etc/modules.d/40-zfs` |

`block` (`10-mount`) leaves ZFS alone: it can't mount a `zfs_member`
partition and doesn't detach ZFS mounts. Setting up a disk (erases it;
`tank` is the pool's name, `/srv/lxc` an example):

```sh
zpool create -f -o ashift=12 -o failmode=wait -O compression=lz4 -O atime=off \
    -O mountpoint=none tank /dev/sdX
zfs create tank/lxc
uci add zfs mount && uci set zfs.@mount[-1].dataset=tank/lxc \
    && uci set zfs.@mount[-1].target=/srv/lxc && uci commit zfs
zpool export tank && zpool import tank
```

ZFS partitions the whole disk itself (part 1 the pool, part 9 reserved;
`patches/100-label-wait-without-udevd.patch` makes that work without
udevd). The export and import switch the pool to its `by-partuuid` path
right away: `zpool import` prefers `/dev/disk/by-partuuid` over `/dev`
when the links are there, and the init script imports that way at every
boot.

**Disks added later** (`zpool attach`, `add`, `replace` with `/dev/sdX`):
ZFS records them as `/dev/sdX1`, which can be another device after a
re-plug, so such a disk isn't found again under a new name. Point it at
its link once, while the pool runs (the PARTUUID is the link's name):

```sh
ls -l /dev/disk/by-partuuid | grep sdX1
zpool set path=/dev/disk/by-partuuid/<PARTUUID> tank sdX1
```

or export and import the pool again, or reboot.

**A pool's disks plugged in after boot** aren't imported automatically
(only at boot): `zpool import tank`, or `/etc/init.d/zfs restart`, which
also mounts what `/etc/config/zfs` lists.

`zpool version` fails with "zfs_version_kernel() failed": OpenWrt's kernel
strips module versions (`CONFIG_MODULE_STRIPPED`), ZFS itself works.

## Memory (ARC)

The ARC is capped at **512 MiB** here: the package's
`/etc/modules.d/40-zfs` loads the module as

```
spl
zfs zfs_arc_max=536870912 zfs_vdev_verify_uberblock=1
```

(`MODPARAMS.zfs` in the Makefile; the second option is patch 105, "Pulled
disks"). OpenZFS's own default (2.3+) lets the ARC grow to all RAM minus
1 GiB, or 5/8 of RAM if that is larger: about 2.7 GB on a 3.7 GB box, most
of the machine. It gives memory back under
pressure, but slowly, so programs get pushed into swap (zram) first while
the ARC stays large; and the ARC itself is kernel memory, never swapped
(it's already compressed: blocks are cached as stored, e.g. lz4).

Another limit: change the number in `/etc/modules.d/40-zfs` (takes effect
when the module loads, i.e. at boot), or at runtime:

```sh
echo 1073741824 > /sys/module/zfs/parameters/zfs_arc_max   # 1 GiB
grep -E "^(size|c_max) " /proc/spl/kstat/zfs/arcstats        # now, limit
```

## Upgrades

- `sysupgrade` keeps `/etc/hostid` (`/lib/upgrade/keep.d/zfs`), so pools
  still recognise the machine after a flash.
- **A new hostid** comes with a factory reset (`firstboot`, or the reset
  button), `sysupgrade -n` (settings not kept) or `zgenhostid -f`. Pools
  aren't exported at shutdown, so at the next boot every pool is refused,
  "previously in use from another system", and nothing listed in
  `/etc/config/zfs` is mounted. Import each once with `zpool import -f
  <pool>` (this box's labels are rewritten with the new hostid), then
  `/etc/init.d/zfs restart`. Or keep the old one: save `/etc/hostid`
  first and put it back after the reset.
- **Don't change the hostid while pools are imported** (`zgenhostid -f`):
  patch 103 then refuses every disk that comes back (its labels carry the
  old hostid: "written by another system"), until the pool is imported
  again.
- Pools live on their own disks or partitions; a flash doesn't touch them.
- After an upgrade the new image's `kmod-zfs` must come from the same build
  as its kernel, which `build.sh` + `image.sh` already ensure.

## Licence

OpenZFS is CDDL-1.0; loading it marks the kernel "tainted". That's fine for
your own builds and is why OpenWrt doesn't ship ZFS itself.
