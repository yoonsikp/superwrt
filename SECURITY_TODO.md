# Security TODO

Open points in superwrt's security design, and what still has to be checked
on a box. General items are in `TODO.md`.

## Open

- [ ] **The overlay can replace system files.** p3 isn't verified: whoever
      can write to it (the disk in hand, or root planting something lasting)
      can shadow any file of the verified root, e.g. `/etc/init.d/desktop`,
      `/etc/rc.common` or `/usr/bin/lxc-start`. desktop0's config and rootfs
      are safe (`/rom/usr/share/lxc-system`), the scripts that start it
      aren't. Options:
  - [ ] Discard the overlay outside an allowlist at boot (a preinit hook
        after `mount_root`, code from the verified erofs): keep settings
        (`/etc/config`, `/etc/sway/config`, `/etc/pulse-state`,
        `/etc/dropbear`, `/etc/shadow`, `/etc/hostid`, `/root`, ...), drop
        everything else. Costs: packages added with `apk` don't survive a
        reboot; the allowlist must be complete (start from what
        sysupgrade's backup keeps).
  - [ ] Authenticate p3 itself: dm-integrity with a keyed hash (or dm-crypt
        with authenticated encryption), the key sealed in the TPM (PCR 7:
        any kernel signed with our db key, survives upgrades) or entered at
        boot; unlocked in preinit (`tpm2-tools`, `cryptsetup`), no
        initramfs needed. Check what OpenWrt 25.12 offers (TPM kernel
        module, `tpm2-tools`, `cryptsetup` with integrity).
- [ ] **The root login runs through desktop0** (Ctrl+Alt+0): the compositor
      sees every key typed into it, so a compromised desktop0 gets the
      host's root password. Move root login out of desktop0 (serial or SSH
      only), or log into an unprivileged admin account there that needs a
      second factor (e.g. a FIDO key, `fido` branch).
- [ ] **desktop0 is privileged**: root in it is host root, kept in check by
      dropped capabilities and seccomp only. Unprivileged desktop0: an
      `lxc.idmap`, the rootfs as an idmapped mount (erofs supports it in
      6.12: `FS_ALLOW_IDMAP`), device nodes (`card0`, `/dev/input/*`, also
      hotplugged ones) owned by its mapped users, possibly no seatd
      (`LIBSEAT_BACKEND=noop`), `lxc.prlimit.rtprio` instead of
      `sys_nice` (done). Check first: LXC's `idmap=container` for the
      rootfs.
- [ ] **`/run/pulse-open` gives every host user PulseAudio unfiltered**,
      recording the mic included, for as long as it exists (`system.pa`).
      Make it switchable (e.g. `option open_socket` in
      `/etc/config/desktop`), or drop it once no desktop needs it.
- [ ] **`sec_pulse`**:
  - [ ] one user (`audio`) for all slots: a desktop that takes over its
        `sec_pulse` reaches the others' (harmless, they're filtered) and
        the host's PulseAudio unfiltered (the mic). Separate users per
        slot, or a jail (no_new_privs, seccomp).
  - [ ] desktops still see the host's outputs and inputs and can change
        any stream's volume they can name; other programs' lists are
        answered empty.
  - [ ] a microphone allowlist per desktop (recording only from the real
        mic source, never from monitors), if a desktop needs the mic.
- [ ] **Landlock** in the kernel (`CONFIG_SECURITY_LANDLOCK`, `landlock` in
      `CONFIG_LSM`): lets programs sandbox themselves (pacman's download
      sandbox needs it). A hardening feature; check in `build.sh` too.

## To check on a box

None of this has run end to end yet (next full build: `build.sh`,
`build-rootfs.sh`, `image.sh`, sysupgrade):

- [ ] Layout: `/run/desktop/N/{wayland,pulse}` (root, display, audio),
      entry points `/run/desktop-lxc/N/share` (0700, the container's root),
      desktop0 from `/rom/usr/share/lxc-system` (`lxc-start -P`).
- [ ] In desktop0: `/run/display` is `root:display` 0750 (user `audio`
      can't reach the Wayland sockets or the login), `sec_pulse` runs as
      `audio` on `/run/audio/N/native`.
- [ ] In a desktop: `pactl info` works, `parecord` gets "Access denied",
      pavucontrol opens without errors and lists no other desktop's
      streams.
- [ ] `/run/pulse-share` is `pulse:65001` 0750 (no host user but root gets
      in); `/dev/snd/*` is `root:pulse` 0660.
- [ ] Real-time sway (kernel without RT group scheduling,
      `lxc.prlimit.rtprio`): `awk '{print $41}' /proc/$(pidof sway)/stat`
      in desktop0 prints 2.
- [ ] Shutdown: all desktops stop cleanly within procd's limit (22 s, then
      desktop0 2 s).
