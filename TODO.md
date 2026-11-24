# TODO

## Boot / console hardening (README: "Console and boot")

- [ ] `sysctl.kernel.ctrl-alt-del=0` on the kernel command line
      (`CONFIG_GRUB_BOOTOPTS`, later the UKI's built-in cmdline). Until
      `vtguard` locks tty1, Ctrl+Alt+Del is an immediate hard reboot (kernel
      default `C_A_D = 1`, procd doesn't change it); with `0` the kernel
      signals procd, which reboots cleanly.
- [ ] Signed UKI booted directly by EFI, command line built in: closes GRUB
      command-line editing (`init=/bin/sh`), today the admin path and the
      open door.
- [ ] Firmware password and locked boot order.
- [ ] Optional: `quiet` on the kernel command line.

## Display (`lxc/compositor.md`)

- [ ] First boot with desktop0 on real hardware: read-only rootfs from
      `/rom`, mounts, device rules, seatd/sway on the GPU, input via
      `udev-seat.sh`.
- [ ] Host login bridge (Ctrl+Alt+0) with the real `/bin/login`.
- [ ] Move the current GUI container to `desktop1` (only its slot directory
      + render node) with a nested session; check socket permissions.
- [ ] Unprivileged desktops, then decide on desktop0 (`lxc/ideas.md`).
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

## Audio

- [ ] USB hotplug: host `/etc/hotplug.d/sound/` script loading the new card
      into the desktop's PulseAudio + `module-switch-on-connect`.

## Build

- [ ] Test the OpenZFS packages in an image (`zfs` in `packages.txt`).
- [ ] Decide on `CONFIG_AUTOREMOVE` (off = faster package rebuilds, more
      disk).
