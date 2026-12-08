# Display: one trusted compositor, desktops as clients

`desktop0` is a trusted compositor container (Alpine, sway, seatd). It
alone owns the screen, the GPU's display device and the built-in input
devices. Desktops `desktop1`…`desktop6` are LXC containers that only get a
tagged Wayland socket: they show their whole session as one window and
can't read the keyboard, capture the screen, inject input or switch VTs.
Video/Wayland only (audio is separate).

| Key (only `desktop0` handles it) | Shows |
|---|---|
| Ctrl+Alt+0 | workspace `SYSTEM`: the host's root login (password), with a title bar `SYSTEM` all the time |
| Ctrl+Alt+1 … 6 | `desktop1` … `desktop6`, fullscreen |
| Ctrl+Alt (alone) | the desktop label: the window's title bar (`[desktopN] …`) over the top of the screen, for 3 s; held: until 3 s after release (shown for 3 s after every switch, 5 s when a desktop's window opens) |

```
OpenWrt host ── /etc/init.d/desktop ──┬─ desktop0  /rom/usr/share/lxc-system/desktop0 (read-only)
  no VTs (no console on the screen)   │    seatd + sway + sec_ctx_wl; card0, renderD128, /dev/input
  login_sock: /bin/login on           │    slots' wayland/ + pulse/, login/ (each mounted)
  /run/desktop/login/login.sock       │
                                      ├─ desktop1  /run/desktop-lxc/1/share at /mnt/slot (wayland/, pulse/), renderD128 opt.
                                      └─ …desktop6
```

## Build and install

1. **Build desktop0's root filesystem** (a normal user with a range in
   /etc/subuid and uidmap installed, x86_64 host or qemu-user; see the
   script header):

   ```sh
   lxc/desktop0/build-rootfs.sh ~/desktop0-out
   ```

   Alpine 3.23 (sway ≥ 1.11 is required for the tag rules), sway rebuilt
   from Alpine's source (same archive and checksum) with
   `sway-sandboxed-placement.patch`, `sway-bind-passthrough.patch`,
   `sway-title-overlay.patch` and `sway-xdg-shell-v6.patch`: a few minutes on x86_64, much longer
   under qemu-user (e.g. on an aarch64 build host). Checked
   against the release checksum; ~294 MB, ~88 MB in the squashfs.
   `/etc/desktop0.packages` inside lists every package version.

2. **Put it in the image** together with the host overlay. The default
   rootfs size (image.sh `-r`, 192 MiB) has room for it:

   ```sh
   ./builder/image.sh -F files-boot -F files-desktop -F ~/desktop0-out -p packages.txt ~/openwrt
   ```

   It ends up in the main squashfs at `/usr/share/lxc-system/desktop0/rootfs`;
   desktop0 runs it from `/rom/...`, which nothing can write to. A
   sysupgrade updates it with the rest of the system.

3. **On the box:** nothing to do. The ImageBuilder enables every init
   script in the image, so `desktop` and `login_sock` start at boot.
   Without rebooting: `/etc/init.d/desktop start`.

   `/etc/init.d/desktop disable` stops it starting at boot, but only until
   the next sysupgrade: the enable links are part of the image, and
   sysupgrade doesn't keep their removal.

`/etc/init.d/desktop start`: creates `/run/desktop` (root only, 0700) with
the slots `1…6` (each with `wayland/` and `pulse/`) and `login/` in it, starts the login bridge,
starts desktop0 from its own LXC directory in the image (`lxc-start -P
/rom/usr/share/lxc-system -n desktop0`: config and rootfs read-only and
verified, independent of `lxc.conf`; by hand too, e.g. `lxc-attach -P
/rom/usr/share/lxc-system -n desktop0`), waits for its
sockets, then starts every `desktop1`…`desktop6` that exists in the LXC
directory (lxcpath from `/etc/lxc/lxc.conf`, default `/srv/lxc`; a separate
disk on `/srv` is fine). `stop`
does the reverse.

## What's where

| File | Role |
|---|---|
| `lxc/desktop0/build-rootfs.sh` | builds desktop0's root filesystem (rebuilds sway with the patches below) |
| `lxc/desktop0/sway/sway-sandboxed-placement.patch` | sway 1.11: tagged clients can't move their windows (fullscreen on and off only where the window is: the output they name is ignored) or put popups outside their window |
| `lxc/desktop0/sway/sway-bind-passthrough.patch` | sway 1.11: `bindsym --passthrough`: the binding runs and the key still goes to the focused window (for the label's Ctrl+Alt bindings) |
| `lxc/desktop0/sway/sway-title-overlay.patch` | sway 1.11: `title_overlay <seconds>`: the window's title bar drawn over its top (fullscreen, or no title bar of its own), the window keeps its size; sway's own timer hides it. With `workspace` in the same command list, the switch and the label reach the screen in the same frame (the desktop label); the label takes no clicks, they go to the window under it. Also centres titles on the whole bar, not in what the marks leave |
| `lxc/desktop0/sway/sway-xdg-shell-v6.patch` | sway 1.11: `xdg_wm_base` version 6 instead of 5 (wlroots 0.19 supports it); nested Hyprland (Aquamarine) binds version 6 unconditionally and aborts on 5 |
| `lxc/desktop0/bugfixes.md` | display bugs found on i915 (broken frames with direct scan-out, refused frames with a hidden cursor): findings, causes, fixes |
| `lxc/desktop0/rootfs/` | desktop0's own files (copied in by the build) |
| `…/usr/local/sbin/display-init` | desktop0's PID 1 (under `tini`): seatd (`SEATD_VTBOUND=0`), sway as `display`; restarts sway, each time after stopping the old session's processes (everything running as `display`), recreating its runtime folder, and restarting seatd if it died |
| `…/etc/sway/config` | built-in sway config: keys, slot sockets, tag rules, the desktop label (title bars, `title_overlay` in the key bindings) |
| `…/usr/local/bin/slot-socket` | one `sec_ctx_wl` per slot, restarted if it exits, stops with sway |
| `…/usr/local/bin/login-shell` | Ctrl+Alt+0: switch to `SYSTEM`, focus the root shell there or start one (app id `system-login-shell`, assigned to `SYSTEM`); one start at a time (`flock`); foot with JetBrains Mono 11 (`monospace` for what it lacks), no middle-click paste |
| `lxc/desktop0/sec_ctx_wl.c` | creates a tagged socket (see below) |
| `lxc/desktop0/sec_pulse.c` | PulseAudio proxy per slot: playback yes, recording no ([audio.md](../desktop0/audio.md)) |
| `lxc/desktop0/Makefile` | builds `sec_ctx_wl` and `sec_pulse` (inside the build) |
| `files-desktop/usr/libexec/desktop0-devices` | on the host: which input devices and GPU cards desktop0 gets (the device files' group), and their fake udev database (`/run/desktop0-udev`, desktop0's `/run/udev`, read-only) |
| `files-desktop/etc/config/desktop` | host settings: `all_input` (below) |
| `files-desktop/usr/share/lxc-system/desktop0/config` | desktop0's LXC config, used from `/rom` (read-only, verified) |
| `lxc/misc/desktop.conf` | the config every desktop image carries (LXC's base, devices, render node, FUSE, TUN); a desktop from an image: [README.md](README.md) |
| `README.md`, "Autostart a graphical session" | for desktop1…6: their session (nested sway) as a systemd user service, `desktop-session.service` |
| `lxc/patches/kwin/` | KWin patch for nested scrolling (a KDE desktop) |
| `lxc/patches/sunshine/` | Sunshine in a desktop: libvirtualhid patch for Wayland keyboard/mouse input, build instructions |
| `files-desktop/etc/sway/config` | **local sway settings** (outputs, keyboard layout), edited on the host |
| `files-desktop/etc/init.d/desktop` | starts/stops desktop0 and the desktops |
| `files-desktop/etc/init.d/login_sock` | Ctrl+Alt+0 host side: `socat` runs `/bin/login` per connection |
| `files-desktop/etc/profile.d/resize.sh` | that login's terminal size: its pty (made by socat) starts at 0×0, so BusyBox `resize` asks the terminal; run `resize` again after the window changes size |
| `files-desktop/etc/init.d/backlight` | the screen backlight for desktop0 (brightness keys): picks the device, links it at `/run/backlight` |

desktop0's LXC config: rootfs read-only from `/rom`, `tini` as init, no
network, tmpfs `/run` and `/tmp`, each slot folder and the login folder
bind-mounted (not `/run/desktop` itself, which is root only), devices
limited to the basics plus `226:*` (DRM) and `13:*` (input),
`/etc/sway/config` mounted read-only at `/etc/sway/local.conf`, and
the screen backlight's `brightness` (writable for the display group) and
`max_brightness` at `/run/backlight/` (see below).
Capabilities: only `chown kill setuid setgid` (`lxc.cap.keep`): what
`display-init` and `su` need (`display` empties its own runtime folder, so
root needs no `dac_override`). Root inside can't mount, change the network,
trace processes etc. sway runs at normal priority: real-time sway
(`lxc.prlimit.rtprio = 1`) was tried and dropped, see desktop0's config.
desktop0 has twice a desktop's CPU weight instead (`lxc.cgroup2.cpu.weight =
200`), so sway keeps up while several desktops are busy.
Not kept: `sys_admin` (seatd is first to open the display device, so it
becomes DRM master without it; if sway can't get the display on a box, add
it first). The compositor user `display` is uid/gid 65000, not 1000: in
privileged containers a desktop's first user (1000) would otherwise be the
same kernel user and own its slot folder. Xwayland is disabled (its
clients would carry no security-context tag).

### Input devices

By default desktop0 gets only built-in input devices (PS/2, I2C, SPI,
ACPI/platform buses): the device file of a USB, Bluetooth or virtual
(uinput/uhid) one stays the host root's, which nothing in desktop0 can
open, and it isn't on sway's device list either. So nothing plugged in or
injected can type into the compositor. To use all input devices, on the
host:

```sh
uci set desktop.desktop0.all_input=1
uci commit desktop
/etc/init.d/desktop restart
```

The host's `/usr/libexec/desktop0-devices` reads it (run by
`/etc/init.d/desktop` and by hotplug); `logread -e desktop0-devices` shows
the mode and each device. Risk: with all devices, a desktop
given `/dev/uinput` (e.g. Sunshine for gamepads) can type into desktop0,
Ctrl+Alt+0 to the root login included. sway reads its devices when it
starts; one plugged in later needs a restart either way.

### Changing sway settings

Edit `/etc/sway/config` on the host (kept across sysupgrade), then
`/etc/init.d/desktop restart`. It's included before the built-in policy,
so it can set outputs, input and looks, but the keys, slots and tag rules
come after it and win. It is trusted like the image (only host root can
edit it): a sway config can run commands.

**Brightness keys** (laptop screen): `/etc/init.d/backlight` picks the GPU's
own backlight at boot (`type` raw: `intel_backlight`, `amdgpu_bl0`/`1`, …;
else the first one, e.g. `acpi_video0`), links it at `/run/backlight` and
gives the display group (gid 65000) write access to its `brightness`.
desktop0 gets just `brightness` and `max_brightness` at `/run/backlight/`
(the rest of `/sys` stays read-only). The two `bindsym XF86MonBrightness…`
lines in the host's `/etc/sway/config` template are ready to uncomment. A
copy kept from an older image doesn't have them: copy them from
`/rom/etc/sway/config`. No backlight: no mount, the keys do nothing.

## Desktop containers (desktop1 … desktop6)

Yours to create (any distribution). They need only their slot directory,
optionally the render node, and no `card0`, `/dev/input`, `/dev/tty*` or
seatd:

```
lxc.mount.entry = /run/desktop-lxc/1/share mnt/slot none bind,create=dir 0 0
lxc.cgroup2.devices.allow = c 226:128 rwm
lxc.mount.entry = /dev/dri/renderD128 dev/dri/renderD128 none bind,optional,create=file 0 0
```

- **Mount it at `/mnt/slot`, not under `/run`:** systemd (Debian and
  most others) mounts a fresh tmpfs on `/run` at boot, which hides a bind
  mount below it. The host side stays `/run/desktop/N` (tmpfs,
  emptied at boot, not on `/srv`).
- **No `c 226:0` (`card0`) allow line:** without it root in the desktop
  can't `mknod` the display device and fight desktop0 for the screen.
- **No seatd:** with `WAYLAND_DISPLAY` set, wlroots uses its Wayland
  backend and opens no display or input devices (Debian's sway needs the
  `libseat1` library installed, not the daemon).

Inside, start the session as a Wayland client of desktop0, e.g. nested
sway, as a systemd user service with lingering: it starts at boot without
a login, and systemd provides `XDG_RUNTIME_DIR` and a session bus, so
PipeWire/PulseAudio work too. The unit is in the top
[`README.md`](../../README.md) ("Autostart a graphical session"); save it
in the desktop as `desktop-session.service` (e.g. from the host to
`/srv/lxc/desktopN/rootfs/root/`), then inside, as root (`USER` = the
desktop's user):

```sh
loginctl enable-linger USER
mkdir -p ~USER/.config/systemd/user
cp desktop-session.service ~USER/.config/systemd/user/
chown -R USER: ~USER/.config
systemctl --user -M USER@ daemon-reload
systemctl --user -M USER@ enable --now desktop-session
```

Managing it afterwards:

| As | Command |
|---|---|
| `USER` | `systemctl --user restart desktop-session`, `journalctl --user -u desktop-session` |
| `root` | `systemctl --user -M USER@ restart desktop-session`, `su - USER -c 'XDG_RUNTIME_DIR=/run/user/$(id -u USER) journalctl --user -u desktop-session'` |

`systemctl -M USER@` finds that user's service manager itself; no
`XDG_RUNTIME_DIR` needed. `journalctl` doesn't take `-M USER@` (`No
machine 'USER@' known`), hence the `su`. Remove whatever started the session before (an old system
service, a getty autologin, `sway` in `.profile`), or two sways start.

A lingering user service runs without a login session, so nothing sets
`XDG_SESSION_TYPE` or `XDG_CURRENT_DESKTOP` (a login or display manager
normally does): set them here. Without `XDG_SESSION_TYPE=wayland`,
Chromium-based browsers (Brave) pick X11 through Xwayland, with no pinch
zoom or touchpad gestures (check `brave://gpu`, "Ozone platform"). Keep
`include /etc/sway/config.d/*` in the desktop's sway config: on Debian it
passes `WAYLAND_DISPLAY` and these variables on to user services
(portals: file dialogs, screen sharing).

`Restart=always` waits for desktop0's socket at boot and reconnects when
desktop0 restarts (the whole slot directory is mounted, so a new socket
shows up). For a single app, `cage -- APP` instead of sway. Without access
to `renderD128` (its owner/group numbers come from the host), set
`WLR_RENDERER=pixman`.

wlroots compositors (sway, labwc) and KDE's KWin run nested; GNOME's
nested mode is the least reliable. The whole session is one window on
workspace `desktopN`.

### Unprivileged desktop (example: desktop2, Debian 13 or Fedora 45, Brave in cage)

Root in an unprivileged desktop is an unprivileged host uid (here
2000000), so a root exploit in it doesn't become host root. The one
difference for the slot: LXC mounts an unprivileged container's
`lxc.mount.entry` lines *as its root*, which can't get through the host's
root-only `/run/desktop`. So `/etc/init.d/desktop` gives every desktop its
own entry point before starting it: `/run/desktop-lxc/N` (owned by that
container's root, 0700) with its slot folder bind-mounted at `share`, removed
again on stop. Privileged desktops get one too (owned by root), so every
desktop's config mounts its slot the same way. (An LXC hook can't do this:
hooks run inside the container's user namespace too.)

On the host:

```sh
# 1. Kernel support (OpenWrt's default) and the render node
zcat /proc/config.gz | grep CONFIG_USER_NS     # CONFIG_USER_NS=y
ls -l /dev/dri/renderD128                       # crw-rw-rw-: usable as is;
                                                # otherwise ideas.md, "Device ownership"
# 2. Where containers live: lxc.lxcpath in /etc/lxc/lxc.conf (read by the
#    LXC tools and /etc/init.d/desktop; default /srv/lxc). It must be on a
#    data disk, not the overlay (128 MiB), and every directory on the way
#    passable (x) for host uid 2000000, e.g. 0755. Once, your path:
grep -q '^lxc.lxcpath' /etc/lxc/lxc.conf || echo 'lxc.lxcpath = /srv/lxc' >> /etc/lxc/lxc.conf
# 3. Initial config (lxc-create copies it into the container's config;
#    the file itself can go afterwards); the rest below. For a desktop from
#    one of our images instead: README.md
cat > /tmp/desktop2.conf <<'EOF'
lxc.include = /usr/share/lxc/config/userns.conf
lxc.idmap = u 0 2000000 65536
lxc.idmap = g 0 2000000 65536
lxc.net.0.type = veth
lxc.net.0.link = br-lan
lxc.net.0.flags = up
EOF

# 4. Create it from the LXC image server (rootfs owned by 2000000), either
lxc-create -n desktop2 -f /tmp/desktop2.conf -t download -- -d debian -r trixie -a amd64
# or
lxc-create -n desktop2 -f /tmp/desktop2.conf -t download -- -d fedora -r 45 -a amd64
#    (lxc-create -n x -t download -- --list: the releases on offer)
```

Unprivileged creation needs `lxc-usernsexec` (in `packages.txt`). The id
range (root 2000000, its first user 2001000) is the config's `lxc.idmap`
lines alone: no `/etc/subuid`, root's `lxc-start` writes the mapping itself.

Then add to `<lxcpath>/desktop2/config`:

```
lxc.mount.entry = /run/desktop-lxc/2/share mnt/slot none bind,create=dir 0 0
# Devices: once the container has its own cgroup2 rule, everything not
# listed is refused, and the download template's common.conf only allows
# the basics with cgroup v1 keys (ignored here). So: null, zero, full,
# random, urandom, tty, console, ptmx, the terminals, and the render node
lxc.cgroup2.devices.allow = c 1:3 rwm
lxc.cgroup2.devices.allow = c 1:5 rwm
lxc.cgroup2.devices.allow = c 1:7 rwm
lxc.cgroup2.devices.allow = c 1:8 rwm
lxc.cgroup2.devices.allow = c 1:9 rwm
lxc.cgroup2.devices.allow = c 5:0 rwm
lxc.cgroup2.devices.allow = c 5:1 rwm
lxc.cgroup2.devices.allow = c 5:2 rwm
lxc.cgroup2.devices.allow = c 136:* rwm
lxc.cgroup2.devices.allow = c 226:128 rwm
lxc.mount.entry = /dev/dri/renderD128 dev/dri/renderD128 none bind,optional,create=file 0 0
# Sound: nothing to mount, the socket is in the slot (/mnt/slot/pulse/native)
```

and start it (`lxc-start -n desktop2`, the first time: `lxc-attach`
needs it running; afterwards `/etc/init.d/desktop` starts it at boot,
unless `option autostart '0'` in its section of `/etc/config/desktop`,
e.g. `uci set desktop.desktop2=desktop && uci set desktop.desktop2.autostart=0 && uci commit desktop`;
its slot is made anyway, so `lxc-start -n desktop2` by hand still works).
`/etc/init.d/desktop restart` (or start) sets up the entry point; a bare
`lxc-start` before that fails with the slot mount.

Inside (`lxc-attach -n desktop2`), as root, on **Debian 13**:

```sh
apt update && apt install -y curl ca-certificates cage systemd-container
curl -fsSLo /usr/share/keyrings/brave-browser-archive-keyring.gpg \
    https://brave-browser-apt-release.s3.brave.com/brave-browser-archive-keyring.gpg
echo 'deb [signed-by=/usr/share/keyrings/brave-browser-archive-keyring.gpg] https://brave-browser-apt-release.s3.brave.com/ stable main' \
    > /etc/apt/sources.list.d/brave-browser-release.list
apt update && apt install -y brave-browser
useradd -m -s /bin/bash browser
loginctl enable-linger browser
```

or on **Fedora 45** (dnf5):

```sh
dnf install -y cage systemd-container dnf-plugins-core
dnf config-manager addrepo --from-repofile=https://brave-browser-rpm-release.s3.brave.com/brave-browser.repo
dnf install -y brave-browser
useradd -m -s /bin/bash browser
loginctl enable-linger browser
```

Then, on both, the session unit as above
(`desktop-session.service` from the top `README.md`, saved from the
host, e.g. to `<lxcpath>/desktop2/rootfs/root/`), with cage
instead of sway:

```
ExecStart=/usr/bin/cage -- /usr/bin/brave-browser --ozone-platform=wayland
```

(`WAYLAND_DISPLAY=/mnt/slot/wayland/wayland-0`, `XDG_SESSION_TYPE=wayland` and
`PULSE_SERVER=unix:/mnt/slot/pulse/native` are already set there), and the
desktop's own sound server masked, so programs use the host's:

```sh
systemctl --user -M browser@ mask pulseaudio.service pulseaudio.socket \
    pipewire.service pipewire.socket pipewire-pulse.service pipewire-pulse.socket wireplumber.service
```

Brave's own sandbox works unprivileged (it uses user namespaces inside the
container's).

Snags:

- `Can't open /dev/null` (`lxc-attach`, or `bash: /dev/null: Operation not
  permitted`): the basic device lines above are missing; with only the
  render node allowed, every other device is refused.

- Tested: Debian 13 unprivileged (picture, input, Brave). Not tested yet:
  Fedora 45, and sound in an unprivileged desktop (the socket folder is
  0755, the socket 0777, so its uid 2001000 should get through, as uid 1000
  did in the chroot test in `lxc/desktop0/audio.md`).

- The container's rootfs path must be passable (`x`) for its root (host
  uid 2000000): fine under `/srv/lxc` (0755), not under a 0700 directory.
- Logs as root: `journalctl` doesn't take `-M browser@` (`No machine
  'browser@' known`; `systemctl --user -M browser@` works). Instead:
  `su - browser -c 'XDG_RUNTIME_DIR=/run/user/1000 journalctl --user -u desktop-session'`.
- `lxc.net.0.type = none` (share the host's network) doesn't work
  unprivileged (sysfs can't be mounted): give it a veth (above) or `empty`.

### KDE Plasma in a desktop

Plasma runs nested like sway: KWin is a Wayland client of desktop0 (it
picks its Wayland backend itself when `WAYLAND_DISPLAY` is set). It needs
**KWin 6.4 or newer**: Debian 13's KWin 6.3.6 stops passing frames to
desktop0 when nested (the picture freezes, even `watch -n0.1 date`, until
the mouse moves or the workspace is switched), fixed by the nested-backend
rework in later KWin versions. So use Debian **sid** (KWin 6.7 at the time
of writing) or Fedora 45. Tested on the box: Debian sid, no freezes.

The LXC image server has no sid image: create a Debian 13 desktop as above,
then switch it to sid inside (a full upgrade of the container, ~800 MB the
first time; back it up on the host first, e.g. `cp -a
<lxcpath>/desktop1 <lxcpath>/desktop1.trixie` with the container stopped):

```sh
cat > /etc/apt/sources.list.d/debian.sources <<'EOF'
Types: deb
URIs: http://deb.debian.org/debian
Suites: sid
Components: main
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF
rm -f /etc/apt/sources.list            # no trixie entries left
apt update && apt full-upgrade -y
```

No pin in `/etc/apt/preferences.d/` may hold sid back (e.g. `Pin: release
a=unstable` with priority 100): `apt-cache policy kwin-wayland` must show
the sid version as the candidate.

Then Plasma, minimal (no recommends): shell, KWin, a terminal, the
settings app and the sound applet/settings page (`plasma-pa`, which uses
the host's PulseAudio through `PULSE_SERVER`):

```sh
apt install -y --no-install-recommends plasma-desktop plasma-workspace \
    kwin-wayland konsole systemsettings plasma-pa
```

In the desktop's `desktop-session.service`:

```
Environment=XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=KDE
ExecStart=/usr/bin/startplasma-wayland
```

then `systemctl --user -M browser@ daemon-reload` and `systemctl --user
-M browser@ restart desktop-session` (`browser` = the desktop's user).

Battery status (laptop): UPower reads `/sys/class/power_supply` (visible
read-only in the container, enough for reading), powerdevil feeds Plasma's
"Power and Battery" widget (in `plasma-workspace`; it shows up in the system
tray once UPower reports a battery, else Add Widgets):

```sh
apt install -y --no-install-recommends upower powerdevil
upower -e                     # lists e.g. .../battery_BAT0
systemctl --user -M browser@ restart desktop-session
```

The container can only show the level: no suspend, shutdown or brightness
for the host (powerdevil may log errors about that; harmless).

Notes:

- Logs: Plasma starts KWin, the shell and the rest as their own user
  services (`plasma-kwin_wayland`, `plasma-plasmashell`, ...), not in
  `desktop-session`: `journalctl --user -M browser@ --since -10min`.
- Shutdown/restart in Plasma act on the container (its systemd is PID 1):
  shutdown stops the desktop until `/etc/init.d/desktop start` or the
  next boot, restart restarts it, log out restarts the session.
- Right Ctrl toggles KWin's nested-mode pointer grab (see its title bar;
  hardwired in KWin, no setting). Without the grab, KWin hands its cursor
  image to desktop0, which draws it where the real mouse is; with it, KWin
  locks desktop0's pointer and draws its own cursor at its own position.
  Needed when something moves KWin's pointer other than the real mouse,
  e.g. Sunshine: the stream and the clicks are right either way, but only
  with the grab does the cursor on the box's own screen follow. Press it
  again to release. desktop0's Ctrl+Alt+0…6 keep working either way.
- `Ctrl+Alt+T` is Konsole's global shortcut, not the "default terminal"
  setting: change it in System Settings, Keyboard, Shortcuts. It reaches
  KDE whole: desktop0's Ctrl+Alt label bindings pass their keys on
  (`--passthrough`; see "Tagging" below).
- Harmless in the log: the polkit agent can't register (no login
  session), UPower missing, the document portal without FUSE.
- Scrolling: KWin's nested backend passes scroll events on without their
  source, wheel steps or end, so wheel scrolling is far too fast in Brave
  and Alacritty, and Brave's two-finger swipe back doesn't work (pinch and
  three-finger swipes do). A patch for KWin: [`lxc/patches/kwin/`](../patches/kwin/).
  Until then, per program: `scrolling.multiplier = 1` in Alacritty's config.
- Sunshine: KWin has neither wlroots screencopy nor the wlroots virtual
  input protocols, so `capture = wlr` and the libvirtualhid patch don't
  work under Plasma. Options (not tested yet): `capture = kwin` (PipeWire
  running in the session, and a `.desktop` file for Sunshine's binary with
  `X-KDE-Wayland-Interfaces=zkde_screencast_unstable_v1,org_kde_kwin_fake_input`,
  KWin only grants those protocols to programs listed so), or `capture =
  portal` with `xdg-desktop-portal-kde`.

## Tagging: security-context-v1 and sec_ctx_wl

`sec_ctx_wl` (in desktop0, connected to sway's main, untagged socket) creates
a listening socket and hands it to sway with tags (engine
`lxc.untrusted`, app id `desktopN`, instance id a fresh random UUID
(v4) for every socket created; sway's rules match desktops by app id). sway accepts
connections on it itself and tags every client that comes through it; the
client can't change the tag (unlike its app id or title) and can't create
tagged sockets of its own.

```
sec_ctx_wl -e ENGINE -a APP_ID -i INSTANCE_ID SOCKET_PATH
```

Prints `ready` once the socket accepts connections; stays running; on
SIGTERM/SIGINT or when sway exits, removes the socket (sway then refuses
new clients there; connected ones keep working). Replaces a stale socket,
refuses other files, fails when run from a tagged client.

`way-secure` 0.2.0 (Alpine edge/testing) does the same job but sends the
commit and disconnects without waiting for the compositor; wlroots then
usually destroys the context and the socket refuses connections (1 of 20
in testing). `sec_ctx_wl` waits for the compositor after committing (20/20).

### What tagged clients can't do

Hidden from tagged sockets by sway 1.11 (50 globals on the main socket,
31 on a tagged one):

| Protocol | Would let a client |
|---|---|
| `zwlr_screencopy_manager_v1`, `ext_image_copy_capture_manager_v1`, `zwlr_export_dmabuf_manager_v1` | capture the screen |
| `zwp_virtual_keyboard_manager_v1`, `zwlr_virtual_pointer_manager_v1` | inject input into other windows |
| `zwlr_data_control_manager_v1`, `ext_data_control_manager_v1` | read/set the clipboard silently |
| `zwlr_layer_shell_v1` | draw panels/overlays outside its window |
| `zwp_keyboard_shortcuts_inhibit_manager_v1` | block the compositor's key bindings |
| `ext_session_lock_manager_v1` | take over the screen as a lock screen |
| `zwlr_foreign_toplevel_manager_v1`, `ext_foreign_toplevel_list_v1` | see/control other windows |
| `zwp_input_method_manager_v2`, `ext_transient_seat_manager_v1` | act as input method / create seats |
| `zwlr_gamma_control_manager_v1`, `zwlr_output_manager_v1`, `zwlr_output_power_manager_v1`, `zxdg_output_manager_v1` | change or query outputs |
| `wp_security_context_manager_v1` | create tagged sockets |

Still available: normal window, input and (focused-window) clipboard
protocols, and `xdg_activation_v1`, hence `focus_on_window_activation
urgent`. sway ≥ 1.11 provides the `sandbox_engine`, `sandbox_app_id`,
`sandbox_instance_id` criteria, `%sandbox_*` in `title_format` and the same
fields in `get_tree`; 1.9 and 1.10 don't.

### Against spoofing

- Each desktop is `assign`ed to its own workspace, fullscreen, never
  focused on its own (`no_focus`, `focus_on_window_activation urgent`).
- Every tagged window's title bar starts with its desktop
  (`title_format "[%sandbox_app_id] %title"`, `border normal`), which the
  client can't change: it only sets `%title`. A desktop window titled
  `[desktop1] OpenWrt Login Shell` shows as
  `[desktop2] [desktop1] OpenWrt Login Shell`. Title bars show when a
  desktop's windows aren't fullscreen (side by side). (Before: a
  `desktopN` mark, which sway keeps on one window only, and which wasn't
  visible with `default_border none`.)
- Only trusted (untagged) windows can be on `SYSTEM`. A tagged window that
  appears there anyway (it shouldn't: `assign` always sends desktops'
  windows to their own workspace) is moved to the scratchpad, hidden, and
  never keeps the login mark (`unmark system-login-shell`). Not `kill`: that
  only asks the client to close, which it can ignore.
- A tagged window whose sandbox app id isn't `desktop1` … `desktop6`
  matches no `assign` and would open on whatever workspace is focused
  (another desktop's, or SYSTEM): it goes to the scratchpad too
  (`sandbox_app_id="^(?!desktop[1-6]$)"`, a PCRE2 "not").
- **sway is patched** (`lxc/desktop0/sway/sway-sandboxed-placement.patch`, built
  by `build-rootfs.sh`): sway's `assign`/`for_window` rules only run when a
  window appears (and on title, app id or mark changes), and stock sway lets
  any client request fullscreen *on a named output*, which moved the window
  to that output's workspace: a desktop could move its window onto SYSTEM
  (or another desktop's workspace) after appearing, or open on another
  desktop's workspace past the `assign` rules. For tagged clients the patch
  ignores the output named in fullscreen requests: they can turn fullscreen
  on and off, but only on the window's own workspace (two windows of one
  desktop can sit side by side), and their popups stay
  inside their own window. Found by testing; also still in upstream master
  (2026-11).
- The desktop label is the window's title bar, drawn by sway itself over
  the fullscreen desktop (`title_overlay`, `sway-title-overlay.patch`):
  desktops can't draw over it, hide it or trigger it (no sway IPC). Its
  text is set by sway: a desktop's starts with `[desktopN]` from its
  socket's tag (only the rest is the window's own title), and only the real
  login window (the one with the mark) is titled `SYSTEM`. The switch and
  the label are one transaction, so no frame shows one workspace with
  another's label. While the label is hidden a desktop can draw a
  look-alike in the same place: what is on screen right after a switch or
  Ctrl+Alt is the real one.
- **Ctrl+Alt alone:** its four bindings fire on press and use
  `--passthrough` (`sway-bind-passthrough.patch`): the label shows at once
  and the desktop still gets both keys. Without it sway would keep the
  second key of the two (Alt after Ctrl, or Ctrl after Alt); nested KWin
  (KDE) builds its modifiers from key events only (its Wayland backend has
  no handler for `wl_keyboard.modifiers`, KWin 6.5.6), so there Ctrl+Alt+T
  would arrive as Ctrl+T. The desktop switches (Ctrl+Alt+0…6) don't pass
  their digit on.
- A fullscreen desktop can draw a fake login screen: Ctrl+Alt+0 always
  switches to the real one (`bindsym --inhibited`, and tagged clients can't
  inhibit shortcuts). Press it before typing the root password.
- Ctrl+Alt+0 focuses the login window by its mark (`system-login-shell`, set by
  sway when it appears on SYSTEM; clients can't set marks), not "whatever is
  on SYSTEM".
- Dragging something from a desktop onto the root terminal, or middle-click
  pasting a desktop's selection there, still pastes it: ordinary clipboard
  behaviour, don't do that in the root shell.

## Tested

In a chroot on x86_64 (headless sway, pixman; no LXC, GPU or real input):

| Test | Result |
|---|---|
| `build-rootfs.sh` | Alpine 3.23.8, sway 1.11, sec_ctx_wl built; no build-only CA or resolv.conf left |
| Built-in config | loads without errors; 7 `--inhibited` Ctrl+Alt bindings |
| Slot sockets | 6 sockets, owned by `display`, mode `srwxrwxrwx`, all accept connections |
| `slot-socket` | killed `sec_ctx_wl` restarted within 2 s; all of them end when sway exits |
| Tagged window via `desktop2` | on workspace `desktop2`, fullscreen, mark `desktop2`, not focused (marks since replaced by the title label, tested below) |
| `login-shell`, run through sway's `exec` like the key binding | from `desktop1`: opens on `SYSTEM` (untagged); pressed again, or after Ctrl+Alt+1: focuses the same window, no duplicate; connected to a stand-in login bridge |
| Ctrl+Alt+0 pressed 2× and 3× quickly | one login (previous version: two) |
| Login terminal size: `login-shell`'s foot command, a stand-in host side (socat `EXEC`, `pty`, like `login_sock`) sourcing `resize.sh` 1 s after connecting (as after the password), Alpine's BusyBox `resize` | 1920×1080: 0×0 → 54×213; 800×600: 0×0 → 30×88 (foot's grid: 9×20 px cells); no stray output. Run at once instead, it gets foot's opening size (25×77) |
| Login window appears after switching to `desktop1` | still opens on `SYSTEM` (without the assign: on `desktop1`) |
| Tagged window (via `desktop2`) with app id `system-login-shell` | stays on `desktop2`; not taken for the login (Ctrl+Alt+0 twice with it open: one real login on `SYSTEM`) |
| sec_ctx_wl (20 fresh sockets) | 20/20 work (way-secure 0.2.0: 1/20) |
| sec_ctx_wl stopped / sway exits | socket removed, new clients refused, existing window keeps running / sec_ctx_wl exits |
| `image.sh -F files -F files-desktop -F <desktop0> -r 1024`, as a non-root user (official 25.12.6 ImageBuilder) | builds; squashfs-combined-efi 105 MB; desktop0 at `/usr/share/desktop0/rootfs`, host files in place, all root-owned with permissions kept |

Under LXC 5.0 on x86_64 (Ubuntu host; headless sway, no GPU; cgroup
device rules left out, the host has no cgroup2 device controller):
desktop0 starts with the per-folder mounts and creates all slot sockets;
the host's `/run/display` is 0700 and a non-root host user can't list it
or connect to a slot or the login socket; through a desktop-style mount of
one slot, an unrelated uid connects (31 globals, none for capture, input
injection or security contexts) but can't create files there; desktop0's
`display` reaches every slot and `login/`, and gets the host's `login:`
prompt; still after the login bridge is restarted (new socket).

The same, with the host side and desktop0 started under umask 077 (as
LuCI's Start button does: rpcd sets 077): sway starts, all 6 slot sockets,
`/run/user` 755, `/run/display` (desktop0's mount point) 755, the
Ctrl+Alt+0 login reachable, a desktop connects through its slot, the host's
`/run/display` still closed to non-root users; `udev-seat.sh`'s database
(fake keyboard) is 755/644 and readable by `display`. Before these fixes,
077 made `/run/user` root only and sway couldn't create its socket (seen
on the box).

Crash recovery (sway killed with SIGSEGV, under LXC): before, the old
session's `slot-socket` and `sec_ctx_wl` survived and attached to the new sway
too (14 and 12 processes instead of 7 and 6); now one set again, 6/6 slot
sockets, stable. seatd killed and then sway crashing: seatd restarted
before the next sway. After the crashes the Ctrl+Alt+0 login and a desktop
through its slot work, and the runtime folder holds only the current sway's
files.

With `lxc.cap.keep` (5 capabilities, later 4), `display` as uid 65000 and
`xwayland disable`, built from scratch by `build-rootfs.sh`: sway starts
(after stripping its file capability, which made `exec` fail), 6/6 slot
sockets owned by 65000; root in desktop0 can't mount; a desktop's uid 1000
can connect through its slot but not create or delete files in the slot
folder; the login bridge serves one login at a time (a second connection
gets no prompt until the first closes); crash recovery works with these
capabilities.

DRM master without `sys_admin`, in a QEMU VM (Alpine's linux-virt 6.18,
standard VGA with the `bochs` DRM driver, desktop0's root filesystem,
`display-init` started with only the 5, and again with the final 4
capabilities): the kernel's client
list (`/sys/kernel/debug/dri/0/clients`) shows seatd and sway as master;
after sway is killed with SIGSEGV, the new sway is master again (new file
handles). The box runs 6.12; the master rules involved are the same since
5.8.

Without `dac_override` (4 capabilities, under LXC, started under umask
077): root in desktop0 can't look into `display`'s runtime folder; leftovers
planted there (file, hidden file, subfolder) are gone after a crash, the
folder is 700/65000 with only the new sway's files; 6/6 slot sockets, the
Ctrl+Alt+0 login works.

Window placement by tagged clients (LXC, a test client through a desktop's
slot socket; Alpine's sway vs the patched one built by `build-rootfs.sh`):

| Case | Alpine's sway | patched |
|---|---|---|
| fullscreen request on the output after appearing, user on SYSTEM | window on SYSTEM | stays on its workspace |
| same request while appearing, user on desktop1 | opens on desktop1 | on its own workspace |
| leaving fullscreen by itself | leaves | stays fullscreen (since changed: allowed, below) |
| popup 300 px left of its window (two tiled windows) | x = -300 | x = 0 (inside) |
| Ctrl+Alt+0 with a desktop's window put on SYSTEM by other means | genuine login focused (mark) | same |

A tagged window appearing on SYSTEM (same build, the real config; a socket
tagged `desktop9`, which no `assign` covers; a real login window first,
then a tagged one with the same app id `system-login-shell`; the test client
ignores close requests):

| | before (`kill`) | now (scratchpad + `unmark`) |
|---|---|---|
| tagged window | stays on SYSTEM, running | in the scratchpad, running |
| login mark | taken by the tagged window | on no window |
| focusing by the mark (Ctrl+Alt+0) | lands on the tagged window | finds none: `login-shell` opens a fresh real login |
| real login only | — | mark on it, focus lands on it |

A window tagged `desktop9` (no such desktop), same build and config: in the
scratchpad whether the user is on desktop2's workspace, on SYSTEM or on an
empty desktop3, the focused workspace unchanged; desktop2's own window stays
on desktop2.

Title label (same build and setup): two desktop2 windows out of
fullscreen, side by side, title bars `[desktop2] Browser` and, for a
window titled `[desktop1] OpenWrt Login Shell`,
`[desktop2] [desktop1] OpenWrt Login Shell` (screenshot); no marks on
either.

Since then the patch allows fullscreen on and off on the window's own
workspace. Tested with that build (sway 1.11 compiled with the patch in an
Alpine 3.23 chroot, headless; a test client through a `sec_ctx_wl` socket for
desktop2, the user on SYSTEM throughout):

| Case | Result |
|---|---|
| appears | desktop2, fullscreen (config) |
| asks fullscreen naming the output | stays on desktop2 |
| asks to leave fullscreen | desktop2, not fullscreen |
| leaves, then asks fullscreen naming the output | desktop2, fullscreen |
| asks fullscreen + output before appearing | desktop2, fullscreen |
| focused workspace at the end | SYSTEM (never switched) |

Also with the patched build: started under umask 077, 6/6 slot sockets,
crash recovery as before; patched sway builds without warnings.

Real-time priority for sway (`sys_nice` kept, Alpine's file capability left
on sway; LXC, fresh build): sway starts and holds `cap_sys_nice`. On the
test host (cgroup v1 with RT group scheduling) the container's cgroup has a
real-time budget of 0, so sway's request was refused silently (its main
thread normal). With a budget given to the container for the test, sway's
main thread runs SCHED_RR; what it starts (`slot-socket`, `sec_ctx_wl`) runs
normally. On the box it depends on the kernel's RT group scheduling and
cgroup setup; nothing breaks either way. (Later replaced by
`lxc.prlimit.rtprio`, then dropped: with full pre-emption, real-time sway
took the CPU from the programs making the frames; see desktop0's config.)

On the box (OpenWrt 25.12.6, LXC, real GPU and input): desktop0 runs from
`/rom`, keys and mouse work, Ctrl+Alt+0 gives the host's `/bin/login`;
desktop1 (Debian trixie, no seatd, socket at `/mnt/wayland`) shows its
nested sway on Ctrl+Alt+1. Found there: `sec_ctx_wl` not on PATH (LXC starts
init with busybox's default PATH, without `/usr/local/bin`; fixed in
`display-init`) and systemd hiding a bind mount under `/run` (hence
`/mnt/wayland`).

desktop0 with Mesa 25.2.7 built without LLVM (`build-rootfs.sh` 4c:
radeonsi, iris, crocus, softpipe; libgallium needs no libLLVM, desktop0
120 MiB instead of 295, ~49 MiB in the erofs instead of ~123), on the box:
sway and the desktops work on AMD (radeonsi) and Intel (iris).

Unprivileged desktop, with the real `/etc/init.d/desktop` (sourced as
rc.common does, umask 077; login_sock stubbed) under LXC 5.0.3 here:
desktop0 (headless), desktop2 unprivileged (Debian 13, cage + Brave 158,
root = host 200000, the range before desktop*N* = *N* × 1000000) and desktop3
privileged, side by side:

| Test | Result |
|---|---|
| `start` | all three running; `/run/lxc-slots/desktop2` owner 200000, 0700, slot mounted; nothing for desktop3 |
| Brave in desktop2 | runs as `browser` (host uid 201000), window on workspace `desktop2`, tagged `desktop2` |
| desktop3 (privileged) | socket at `/mnt/wayland` as before; no `/run/lxc-slots` in its mounts |
| Host user `nobody` | `/run/lxc-slots/desktop2/slot`: Permission denied |
| `start` again | no second mount |
| `stop`, then `start` | mount and folder removed; then set up again, Brave's window back on `desktop2` |

Not tested: the cgroup device rules in detail, the GPU in a desktop
(`renderD128` permissions), other distributions as desktops.

Desktop label (`sway-title-overlay.patch`, `sway-bind-passthrough.patch`,
the built-in config's key bindings and title rules), in a chroot on x86_64
(headless sway, pixman, 1920×1080; sway built from the 1.11 source with the
three patches in order, `build-rootfs.sh`'s meson options; desktops are foot
windows through `slot-socket`'s `sec_ctx_wl` sockets, the login a stand-in bridge;
keys from a virtual keyboard with the `us` keymap, real keycodes and modifier
state):

| Test | Result |
|---|---|
| The three patches, in order | apply; sway builds without warnings |
| Built-in config | loads without errors |
| A desktop's window opens | `[desktop1] …` over it, gone 5 s later; the window fullscreen, 1920×1080 |
| Ctrl+Alt+2 | on desktop2 with `[desktop2] …` at 0.3 s; gone by 3.5 s; the window stays fullscreen, 1920×1080 |
| Ctrl+Alt+0, no login open | the login opens on SYSTEM, marked, with a normal title bar `SYSTEM` (not fullscreen, 1920×1049) |
| Ctrl+Alt+0 again, from desktop2 | `SYSTEM` at 0.3 s, still there at 5.8 s; Ctrl+Alt changes nothing |
| Ctrl+Alt tapped (Ctrl then Alt, and Alt then Ctrl) | shown at 0.3 s and 2.5 s, gone at 3.5 s |
| Ctrl+Alt held 2 s | shown all the time held, gone 3.5 s after release |
| Ctrl alone | no label |
| Ctrl+Alt held, 2 then 0 within 30 ms, 10 times | on SYSTEM with `SYSTEM` 10/10 |
| SYSTEM, then Ctrl+Alt+2 | `[desktop2] …` |
| `title_overlay` 5, 0.5, 0, 3600 / 3601, -1, `nan`, `inf`, `5x`, `""`, two arguments | accepted / refused with an error; 0 hides it at once |
| `title_overlay` on an empty workspace | "Only windows can have a title overlay" |
| Click at y = 10 while the label is up (a virtual pointer, `wev` as the desktop) | the window gets the click and the pointer stays in it (before: the pointer left it, the click went to the title bar) |
| SYSTEM's title bar, with the mark on the right | `SYSTEM` centred at x 959 of 1920 (was 854); a title too long for the middle moves left, clear of the mark |

Ctrl+Alt bindings and key passing (`--passthrough`), same setup with `wev`
as the focused app (the bindings' command then `nop`; it doesn't affect
which keys pass):

| Test | Result |
|---|---|
| `--release` bindings instead (not used) | every key reaches the app (`wev`: 4/4 for Ctrl+Alt, 6/6 for Ctrl+Alt+T); binding on release |
| Press bindings without `--passthrough` (not used) | binding on press; the app gets Ctrl's key events and the Ctrl+Alt modifier state, but not Alt's key events |
| Press bindings with `--passthrough` (used) | binding on press; the app gets every press and release: Ctrl then Alt, Alt then Ctrl, right Ctrl and Alt, Ctrl+Alt+T (Ctrl, Alt, T); Ctrl alone: no binding |
| Ctrl+Alt, either side, either order (8 combinations) | binding on press in all 8 (`us` layout) |
| Ctrl+Alt+2 with `--passthrough` on the Ctrl+Alt bindings | switches; the app gets Ctrl and Alt, not the 2 |

Not tested: a real keyboard and screen, nested KWin (Ctrl+Alt+T expected
to arrive whole: KWin gets every key event), direct scanout (the headless
backend has none; while the label shows, sway draws the frame itself), the
whole `build-rootfs.sh` with the three patches (the patch chain built on
its own, from the same source).

## Open points

- **Socket permissions:** slot sockets are mode 0777 (desktops' users have
  any uid); the folders are the gate. The host's `/run/desktop` is root
  only (0700), so non-root host users reach no slot and no login socket;
  desktop0 gets each slot folder and `login/` mounted on its own, a desktop
  only its own slot. The login socket has its own folder because socat
  recreates it on restart (a mount of the socket file would keep the old
  one).
- **X11 apps:** X11 has no isolation between clients; run Xwayland per
  desktop inside that desktop (e.g. `xwayland-satellite`), which then
  connects through the tagged socket.
- **Unprivileged containers:** desktops: above ("Unprivileged desktop");
  desktop0 and the render node's ownership: `ideas.md`.
- **Audio:** not part of desktop0; desktops keep their own (PulseAudio with
  `/dev/snd`) for now. Plan: `lxc/desktop0/audio.md`.
