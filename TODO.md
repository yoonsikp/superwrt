# TODO

## Boot / console hardening

- [ ] Add `sysctl.kernel.ctrl-alt-del=0` to the kernel command line
      (`CONFIG_GRUB_BOOTOPTS` in `diffconfig`, later the UKI's built-in
      cmdline). Until `vtguard` locks the console, Ctrl+Alt+Del does an
      immediate hard reboot (kernel default `C_A_D = 1`; procd doesn't change
      it). With `0` the kernel sends SIGINT to procd instead, which does a
      clean reboot.
- [ ] Signed UKI booted directly by EFI, command line built in: closes GRUB
      command-line editing (`init=/bin/sh`), currently the admin path and the
      open door.
- [ ] Firmware password and locked boot order (no booting other media).
- [ ] Optional: `quiet` in the kernel command line to hide the early boot log.
- [ ] Optional: Ctrl+Alt+Del as a secure attention key that restarts the
      desktop (watch physical, non-virtual keyboards; see chat notes).

## Container

- [ ] Run everything in the container as non-root users.
- [ ] Unprivileged container: see `lxc/ideas.md`.
- [ ] One trusted compositor in a minimal display container; app containers
      only get a Wayland socket (security-context, no GPU master/input):
      see `lxc/compositor.md`. Tagging tested (sway 1.11 + `secctx`, 20/20);
      LXC wiring, nested desktops and permissions still to do.

## Build

- [ ] Test the OpenZFS packages in an image (`zfs` in `packages.txt`).
- [ ] Decide on `CONFIG_AUTOREMOVE` (off = faster package rebuilds, more
      disk).
