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

## Audio

- [ ] USB hotplug: host `/etc/hotplug.d/sound/` script loading the new card
      into the desktop's PulseAudio + `module-switch-on-connect`.

## Build

- [ ] Test the OpenZFS packages in an image (`zfs` in `packages.txt`).
- [ ] Decide on `CONFIG_AUTOREMOVE` (off = faster package rebuilds, more
      disk).
