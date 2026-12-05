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
- Disks for desktops: folders under `/mnt` (shared at boot by
  `/etc/init.d/mount_propagate`), bound in with
  `lxc.mount.entry = /mnt/X mnt/X none rbind,rslave,create=dir 0 0`; mount
  disks inside such a folder, not on it. Idmapped shares: `ideas.md`.
