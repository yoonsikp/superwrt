# Audio

## Note:
Use pavucontrol or pulsemixer.

## Now: one PulseAudio on the host, shared through desktop0's sec_pulse

One PulseAudio on the host owns the cards. Desktops reach it only through
desktop0's `sec_pulse` (`lxc/desktop0/sec_pulse.c`), one per slot, as user
`audio` (65001): a proxy that passes playback and output volume and mute, answers the
lists of other programs (clients, streams, modules) empty, and refuses
everything else, recording (mic and output monitors), modules, stream and
mic volume, the default device, suspending, card profiles, ports and moving
streams included
(by command number, no state kept); at most 32 connections per slot. Its
socket is in the desktop's slot, next to the Wayland one, so a desktop
needs no extra mount: `/mnt/slot/pulse/native`. The host makes each
slot's `pulse/` (`/run/desktop/N/pulse`, 65001, 0755); desktop0 mounts it at `/run/audio/N`,
where `sec_pulse` works, and closes `/run/display` to `audio`
(`root:display` 0750), so `audio` can't reach the Wayland sockets or the
login. The host's `/run/pulse-share` is
`pulse:165001` 0750 (165001: desktop0's `audio` on the host, its base
100000 + 65001; mounted into desktop0 without an idmap): desktop0's
`audio`, and root, only.

| File | What |
|---|---|
| `packages.txt` | `pulseaudio-daemon`, `pulseaudio-profiles` (mixer paths: hardware volume), `pulseaudio-tools` (`pactl`) |
| `files-desktop/etc/init.d/pulseaudio` | the package's script with `START=90` (before `desktop`, S99, so the socket's folder exists when desktop0 mounts it), module loading allowed (for hotplug), creates `/run/pulse-share` (pulse:65001, 0750) |
| `files-desktop/etc/pulse/system.pa` | replaces the package's: cards 0-31 with `module-alsa-card` (hardware volume, missing numbers skipped) instead of `module-detect` (software volume only); its one socket `/run/pulse-share/native` with `auth-anonymous=1` (not in `/var/run/pulse`: PulseAudio manages that folder and makes it root-only, so desktop1's users can't get through); switch-on-port-available, switch-on-connect |
| `files-desktop/etc/pulse/client.conf` | host tools (`pactl`, ...) use that socket: `default-server = unix:/run/pulse-share/native` |
| `files-desktop/etc/hotplug.d/sound/50-pulseaudio` | a card's control device `snd/controlC<N>` added: its nodes to root:pulse, then `pactl load-module module-alsa-card device_id=N`; removed: `pactl unload-module` of that card's module |

**`apk upgrade` of `pulseaudio-daemon`** keeps our `/etc/init.d/pulseaudio`,
`/etc/pulse/system.pa` and `client.conf`, and writes the package's versions
beside them as `*.apk-new`. apk 3.0.5 (OpenWrt 25.12) protects `/etc` by
default: a file that differs from what the old package installed is kept,
in `/etc/init.d` too (its "symlinks only" rule only affects `apk audit`).
Confirmed on the box with `apk fix --reinstall pulseaudio-daemon`. The
package has no pre-upgrade script; its post-upgrade only runs
`/etc/init.d/pulseaudio start`, a no-op while it runs (and no `enable`, so
the `START=90` link stays). So the running PulseAudio isn't restarted: it
keeps running the old version until `/etc/init.d/pulseaudio restart` or a
reboot (confirmed: its pid file kept its time). After an upgrade, compare
the `.apk-new` files and delete them; `pulseaudio.apk-new` isn't enabled,
so it never runs.

A desktop: no `/dev/snd` lines and no sound mount in its config;
`PULSE_SERVER=unix:/mnt/slot/pulse/native` for the session (in
`desktop-session.service`), and its own sound server masked:
`systemctl --user mask pulseaudio.service pulseaudio.socket`. For a desktop
that should have everything (recording included): `option full_audio '1'`
in its section of the host's `/etc/config/desktop`, then
`/etc/init.d/desktop restart`; its `sec_pulse` then passes every command
(`-a`), same socket. Without the compositor there's no way in for desktops
(the host's `/run/pulse-share` is root's and desktop0's only).

Tested in an OpenWrt 25.12.6 chroot (no card, no procd): `start_service`
gives the command without `--disallow-module-loading`; `/run/pulse-share`
0755 and the socket 0777 after PulseAudio started; uid 1000 through a bind mount of the folder connects and plays; root
`pactl load-module` works; the hotplug script sends
`load-module module-alsa-card device_id=N` for `add snd/controlC<N>`.

The rest of this file is the plan for isolating desktops from each other
(not built).

# Plan: one sound server per desktop

Design and test results only. Tested in chroots on x86_64 (OpenWrt 25.12.6
rootfs, Alpine 3.23), with a dummy output and a test-tone "mic": no real
sound card, no LXC.

## Goal

- Desktops (desktop1 … desktop6) play sound without access to the sound
  card, and can't see, record or change each other's sound.
- A desktop only gets the microphone if allowed.
- One hardware-backed output volume, sound cards plugged in later work.
- Works for unprivileged desktops (see `compositor.md`).
- Stock packages and their options only: no patches, no custom plugins.

## Why not one shared server

Tested (PipeWire 1.0, WirePlumber 0.4): with one sound server shared by all
desktops, a client on a socket marked `client.access = "restricted"` still
sees every stream by name, records the speaker output, records other
desktops' streams directly, opens the mic and loads server modules. Only
volume and mute changes are refused. Making that safe would need a custom
WirePlumber policy.

## Architecture

```
 desktop1 … desktop6: apps only, no sound server inside
   PULSE_SERVER=unix:/mnt/pulse/native
        │  pulse protocol, unix socket
        │  host /run/audio/desktopN -> desktop /mnt/pulse
        ▼
 per-desktop PulseAudio ×6   user audioN, --disallow-module-loading
   sink "out": tunnel to the master's current output
   sink "waiting": null sink, holds streams while the master restarts
   source "mic": tunnel to the master's mic, only if allowed
        │  tunnel (module-tunnel-sink-new, reconnect_interval_ms=1000)
        │  master socket, reachable only by the audioN users
        ▼
 master PulseAudio   owns the cards: module-alsa-card per card,
   module-switch-on-connect
        │  ALSA
        ▼
   /dev/snd
```

- **Output choice:** each desktop has one output, `out`, which plays
  wherever the master plays. The master switches to a newly plugged card by
  itself (`module-switch-on-connect`); choosing the output is done in the
  master, for all desktops.
- **Volumes:** app; desktop (its `out` sink, software, remembered by that
  desktop's daemon with `module-device-restore`); output (the master's
  sink, hardware volume through `module-alsa-card`'s mixer paths). How the
  output volume is controlled (from the host, or volume keys in desktop0)
  is still open.
- **Hotplug:** the host's procd runs `/etc/hotplug.d/sound/` scripts on
  sound events. On a card added or removed, the master is restarted with
  one `module-alsa-card device_id=N` per card present. Module loading stays
  off everywhere. Tested: an app playing in a desktop keeps running through
  a master restart (its stream waits on `waiting`) and is back on `out`
  within seconds, at full level.
- **Mic:** a list in `/etc/config/desktop`; only desktops on it get the
  `mic` tunnel. Default: none.
