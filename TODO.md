# TODO

## Boot / console hardening (README: "Console and boot")

- [x] ~~`sysctl.kernel.ctrl-alt-del=0`~~: moot, the kernel has no VTs
      (`kernel-config`), so no kernel keyboard handling and no Ctrl+Alt+Del
      reboot.
- [x] Signed UKI booted directly by EFI, no GRUB; dm-verity root, overlay
      by extroot; three partitions with per-build IDs, one boot entry,
      sysupgrade with duplicate checks (README "Disk layout"). Tested in
      QEMU/OVMF. (The A/B layout before it: dropped, too much.)
- [ ] On the box: first full `build.sh` + `image.sh -k …`, first install
      of the new layout (whole disk), then two sysupgrades with kept
      settings; enroll own Secure Boot keys and switch it on.
- [ ] On the box: an A/B install moves to the three partitions (its A/B
      sysupgrade into slot B, then one more upgrade); the first real
      sysupgrade on the eMMC box stopped after the GUIDs once (stage 2,
      cause unknown; by hand the same steps worked).
- [ ] On the box: efivarfs mounted (`grep efivarfs /proc/mounts`;
      `kmod-fs-efivarfs` + `/etc/init.d/efivarfs`), LUKS (`cryptsetup
      open`), LVM (incl. a RAID LV) and `mdadm` with the modules (dm-crypt,
      dm-raid, md RAID); `build.sh` reports the built kernel's dm/verity
      symbols as built in.
- [ ] Decide on `kernel.modules_disabled=1` again later (off for now: it
      also stops signed modules, e.g. dm-crypt on demand).
- [ ] Check the squashfs fits the 256 MiB rootfs with desktop0 and the AMD
      firmware (image.sh fails otherwise; then a bigger `-r`, a full
      reinstall).
- [ ] On a box with an AMD GPU: `dmesg | grep -i amdgpu` (firmware loaded,
      no "failed to load"), desktop0's sway on the AMD render node.
- [ ] Firmware password and locked boot order.
- [ ] Optional: `quiet` on the kernel command line.

## Display (`lxc/compositor.md`)

- [ ] Make desktop0's LXC config read-only and verified: move it from
      `/etc/superwrt/desktop0.lxc` (writable overlay) to
      `/usr/share/superwrt/desktop0.lxc` in the squashfs, next to its rootfs
      (`/etc/init.d/desktop` links it). Host-specific settings stay in the
      editable `/etc/superwrt/sway.conf`.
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
      under load). Today sway runs at normal priority on the box; it needs
      both parts:
  - [ ] Kernel: `# CONFIG_KERNEL_RT_GROUP_SCHED is not set` in `diffconfig`,
        then a full `build.sh` rebuild. OpenWrt's default is `y`; with
        cgroup v2 and the CPU controller on (box: `cpu` in
        `/sys/fs/cgroup/cgroup.subtree_control`) every container cgroup has
        a real-time budget of 0, so real-time is refused inside containers
        (also for audio via RTKit in the desktops). Kernel threads (IRQ,
        NAPI, Wi-Fi) are in the root cgroup and unaffected either way.
        Before: list real-time processes outside the root cgroup (expected:
        none).
  - [ ] desktop0: `lxc.prlimit.rtprio = 1` in `desktop0.lxc` (sway asks
        for the lowest SCHED_RR priority, allowed by the limit without any
        capability). Then drop `sys_nice` from `lxc.cap.keep` and strip
        sway's file capability in `build-rootfs.sh` again (so an image that
        keeps file capabilities can't stop sway from starting).
  - [ ] Check: `lxc-attach -n desktop0 -- sh -c 'awk "{print \$41}"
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
