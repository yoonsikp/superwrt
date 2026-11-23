# Design: one trusted compositor, containers as clients

Not implemented. A design sketch; compositor and protocol details are from
memory of sway/wlroots and Wayland and need checking against the versions
used.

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
GPU card0 ──┤  seatd + sway (or labwc)     no browser, no apps, nothing else │
/dev/input ─┤  owns the screen and input   one Wayland socket per container  │
            └──────────┬──────────────────────────────┬─────────────────────┘
                       │ /run/display/jellyfin/       │ /run/display/work/
            ┌──────────┴──────────┐        ┌──────────┴──────────┐
            │ app container       │        │ app container       │
            │ browser, jellyfin   │        │ other apps          │
            │ renderD128 (opt.)   │        │ renderD128 (opt.)   │
            └─────────────────────┘        └─────────────────────┘
```

## 1. The trusted compositor: a dedicated display container

- OpenWrt doesn't package sway/wlroots/Mesa, so running the compositor on the
  host would mean packaging a whole graphics stack. A small Alpine container
  running only seatd + sway is close to that: trusted because nothing in it
  talks to the network or runs apps.
- It is the only container with `/dev/dri/card0` and the built-in
  `/dev/input` nodes. seatd with `SEATD_VTBOUND=0`, no VT devices.
- Host side stays as is: `vtguard` holds tty1, `udev-seat.sh` (in the display
  container) tags the built-in devices, `/etc/init.d/desktop` starts the
  display container instead of `jellyfin`.

## 2. App containers: only a Wayland socket

- The display container creates one socket per app container in a host
  directory bind-mounted into both, e.g. `/run/display/jellyfin/` mounted into
  the display container and into `jellyfin` (as its `XDG_RUNTIME_DIR` /
  `WAYLAND_DISPLAY`).
- App containers get no `card0`, no `/dev/input`, no seatd, no VT devices.
- GPU acceleration is optional per container: pass `/dev/dri/renderD128`.
  A render node runs GPU work for its own process; it can't drive the
  display or read other clients' buffers. Without it apps render in
  software (wl_shm): fine for many apps, poor for video.

## 3. Who is who, and what clients may do

Plain Wayland already isolates clients (no reading other windows, keys only
to the focused window). Some extension protocols break that and must be
withheld from app containers:

| Protocol | Lets a client | Untrusted? |
|---|---|---|
| screencopy / screen capture | read the whole screen | no |
| virtual keyboard / pointer | inject input into other windows | no |
| data-control | read/set the clipboard silently | no |
| layer-shell | draw panels/overlays outside its window (fake bars/prompts) | no |
| keyboard-shortcuts-inhibit | block the compositor's own key bindings | no |

The **security-context-v1** protocol is meant for this: a trusted tool in
the display container (e.g. `way-secure`) creates each container's socket
and tags it (sandbox engine / app id / instance, e.g. "jellyfin"). The
compositor then knows which container every window belongs to and can deny
the privileged protocols to those clients. Recent sway supports it and has
config criteria for the tags (check: believed 1.9/1.10+).

## 4. Against screen spoofing

- Show each window's origin: title format or border colour per container,
  from the security-context tag. A window can't pose as another container's.
- Fullscreen can draw a fake login screen inside the window: disallow
  fullscreen for untrusted containers, or keep a small trusted indicator.
- Secure attention key: a compositor binding that works even when a client
  tries to block it (`bindsym --inhibited`; shortcuts-inhibit denied anyway)
  and always shows the compositor's own lock screen / home view.

## 5. Open points

- **X11 apps:** X11 has no isolation between clients. Avoid them, or run
  Xwayland per app container inside that container (e.g.
  `xwayland-satellite`).
- **Audio:** a separate PipeWire/PulseAudio socket per container, same idea.
- **Start order:** display container first (creates the sockets), then app
  containers.
- **Socket permissions:** the app container's user must be able to connect.
  Easy with privileged containers; with unprivileged ones the UID/GID maps
  have to line up (see `ideas.md`).
- **Session switching:** not needed; switching between apps/containers is
  workspaces in the one compositor.

## Steps

1. Display container: Alpine + seatd + sway; move GPU/input passthrough and
   `udev-seat.sh` there from `jellyfin`.
2. Bind-mount a socket directory into `jellyfin`; run the browser there as a
   client of the display container.
3. security-context sockets tagged per container; deny the privileged
   protocols to them.
4. Origin labels, fullscreen policy, secure attention key binding.
5. Later: unprivileged containers (`ideas.md`), render nodes only where
   needed.
