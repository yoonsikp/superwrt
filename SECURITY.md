# Security


### No console on the screen

The kernel is built without virtual terminals or a framebuffer console
(needs `patches/0001-*`).
So there's no tty1…tty63 and no `/dev/fb0`: no login or shell on the screen, no
kernel key handling (Ctrl+Alt+Fn, Ctrl+Alt+Del do nothing), and nothing typed in
sway can reach a console. The screen stays dark until d0's sway starts;
boot and kernel messages only go to the serial console, where
`boot-files/etc/inittab` runs just `/bin/login` (always asks for the password).

With a strong UEFI firmware and Secure Boot, this is a verified chain of not accepting any user input from power-on to d0.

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
- Signed modules still load at any time (e.g. dm-crypt
  when a LUKS disk is opened); `kernel.modules_disabled=1` would stop that
  too, but is off for now.

### RAM layout (README "RAM layout")

The root filesystem is in the UKI's initramfs: Secure Boot checks it with the
kernel and the command line. At runtime it's the same erofs with the same
dm-verity as on p2 in the p1-p3 layout, over a read-only loop device of the
in-RAM image (the image file is deleted after boot; only the loop device holds
it): a changed block is a read error, and root can't change `/rom`. `/init`
(`builder/initramfs/init`) has no shell: on an error it prints the reason and init
exits (kernel panic), as a missing root does in the p1-p3 layout. The overlay
pool on p2 is encrypted and authenticated (AES-128-GCM, ZFS native
encryption; dataset names and sizes are not): without the passphrase it can be
neither read nor changed undetected. The passphrase goes from the keyboard
through d0 (Ctrl+Alt+0, the path of the root login) or the serial
console straight to `zfs load-key`. If the overlay can't be mounted, preinit
reboots instead of starting with default settings.

### Password protected access

SSH, the serial console, Ctrl+Alt+0 in d0, they all ask for the root
password; set one with `passwd`, an empty one lets anyone in. There's no
editable command line or failsafe mode.

## Open

- [ ] **The overlay can replace system files.** p3 (or the RAM layout's p2 pool) isn't verified: whoever
      can write to it can shadow any file of the verified root, e.g. `/etc/init.d/d0`,
      `/etc/rc.common` or `/usr/bin/lxc-start`. Options:
  - [ ] Discard the overlay outside an allowlist at boot
- [x] **Unfiltered PulseAudio only for chosen desktops**: the second,
      open socket. A desktop gets everything only with `audio_full=1` in
      `/etc/config/d0` (its `sec_pulse -a`), through its own slot.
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



