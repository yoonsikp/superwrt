# desktop0

The compositor container. What the host passes to it when it starts
(`/etc/init.d/desktop` and `/usr/share/lxc-system/desktop0/config`).

## Environment variables

- `UDEV_SEAT_ALL` — 1 if `all_input=1`: use every input device, not just built-in ones.
- `SEC_PULSE_FULL` — slots with `full_audio=1`, e.g. `2,5`: recording allowed there.
- `SHOW_SYSTEM` — 1 when no desktop exists: open the host login straight away.

Preinit (`80_mount_root`, the overlay menu and passphrase on the screen) starts it
with `UDEV_SEAT_ALL=1 SHOW_SYSTEM=1`.

## Folders (bind mounts)

- `run/display/1…6` — one per slot; desktop0 puts each desktop's Wayland socket there.
- `run/audio/1…6` — one per slot; `sec_pulse` puts each desktop's sound socket there.
- `run/pulse-share` — the host's PulseAudio socket.
- `run/display/login` — the socket to the host's `/bin/login` (Ctrl+Alt+0).

## Files

- `/etc/sway/config` — local sway settings, read-only.
- `/run/backlight/brightness` (writable) and `max_brightness` (read-only).

## Devices

- `/dev/dri` — GPU: `card*` handed to desktop0's root group, `renderD*` opened to all.
- `/dev/input` — `event*` handed to desktop0's root group.
- Allowed device classes: null, zero, full, random, urandom, ptmx, ptys, DRM (226),
  input (13). Everything else denied.

## Limits

- Unprivileged: its root is host uid 100000.
- Capabilities: only chown, kill, setuid, setgid.
- No network. Root filesystem read-only, from `/rom`.
- Starts `tini` → `/usr/local/sbin/display-init`.
