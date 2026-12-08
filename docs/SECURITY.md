# Security

## Console and boot (`files-boot/`, `diffconfig`)

### No console on the screen

The kernel is built without virtual terminals or a framebuffer console
(`kernel-config`: `CONFIG_VT`, `CONFIG_FRAMEBUFFER_CONSOLE` and `CONFIG_FB` off;
on OpenWrt 25.12 that needs `patches/0001-*`, and `build.sh` checks the result).
So there's no tty1…tty63 and no `/dev/fb0`: no login or shell on the screen, no
kernel key handling (Ctrl+Alt+Fn, Ctrl+Alt+Del do nothing), and nothing typed in
sway can reach a console. The screen stays dark until desktop0's sway starts;
boot and kernel messages only go to the serial console, where
`files-boot/etc/inittab` runs just `/bin/login` (always asks for the password).
Admin access is SSH, the serial console or Ctrl+Alt+0 in desktop0
([`lxc/misc/compositor.md`](../lxc/misc/compositor.md)); debugging boot problems
needs the serial console.

### Boot hardening (`diffconfig`)

- `# CONFIG_KERNEL_MAGIC_SYSRQ is not set`: SysRq is compiled out of the
  kernel. No magic debug key here.
- `CONFIG_TARGET_PREINIT_DISABLE_FAILSAFE=y`: no failsafe mode. 
- Kernel lockdown, confidentiality mode, from early boot (`kernel-config`,
  and `CONFIG_KERNEL_SECURITY=y`). Root, including root in a
  privileged desktop, can't change the running kernel, or read kernel memory
- No kexec (`# CONFIG_KERNEL_KEXEC is not set`, `# CONFIG_KERNEL_CRASH_DUMP
  is not set`): no booting another  kernel from the running one, and no
  `/proc/kcore`. No kdump either (not used here).
- KASLR (`CONFIG_RANDOMIZE_BASE`, `CONFIG_RANDOMIZE_MEMORY`): the kernel
  lands at a random address on every boot.
- Signed kmods: lockdown selects `CONFIG_MODULE_SIG` and refuses every
  unsigned module, and OpenWrt doesn't sign its kmods. Kmods from OpenWrt's
  servers are unsigned and won't load. The build host needs OpenSSL headers
  (e.g. `libssl-dev`) for the kernel's `sign-file`.
- Without Secure Boot all of this holds until the next reboot: root can
  change the boot partition. Signed modules still load at any time (e.g. dm-crypt
  when a LUKS disk is opened); `kernel.modules_disabled=1` would stop that
  too, but is off for now.

### Admin access

SSH, the serial console, Ctrl+Alt+0 in desktop0, they all ask for the root
password; set one with `passwd`, an empty one lets anyone in. There's no
boot menu or editable command line.

## Open

- [ ] **The overlay can replace system files.** p3 isn't verified: whoever
      can write to it can shadow any file of the verified root, e.g. `/etc/init.d/desktop`,
      `/etc/rc.common` or `/usr/bin/lxc-start`. Options:
  - [ ] Discard the overlay outside an allowlist at boot
- [x] **Unfiltered PulseAudio only for chosen desktops**: the second,
      open socket. A desktop gets everything only with `full_audio=1` in
      `/etc/config/desktop` (its `sec_pulse -a`), through its own slot.
- [ ] **`sec_pulse`**:
  - [ ] one user (`audio`) for all slots: a desktop that takes over its
        `sec_pulse` reaches the others' (harmless, they're filtered) and
        the host's PulseAudio unfiltered (the mic). Separate users per
        slot, or a jail (no_new_privs, seccomp).
  - [X] Restricted access: stream and mic volume and mute, default device, suspend,
        card profile, ports, latency offset, moving streams, removing
        samples. Other programs' lists are answered empty.
- [ ] **Landlock** in the kernel (`CONFIG_SECURITY_LANDLOCK`, `landlock` in
      `CONFIG_LSM`): lets programs sandbox themselves (pacman's download
      sandbox needs it). A hardening feature; check in `build.sh` too.



