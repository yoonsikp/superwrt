# TODO

## Boot / console (SECURITY.md "Console and boot")

- [ ] The first real sysupgrade on the eMMC box stopped after the GUIDs
      once (stage 2, cause unknown; by hand the same steps worked).
- [ ] On the box: efivarfs mounted (`grep efivarfs /proc/mounts`;
      `kmod-fs-efivarfs` + `/etc/init.d/efivarfs`), LUKS (`cryptsetup
      open`), LVM (incl. a RAID LV) and `mdadm` with the modules (dm-crypt,
      dm-raid, md RAID); `build.sh` reports the built kernel's dm/verity
      symbols as built in.

## Display (`lxc/misc/compositor.md`)

- [ ] First boot with desktop0 on real hardware: read-only rootfs from
      `/rom`, mounts, device rules, seatd/sway on the GPU, input via
      `udev-seat.sh`.
- [ ] Host login bridge (Ctrl+Alt+0) with the real `/bin/login`.
- [ ] Move the current GUI container to `desktop1` (only its slot directory
      + render node) with a nested session; check socket permissions.
- [ ] Unprivileged desktops: supported and tested here (desktop2, see
      `lxc/misc/compositor.md`); still to do: one on the box, GPU rendering
      there (desktop0 itself: SECURITY.md "Open").
- [ ] Run everything in the desktops as non-root users.
- [ ] `firstboot/ec25.sh`'s rc.local: `chmod 666 /dev/net/tun` and
      `/dev/dri/renderD128` open both to every host user; the desktops get
      them through LXC. Drop them unless something on the host needs them.

## Build

- [ ] Test the OpenZFS packages in an image (`zfs` in `packages.txt`).

