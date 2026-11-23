# Design: one trusted compositor, containers as clients

Status: design, not deployed. The **tagging** part (security-context sockets,
protocol filtering, sway tag rules) was tested with sway 1.11 (Alpine 3.23,
headless, in a chroot): see "Tested" below. The rest (LXC wiring, nested
desktops, GPU/input passthrough) is still untested.

## Goal

One compositor that is trusted owns the screen and all input. Other
containers only show windows through it. A compromised app container must
not be able to read the keyboard, capture the screen, inject input or
spoof another container's window (or the system's own screens).

Today the GUI container (`jellyfin`) gets `/dev/dri`, `/dev/input` and
seatd itself, so its root can do all of that.

## Layout

```
            ┌──────────── display container (trusted, minimal) ─────────────┐
GPU card0 ──┤  seatd + sway 1.11+          no browser, no apps, nothing else │
/dev/input ─┤  owns the screen and input   secctx: one tagged socket each   │
            └──────────┬──────────────────────────────┬─────────────────────┘
                       │ /run/display/desktop1/       │ /run/display/desktop2/
            ┌──────────┴──────────┐        ┌──────────┴──────────┐
            │ desktop1 (untrusted)│        │ desktop2 (untrusted)│
            │ e.g. jellyfin today │        │                     │
            │ renderD128 (opt.)   │        │ renderD128 (opt.)   │
            └─────────────────────┘        └─────────────────────┘
```

Keys (handled only by the trusted compositor): Ctrl+Alt+0 = `SYSTEM`
workspace (emergency shell, planned), Ctrl+Alt+1/2 = desktop 1/2.

## 1. The trusted compositor: a dedicated display container

- OpenWrt doesn't package sway/wlroots/Mesa, so running the compositor on the
  host would mean packaging a whole graphics stack. A small Alpine container
  running only seatd + sway is close to that: trusted because nothing in it
  talks to the network or runs apps.
- It is the only container with `/dev/dri/card0` and the built-in
  `/dev/input` nodes. seatd with `SEATD_VTBOUND=0`, no VT devices.
- **sway 1.11 or newer** is required for the tag rules: Alpine **3.23**
  (3.22 ships sway 1.10.1, which lacks them).
- Host side stays as is: `vtguard` holds tty1, `udev-seat.sh` (in the display
  container) tags the built-in devices, `/etc/init.d/desktop` starts the
  display container first.

## 2. App containers: only a Wayland socket

- The display container creates one tagged socket per app container in a
  host directory bind-mounted into both, e.g. `/run/display/desktop1/`.
  The app container uses `WAYLAND_DISPLAY=/run/display/desktop1/wayland-0`.
- App containers get no `card0`, no `/dev/input`, no seatd, no VT devices,
  and never the display container's main socket or sway's IPC socket.
- GPU acceleration is optional per container: pass `/dev/dri/renderD128`.
  A render node runs GPU work for its own process; it can't drive the
  display or read other clients' buffers. Without it apps render in
  software (wl_shm): fine for many apps, poor for video.
- A desktop container can run its own compositor nested (sway/labwc start as
  a Wayland client when `WAYLAND_DISPLAY` is set; KDE's KWin has a nested
  mode; GNOME's nested mode is the least reliable): its whole desktop is one
  tagged window in the outer compositor.

## 3. Tagging: security-context-v1 and `secctx`

A trusted tool in the display container, connected to sway's main
(untagged) socket, creates each container's socket and attaches tags
(sandbox engine, app id, instance id). sway accepts connections on that
socket itself and tags every client that comes through it. The client can't
change the tag (unlike its app id or title), and can't create further
tagged sockets.

**Tool: `secctx`** (`lxc/display/secctx.c`, build with the `Makefile` there):

```
secctx -e org.superwrt.lxc -a desktop1 -i desktop1 /run/display/desktop1/wayland-0
```

- Uses `WAYLAND_DISPLAY` to reach the compositor; prints `ready` once the
  socket accepts connections.
- Stays running and connected. While it runs, sway accepts new clients on
  the socket. On SIGTERM/SIGINT, or when sway exits, it exits and removes the
  socket; sway then refuses new clients there (clients already connected
  keep working).
- Replaces a stale socket at the path; refuses if the path is another kind
  of file.
- Fails if started from a tagged client (no nested contexts).
- Engine id: a reverse domain name (e.g. `org.superwrt.lxc`).

**Why not `way-secure`:** `way-secure` 0.2.0 (Alpine edge/testing) sends the
commit and disconnects without waiting for the compositor. wlroots destroys
an uncommitted security context when its creator disconnects, and usually
sees the hang-up first: in testing it produced a working socket in 1 of 20
runs (the socket file exists but refuses connections). `secctx` waits for
the compositor (a roundtrip) after committing: 20 of 20.

### What tagged clients can't do

Hidden from tagged sockets by sway 1.11 (tested: 50 globals on the main
socket, 31 on a tagged one):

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

Still available to tagged clients: normal window, input, clipboard
(focused-window) and `xdg_activation_v1` ("bring me to the front"
requests; see `focus_on_window_activation` below).

### sway rules on the tag (sway 1.11+)

Criteria `sandbox_engine`, `sandbox_app_id`, `sandbox_instance_id` (regex
allowed); `%sandbox_engine`, `%sandbox_app_id`, `%sandbox_instance_id` in
`title_format`; the same fields in `swaymsg -t get_tree`. In sway 1.9/1.10
these don't exist (config error / no IPC fields).

## 4. Against screen spoofing

- Show each window's origin: `mark --add <name>` (shown with `show_marks`,
  set by the compositor, not editable by the client) and a `title_format`
  prefix. sway's border colours are global, not per window.
- Keep untrusted windows on their own workspace (`assign`) and out of focus
  (`no_focus`, `focus_on_window_activation urgent`).
- Fullscreen can draw a fake login screen inside the window: the secure
  attention key is the defence. `bindsym --inhibited` bindings (Ctrl+Alt+0)
  always work, and tagged clients can't request shortcut inhibition anyway.
  Press Ctrl+Alt+0 before typing a root password.

## 5. Setup (untested beyond the tagging)

### Host

Socket directories, before the containers start (e.g. in the `desktop`
init script):

```sh
mkdir -p /run/display/desktop1 /run/display/desktop2
```

Display container (`lxc-create -n display -t download -- -d alpine -r 3.23 -a amd64`),
config additions: GPU, input, the whole `/run/display`, no `/dev/tty*`:

```
lxc.cgroup2.devices.allow = c 226:* rwm
lxc.mount.entry = /dev/dri dev/dri none bind,optional,create=dir
lxc.cgroup2.devices.allow = c 13:* rwm
lxc.mount.entry = /dev/input dev/input none bind,optional,create=dir
lxc.mount.entry = /run/display run/display none bind,create=dir
```

Desktop container (`jellyfin` → `desktop1`): remove `/dev/input`,
`c 13:*`, `card0`, `/dev/tty*`; keep the render node if wanted; add only its
socket directory:

```
lxc.cgroup2.devices.allow = c 226:128 rwm
lxc.mount.entry = /dev/dri/renderD128 dev/dri/renderD128 none bind,optional,create=file
lxc.mount.entry = /run/display/desktop1 run/display/desktop1 none bind,create=dir
```

Start order: `display`, wait for `/run/display/desktop1/wayland-0`, then
`desktop1`, `desktop2`.

### Inside `display`

```sh
apk add sway seatd foot mesa-dri-gallium libinput font-dejavu
apk add build-base wayland-dev wayland-protocols   # to build secctx
make -C /path/to/lxc/display install                # /usr/local/bin/secctx
adduser -D display && addgroup display seat
echo 'export SEATD_VTBOUND=0' >> /etc/conf.d/seatd
rc-update add seatd && rc-service seatd start
```

Copy `lxc/udev-seat.sh` to `/usr/local/bin/`. Start sway at boot, e.g.
`/etc/local.d/sway.start` (`rc-update add local`):

```sh
#!/bin/sh
/usr/local/bin/udev-seat.sh
install -d -o display -g display -m 700 /run/user/1000
su - display -c 'XDG_RUNTIME_DIR=/run/user/1000 LIBSEAT_BACKEND=seatd sway >/tmp/sway.log 2>&1' &
```

`~display/.config/sway/config`:

```
# Trusted keys: always work, desktops can't block them
bindsym --inhibited Ctrl+Alt+0 workspace SYSTEM
bindsym --inhibited Ctrl+Alt+1 workspace desktop1
bindsym --inhibited Ctrl+Alt+2 workspace desktop2

# One tagged socket per desktop container
exec secctx -e org.superwrt.lxc -a desktop1 -i desktop1 /run/display/desktop1/wayland-0
exec secctx -e org.superwrt.lxc -a desktop2 -i desktop2 /run/display/desktop2/wayland-0

# Each desktop: own workspace, fullscreen, labelled, never steals focus
show_marks yes
assign     [sandbox_instance_id="desktop1"] workspace desktop1
assign     [sandbox_instance_id="desktop2"] workspace desktop2
for_window [sandbox_instance_id="desktop1"] fullscreen enable, mark --add desktop1
for_window [sandbox_instance_id="desktop2"] fullscreen enable, mark --add desktop2
for_window [sandbox_engine="org.superwrt.lxc"] title_format "[%sandbox_instance_id] %title"
no_focus   [sandbox_engine="org.superwrt.lxc"]
focus_on_window_activation urgent

workspace desktop1
```

Socket permissions (untested): the desktop's user must be able to connect,
i.e. write to the socket file. secctx creates it with the default umask;
since each directory is only mounted into its own container, starting
secctx with `umask 0` (e.g. `exec sh -c 'umask 0; exec secctx ...'`) is the
simplest way. With unprivileged containers the UID/GID maps matter
(`ideas.md`).

### Inside a desktop container

No seatd, no devices besides the optional render node:

```sh
su - browser -c 'WAYLAND_DISPLAY=/run/display/desktop1/wayland-0 sway'
```

Start with nested sway; try KDE/GNOME after that works.

### Check

In `display`, tagged windows show their tag:

```sh
swaymsg -t get_tree | grep -E 'sandbox_(engine|instance_id)'
```

In a desktop container, the privileged protocols must be missing
(`wayland-info` from `wayland-utils`):

```sh
WAYLAND_DISPLAY=/run/display/desktop1/wayland-0 wayland-info | grep -iE 'screencopy|virtual_keyboard|data_control|layer_shell|security_context'
```

prints nothing.

## Tested

sway 1.11, Alpine 3.23.8, headless backend (`WLR_BACKENDS=headless`,
pixman), chroot; `secctx` built from `lxc/display`:

| Test | Result |
|---|---|
| 20 fresh tagged sockets, each must accept a client | 20/20 (way-secure 0.2.0: 1/20) |
| Globals on main vs tagged socket | 50 vs 31; the list above is hidden |
| Tagged window: `assign`, `mark`, `no_focus`, `get_tree` fields | on workspace `desktop1`, mark `desktop1`, not focused, `sandbox_*` set |
| Untagged window | own workspace, focused, `sandbox_*` null |
| `title_format` with `%sandbox_instance_id` | accepted (no config error); rendering not checked headless |
| secctx stopped | socket removed, new clients refused, existing tagged window keeps running |
| Stale socket at path / regular file at path | replaced / refused, file untouched |
| secctx run from a tagged client | refused (no security-context manager) |
| sway exits | secctx exits and removes its socket |

Not tested: real GPU/input, LXC bind mounts, socket permissions across
containers, nested desktops, unprivileged containers.

## Open points

- **X11 apps:** X11 has no isolation between clients. Avoid them, or run
  Xwayland per app container inside that container (e.g.
  `xwayland-satellite`); it then connects through the tagged socket.
- **Audio:** a separate PipeWire/PulseAudio socket per container, same idea;
  playback-only device nodes, no microphone.
- **Emergency shell (Ctrl+Alt+0):** terminal on workspace `SYSTEM` (only
  trusted windows can open there) connected to the host's `/bin/login`.
- **Supervise `secctx`** with sway: if it dies, the desktop can't reconnect.

## Steps

1. Display container: Alpine 3.23 + seatd + sway 1.11 + secctx; move
   GPU/input passthrough and `udev-seat.sh` there from `jellyfin`.
2. Tagged socket directory into `jellyfin` (→ `desktop1`); run its session
   as a client of the display container.
3. Check protocol filtering and tags (see "Check").
4. Workspace keys, labels, fullscreen policy, secure attention key,
   emergency shell.
5. Later: unprivileged containers (`ideas.md`), render nodes only where
   needed.
