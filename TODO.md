# TODO

## Boot / console hardening (README: "Console and boot")

- [x] ~~`sysctl.kernel.ctrl-alt-del=0`~~: moot, the kernel has no VTs
      (`kernel-config`), so no kernel keyboard handling and no Ctrl+Alt+Del
      reboot.
- [x] Signed UKI booted directly by EFI, no GRUB; dm-verity root, overlay
      by extroot; three partitions with per-build IDs, one boot entry,
      sysupgrade with duplicate checks (README "Disk layout"). Tested in
      QEMU/OVMF.
- [ ] On the box: first full `build.sh` + `image.sh -k …`, first install
      of the new layout (whole disk), then two sysupgrades with kept
      settings; enroll own Secure Boot keys and switch it on.
- [ ] The first real sysupgrade on the eMMC box stopped after the GUIDs
      once (stage 2, cause unknown; by hand the same steps worked).
- [ ] On the box: efivarfs mounted (`grep efivarfs /proc/mounts`;
      `kmod-fs-efivarfs` + `/etc/init.d/efivarfs`), LUKS (`cryptsetup
      open`), LVM (incl. a RAID LV) and `mdadm` with the modules (dm-crypt,
      dm-raid, md RAID); `build.sh` reports the built kernel's dm/verity
      symbols as built in.
- [ ] Decide on `kernel.modules_disabled=1` again later (off for now: it
      also stops signed modules, e.g. dm-crypt on demand).
- [ ] Firmware password and locked boot order.
- [ ] Optional: `quiet` on the kernel command line.

## Display (`lxc/compositor.md`)

- [x] desktop0's LXC config read-only and verified:
      `/usr/share/lxc-system/desktop0/config`, started from `/rom`
      (`lxc-start -P /rom/usr/share/lxc-system`; the overlay can't hide it
      there). Still in the overlay and so
      replaceable: `/etc/init.d/desktop`, which starts it.
- [ ] First boot with desktop0 on real hardware: read-only rootfs from
      `/rom`, mounts, device rules, seatd/sway on the GPU, input via
      `udev-seat.sh`.
- [ ] Host login bridge (Ctrl+Alt+0) with the real `/bin/login`.
- [ ] Move the current GUI container to `desktop1` (only its slot directory
      + render node) with a nested session; check socket permissions.
- [ ] Unprivileged desktops: supported and tested here (desktop2, see
      `lxc/compositor.md`); still to do: one on the box, GPU rendering
      there, then decide on desktop0 (`lxc/ideas.md`).
- [ ] Run everything in the desktops as non-root users.
- [ ] Real-time priority for desktop0's sway (smoother cursor and frames
      under load): done in the repo, not yet checked on the box. Kernel
      without RT group scheduling (`diffconfig`; OpenWrt's default gave
      every container cgroup a real-time budget of 0), and
      `lxc.prlimit.rtprio = 1` in desktop0's config (`/usr/share/lxc-system/desktop0/config`) instead of `sys_nice` and
      sway's file capability. Check after a full `build.sh` rebuild with the
      command in desktop0's config (2 = SCHED_RR).
  - [ ] Check: `lxc-attach -P /rom/usr/share/lxc-system -n desktop0 -- sh -c 'awk "{print \$41}"
        /proc/$(pidof sway)/stat'` prints 2 (RR).
- [ ] `firstboot/ec25.sh`'s rc.local: `chmod 666 /dev/net/tun` and
      `/dev/dri/renderD128` open both to every host user; the desktops get
      them through LXC. Drop them unless something on the host needs them.

## Audio

- [ ] Host PulseAudio shared with desktop1 (`lxc/audio.md`): test on the box.
- [ ] One sound server per desktop, master owning the cards: plan and test
      results in `lxc/audio.md`. Next: the box tests listed there (hotplug
      events, merged hardware volume, procd jail), then choose where the
      master runs (host or `audio0`).

## Build

- [ ] Kernel lockdown with signed kmods (`kernel-config`, `KERNEL_SECURITY`,
      `patches/0002-*`): tested with kernel 6.12.112 from OpenWrt's config
      in QEMU (signed module loads, unsigned refused). Still: the first full
      `build.sh` with it, then on the box: `dmesg | grep -i 'locked down'`,
      every kmod loaded (`lsmod`, no "unsigned module loading is restricted"
      in `dmesg`), desktops (veth, bridge) and
      ZFS still start.

- [ ] Test the OpenZFS packages in an image (`zfs` in `packages.txt`).
- [ ] Decide on `CONFIG_AUTOREMOVE` (off = faster package rebuilds, more
      disk).
