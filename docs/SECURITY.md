# Security


## Kernel vs stock OpenWrt
Compared with the official v25.12.6 x86/64 kernel (Linux 6.12). Set in `kernel-config`
unless marked `diffconfig`.

Added, built in:
- **Verified root**: device-mapper (a module in stock, `kmod-dm`), dm-verity and dm-init
  (not in OpenWrt at all), with DAX and SHA-256 built in so that device-mapper can be too.
  dm-crypt, dm-mirror and md RAID stay modules.
- **EROFS** (the rootfs, `diffconfig`: `TARGET_ROOTFS_EROFS`); stock uses squashfs/ext4.
- **Lockdown LSM**, confidentiality mode from early boot (stock has `CONFIG_SECURITY` off;
  `diffconfig`: `KERNEL_SECURITY`). No other LSMs (SELinux, IPE, network hooks).
- **Module signing**, forced (`MODULE_SIG_FORCE`), SHA-512 with the build's own RSA key;
  brings in the system keyring and the X.509/PKCS#7 parsers. Modules are signed when
  packaged (`patches/0002-*`).
- **KASLR** (`RANDOMIZE_BASE`, `RANDOMIZE_MEMORY`), off in stock.
- **simpledrm** (`SYSFB_SIMPLEFB`, `DRM_SIMPLEDRM`): a DRM device on the firmware
  framebuffer for GPUs without a driver.
- **DRM: no EBUSY for a plane that was off** (`patches/0003-*`, a kernel patch): with
  the pointer hidden or just shown again, i915 refused sway's next frame ("cursor A busy with a previous
  commit") and the screen kept its old picture until something else changed.
- **PARTUUID in partition events** (`patches/0004-*`, a backport from Linux 6.13): a
  partition's hotplug event carries its PARTUUID, so the ZFS package makes
  `/dev/disk/by-partuuid` links without reading the disk.

Changed:
- **Pre-emption**: full (`PREEMPT`, switchable at boot with `preempt=` through
  `PREEMPT_DYNAMIC`); stock has `PREEMPT_NONE`, the server model.
- **Transparent huge pages**, `madvise` by default (changeable in
  `/sys/kernel/mm/transparent_hugepage/enabled`); off in stock.

On in stock, now off:
- **VT, fbdev (`FB`), fbcon, DRM fbdev emulation**: no console on the screen, no `/dev/fb0`
  (needs `patches/0001-*`, as `kmod-fb` would force them back on).
- **SysRq, kexec, crash dump, RT group scheduling, kallsyms** (`diffconfig`).
- **radeon** (`kernel-config`, and `kmod-drm-radeon` off in `diffconfig`): with it
  enabled, amdgpu leaves GCN 1.0/1.1 GPUs (SI, CIK) to radeon, which superwrt doesn't
  install, so they got no driver. Off, amdgpu takes them; pre-GCN AMD GPUs keep only the
  firmware framebuffer (simpledrm), as before.


## Console and boot (`files-boot/`, `diffconfig`)

### No console on the screen

The kernel is built without virtual terminals (`kernel-config`:
`# CONFIG_VT is not set`; the framebuffer text console goes with it): no
tty1…tty63, no login or shell on the screen, no kernel keyboard handling
(Ctrl+Alt+Fn, Ctrl+Alt+Del do nothing), and nothing typed in sway can reach
a console. The screen stays dark until desktop0's sway starts, and stays
dark if it stops; boot and kernel messages only go to the serial console.

On OpenWrt 25.12 this also needs
`patches/0001-kernel-cut-fbdev-out-of-the-DRM-kmod-chain.patch`, a backport
of the upstream change of that name: in 25.12 `kmod-drm` depends on
`kmod-fb`, and `kmod-fb` forces `CONFIG_VT=y`, `CONFIG_VT_CONSOLE` and the
framebuffer console; package settings are applied after `kernel-config`, so
they won. With the backport `kmod-fb` isn't pulled in (nor selectable on
x86/64). `kernel-config` also turns off the DRM fbdev emulation and the
fbdev layer: no `/dev/fb0` (otherwise drm and i915 would need fbdev helper
modules no package ships any more). `build.sh` checks all of it. On the box:
`zcat /proc/config.gz | grep -E '^CONFIG_VT=|^CONFIG_FRAMEBUFFER_CONSOLE=|^CONFIG_FB='`
prints nothing, and there's no `/dev/tty1` or `/dev/fb0`. Checked with `build.sh … prep` on a
v25.12.6 tree: the backport applies, `kmod-drm`, `kmod-drm-kms-helper`,
`kmod-drm-i915` and `kmod-backlight` stay selected, no `kmod-fb*` package
is, and the merged kernel config has the three symbols off (the kernel
itself not built there).

`files-boot/etc/inittab` (shipped in the image; procd reads it before any boot
script runs) has only `/bin/login` (always asks for the password) on
`ttyS0`/`hvc0`. sysupgrade keeps `/etc/inittab`: a box first installed
from an older image keeps its old lines. A leftover `tty1` line is harmless
(no `/dev/tty1`; procd skips entries for missing devices), but a stock
`::askconsole:/usr/libexec/login.sh` line only asks for a password with
`ttylogin=1` in `/etc/config/system`; check with `cat /etc/inittab`.

Without a local console, admin access is SSH, the serial console or
Ctrl+Alt+0 in desktop0 (that one needs desktop0 running); debugging boot
problems needs the serial console.

The desktops (`/etc/init.d/desktop`, desktop0, Ctrl+Alt+0…6):
[`lxc/misc/compositor.md`](../lxc/misc/compositor.md).

### Boot hardening (`diffconfig`)

- `# CONFIG_KERNEL_MAGIC_SYSRQ is not set`: SysRq is compiled out of the
  kernel. A `kernel.sysrq = 0` sysctl only takes effect at S11, so SysRq
  (e.g. Alt+SysRq+B) would still work during early boot.
- `CONFIG_TARGET_PREINIT_DISABLE_FAILSAFE=y`: no failsafe mode. Otherwise
  preinit offers "press [f] + enter" (a root shell without password) on
  every boot (and `failsafe=true` on the command line would do the same);
  with this set, preinit ignores both. Recovery is then by reflashing, not
  failsafe. OpenWrt's preinit still waits 4 s for a debug-level key with
  failsafe off; `files-boot/lib/preinit/30_failsafe_wait` replaces it with no
  wait (remove the file if failsafe is turned back on).
- No editable command line: the UKI on the ESP (started by the boot
  entry, or by GRUB with no menu, editor or prompt: it reboots if the UKI fails), whose command line is part of the (signed) file. With Secure Boot (your
  own keys, `image.sh -k`) only your signed UKI boots, and the verified root
  can't be swapped. Still needed on the box: a firmware password and boot
  order lock, or anyone at the keyboard can switch Secure Boot off or boot
  other media.
- Kernel lockdown, confidentiality mode, from early boot (`kernel-config`,
  and `CONFIG_KERNEL_SECURITY=y` here: OpenWrt applies `.config`'s
  `CONFIG_KERNEL_*` after `kernel-config`). Root, including root in a
  privileged desktop, can't change the running kernel: no `/dev/mem`,
  `/dev/kmem`, `/dev/port`, `iopl`/`ioperm`, MSR writes, unsigned kexec,
  hibernation, ACPI table overrides, BPF kernel writes, and no unsigned
  kernel modules. Nor can it read kernel memory: no debugfs at all (a read
  gives "debugfs access is restricted"), no eBPF kernel reads (bpftrace,
  most of bcc), no `perf` on the kernel (kprobes and tracefs aren't in
  OpenWrt's kernel; `/proc/kcore` went with kexec, below). Networking, nftables, LXC (its cgroup
  device filters are eBPF without kernel reads), ZFS, efibootmgr and signed
  modules work as before (QEMU: booted, boot entry made, debugfs read refused).
- No kexec (`# CONFIG_KERNEL_KEXEC is not set`, `# CONFIG_KERNEL_CRASH_DUMP
  is not set` here; OpenWrt's x86 default has both on): no booting another
  kernel from the running one, so no way around Secure Boot that way, and
  no `/proc/kcore`. No kdump either (not used here).
- KASLR (`CONFIG_RANDOMIZE_BASE`, `CONFIG_RANDOMIZE_MEMORY`, off in
  OpenWrt): the kernel lands at a random address on every boot. `dmesg`
  is root only (`CONFIG_SECURITY_DMESG_RESTRICT`, an OpenWrt default), and
  OpenWrt's kernel has no `/proc/kallsyms` (`# CONFIG_KERNEL_KALLSYMS is
  not set`).
- Signed kmods: lockdown selects `CONFIG_MODULE_SIG` and refuses every
  unsigned module, and OpenWrt doesn't sign its kmods.
  `patches/0002-build-sign-kernel-modules-when-packaging.patch` signs every
  `.ko` when it is packaged (after stripping, which would drop the
  signature), with the kernel build's own key (`certs/signing_key.pem` in
  the kernel build directory: keep the build host safe; the key is made
  once and reused until the kernel is rebuilt from scratch, so single
  packages can still be rebuilt with `build.sh pkg`).
  `CONFIG_MODULE_SIG_FORCE=y` refuses unsigned modules in the signature
  check itself, not only through lockdown. Kmods from
  OpenWrt's servers are unsigned and won't load. The build host needs
  OpenSSL headers (e.g. `libssl-dev`) for the kernel's `sign-file`.
- Without Secure Boot all of this holds until the next reboot: root can
  change the boot partition. With it, only your signed UKI boots. `build.sh` checks the merged config, `.config`,
  the signing patch and the OpenSSL headers. On the box (no securityfs in
  OpenWrt's kernel, so no `/sys/kernel/security/lockdown`):
  `dmesg | grep -i 'locked down'` shows "Kernel is locked down from Kernel
  configuration". Signed modules still load at any time (e.g. dm-crypt
  when a LUKS disk is opened); `kernel.modules_disabled=1` would stop that
  too, but is off for now.

### RAM layout (README "RAM layout")

The root filesystem is in the UKI's initramfs: Secure Boot checks it with the
kernel and the command line. At runtime it's the same erofs with the same
dm-verity as on p2 in the p1-p3 layout, over a read-only loop device of the
in-RAM image (the image file is deleted after boot; only the loop device holds
it): a changed block is a read error, and root can't change `/rom`. `/init`
(`initramfs/init`) has no shell: on an error it prints the reason and init
exits (kernel panic), as a missing root does in the p1-p3 layout. The overlay
pool on p2 is encrypted and authenticated (AES-128-GCM, ZFS native
encryption; dataset names and sizes are not): without the passphrase it can be
neither read nor changed undetected. The passphrase goes from the keyboard
through desktop0 (Ctrl+Alt+0, the path of the root login) or the serial
console straight to `zfs load-key`. If the overlay can't be mounted, preinit
reboots instead of starting with default settings.

### Admin access

SSH, the serial console, Ctrl+Alt+0 in desktop0 (all ask for the root
password; set one with `passwd`, an empty one lets anyone in). There's no
boot menu or editable command line.

## Open

- [ ] **The overlay can replace system files.** p3 (or the RAM layout's p2 pool) isn't verified: whoever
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
        module, `tpm2-tools`, `cryptsetup` with integrity). RAM layout:
        ZFS native encryption (AES-GCM, authenticated) of `<pool>/overlay`,
        with the same key sources.
- [ ] **The root login runs through desktop0** (Ctrl+Alt+0): the compositor
      sees every key typed into it, so a compromised desktop0 gets the
      host's root password. Move root login out of desktop0 (serial or SSH
      only), or log into an unprivileged admin account there that needs a
      second factor (e.g. a FIDO key, `fido` branch).
- [x] **Unfiltered PulseAudio only for chosen desktops**: the second,
      open socket (`/run/pulse-open`, every host user, the mic included) is
      gone. A desktop gets everything only with `full_audio=1` in
      `/etc/config/desktop` (its `sec_pulse -a`), through its own slot.
- [ ] **`sec_pulse`**:
  - [ ] one user (`audio`) for all slots: a desktop that takes over its
        `sec_pulse` reaches the others' (harmless, they're filtered) and
        the host's PulseAudio unfiltered (the mic). Separate users per
        slot, or a jail (no_new_privs, seccomp).
  - [ ] desktops still see the host's outputs and inputs, and change the
        outputs' volume and mute, shared by all desktops (a desktop can
        turn the sound down for the others: an annoyance, no leak).
        Refused: stream and mic volume and mute, default device, suspend,
        card profile, ports, latency offset, moving streams, removing
        samples. Other programs' lists are answered empty.
  - [ ] a microphone allowlist per desktop (recording only from the real
        mic source, never from monitors), if a desktop needs the mic.
- [ ] **Landlock** in the kernel (`CONFIG_SECURITY_LANDLOCK`, `landlock` in
      `CONFIG_LSM`): lets programs sandbox themselves (pacman's download
      sandbox needs it). A hardening feature; check in `build.sh` too.
- [ ] **The module signing key stays on the build host**
      (`certs/signing_key.pem` in the kernel build folder): whoever gets it
      can sign modules the kernel accepts. Option: ephemeral keys (as Arch,
      Fedora, Cloudflare): `build.sh` deletes the private key after the
      build, and before the next one cleans the kernel and the out-of-tree
      kmods (openzfs, hid-multitouch-custom) and their old `.apk`s, so a new
      key is made and everything is signed with it. Costs: no adding or
      rebuilding a kmod later (each change means a new image), and a full
      kernel and kmod rebuild every time. Or: keep the key encrypted or
      offline between builds.


