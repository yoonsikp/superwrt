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

### Per-desktop daemon config (as tested)

```
load-module module-native-protocol-unix socket=/run/audio/desktopN/native auth-anonymous=1
load-module module-tunnel-sink-new server=unix:<master socket> sink_name=out reconnect_interval_ms=1000 rate=48000 channels=2 format=s16le
load-module module-tunnel-source-new server=unix:<master socket> source=<mic> source_name=mic reconnect_interval_ms=1000 rate=48000 channels=2 format=s16le   # only if allowed
load-module module-null-sink sink_name=waiting sink_properties=device.description="No_output_(audio_restarting)" rate=48000 channels=2 format=s16le
load-module module-device-restore
load-module module-switch-on-connect
```

Started with `-n --disallow-module-loading --disallow-exit
--exit-idle-time=-1 --disable-shm=yes`.

- `auth-anonymous=1`: access is decided by the folder, as for the Wayland
  slots; the socket itself comes out 0777.
- Without `reconnect_interval_ms`, a tunnel unloads itself when the master
  goes away and, with module loading off, never comes back.
- Without the `waiting` sink, PulseAudio kills an app's stream when `out`
  disappears ("Entity killed"). `module-always-sink` doesn't help: it acts
  after the stream is already gone.
- The master must **not** load `module-stream-restore`: it files every
  desktop's tunnel under the same key (`application.id =
  org.PulseAudio.PulseAudio`), so one desktop's volume would be applied to
  all. Per-desktop volume lives in the desktops' own daemons instead.
  (`PULSE_PROP` doesn't change the tunnels' properties.)

### Tested results (both options, PulseAudio 17.0)

| Test | Result |
|---|---|
| desktop2 sees desktop1's stream or app | no (only its own client) |
| desktop2 records speaker output / desktop1's stream / mic | no: "No such entity", 0 bytes |
| desktop2 records its own monitor while desktop1 plays | silent |
| `load-module` from a desktop | refused |
| desktop1 records the mic (allowed) | 1 kHz test tone at full level |
| Latency, app to master output (20 ms requested) | 19–23 ms; app straight into the master: 20 ms |
| Master restart, app playing | app keeps running, back on `out` within seconds |
| Unprivileged desktop root (e.g. host uid 1000000, no groups) | connects to its own desktop's socket; refused at the master socket and behind a root-only folder |
| Memory (OpenWrt build) | master 3.7 MB, per-desktop daemon about 3.1 MB RSS |

## Where the master runs: two options

### Option 1: on the host, OpenWrt's packages

`pulseaudio-daemon`, `pulseaudio-profiles` (the 45 ALSA mixer-path files
hardware volume needs), `pulseaudio-tools`, from the 25.12.6 packages feed.

- **Size:** `pulseaudio-daemon` 1.25 MB compressed; the whole set about
  4.9 MB compressed, of which `libopenssl3` is 2.5 MB. The image uses
  wolfssl/mbedtls today, so OpenSSL is new. `alsa-lib` is already in (via
  `alsa-utils`). Installed: about 6 MB plus 6.4 MB for OpenSSL.
- **Modules:** everything above is included (`module-alsa-card`, the new
  tunnels, `module-switch-on-connect`, null sink); no udev card detection,
  which isn't needed with explicit `device_id`s.
- **Tested:** master in system mode as user `pulse` with OpenWrt's own init
  flags and our config; per-desktop daemons as OpenWrt processes running as
  `audio1`, `audio2` (1a), and as Alpine processes connecting to it (1b).
  Same results as option 2.
- **Package init script:** `/etc/init.d/pulseaudio` starts only the master,
  with `--disallow-module-loading` and the package's `system.pa`. It also
  makes `/dev/snd/*` root:pulse **0664**, so any host user could read the
  card (record the mic). We'd use our own init script instead (master plus
  six daemons as procd instances, respawned by procd), with 0660.
- **Containment of the desktop-facing daemons:** they'd run on the host, as
  separate unprivileged users. procd can additionally jail them
  (`procd_add_jail`: own network namespace, read-only root, only listed
  paths, `no_new_privs`, seccomp, capabilities). Not yet working in the
  test: in a chroot without procd, `ujail` stops at "ubus request failed";
  it also needs `/usr/lib/pulseaudio` on its library path (it reads
  `/etc/ld.so.conf`). **To test on the box.**
- **Updates:** with OpenWrt (sysupgrade, `apk upgrade`).

### Option 2: in an `audio0` container, Alpine's packages

Alpine 3.23 `pulseaudio`, `pulseaudio-alsa`, `pulseaudio-utils` (17.0),
read-only from `/rom`, built like desktop0.

- **Size:** Alpine's PulseAudio pulls in about 280 MB, most of it LLVM and
  Mesa via GStreamer's GL plugins. Those files are identical to desktop0's
  when both are built from the same Alpine snapshot, and squashfs stores
  them once: desktop0 alone 89 MB, desktop0 plus audio0 101 MB (+12 MB).
- **Containment:** the daemons run in a container (no network, own users,
  few capabilities), the same way as desktop0.
- **Devices:** audio0 needs `/dev/snd` (`c 116:*`). If audio0 itself is
  unprivileged, the nodes must be usable by its ids (mode or group).
- **Build:** a second rootfs build (`lxc/audio/build-rootfs.sh`), to keep
  in step with desktop0.
- **Updates:** by rebuilding the image.

### Mixed: master on the host, daemons in audio0 (1b)

Tested: Alpine daemons connect to the OpenWrt master the same way. The host
owns the card; the desktop-facing daemons are contained in audio0. Costs
both the OpenWrt packages and the audio0 build.

### Not chosen: PipeWire as master

Possible with stock packages (`pipewire`, `wireplumber`, `pipewire-alsa`;
`pipewire-pulse` conflicts with `pulseaudio` in Alpine), daemons playing
through PipeWire's ALSA device. Tested: named per-desktop streams with
remembered volumes, WirePlumber 0.5 runs without dbus. But 207 ms latency
by default (57 ms with `tsched=0 fragments=2 fragment_size=1920`), and a
master restart leaves the daemons without a sink until they restart.
Pro Audio wouldn't merge the volumes: it leaves the hardware mixer alone.

## Unprivileged desktops

Same scheme as the Wayland slots (`compositor.md`): host `/run/audio` is
root only (0700) with `desktop1` … `desktop6`. A privileged desktop mounts
its folder at `/mnt/pulse`; an unprivileged one through its entry point,
`/run/lxc-slots/desktopN/audio` (set up by `/etc/init.d/desktop`). The
master's socket is never mounted into a desktop.

## Inside a desktop

- `PULSE_SERVER=unix:/mnt/pulse/native` in `desktop-session.service`.
- Its own sound server masked:
  `systemctl --user mask pulseaudio pulseaudio.socket pipewire pipewire-pulse wireplumber`.
- `/dev/snd` removed from its LXC config.
- Sunshine captures the default sink's monitor, i.e. the desktop's own
  `out.monitor` (to test).

## To test on the box

1. procd's sound hotplug events for a USB card: which variables (card
   number), add and remove (a logging script in `/etc/hotplug.d/sound/`).
2. New `/dev/snd` nodes appearing inside a running container.
3. The master with `module-alsa-card` on the real cards: one merged
   hardware volume (`HW_VOLUME_CTRL` in `pactl list sinks`), as desktop1
   gets today with `load-module module-alsa-card device_id=0` / `=1`.
4. Option 1: the per-desktop daemons under `procd_add_jail`.
5. Whether `device_id` takes a card name (stable when a USB card shifts
   the numbers).

## Decisions open

- Option 1, 2 or the mix.
- How the output volume is controlled: from the host, or volume keys in
  desktop0 (needs the master's socket in desktop0).
- Volume persistence: the daemons' state in tmpfs (reset on restart) or on
  `/srv`.
