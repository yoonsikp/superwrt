# Audio: one sound server per desktop

Status: step 1 below is implemented: a master PulseAudio on the host and
one per-desktop PulseAudio, for desktop1. The rest is design and test
results, not built yet. Tested in chroots on x86_64 (OpenWrt 25.12.6
rootfs, Alpine 3.23), with a dummy output and a test-tone "mic": no real
sound card, no LXC.

## Step 1: host master + desktop1's own PulseAudio

OpenWrt's PulseAudio packages (`packages.txt`), two processes started by
our `/etc/init.d/pulseaudio` (it replaces the package's):

| Process | User | Module loading | Socket |
|---|---|---|---|
| master (`--system`, `/etc/pulse/system.pa`) | `pulse` | **on** (cards added by hotplug with `pactl`) | `/run/audio-master/native`: root and group `audiotun` only |
| desktop1 (`-n -F /etc/pulse/desktop1.pa`) | `audio1` (group `audiotun`), `no_new_privs` | **off** | `/run/audio/desktop1/native`: mounted into desktop1 |

| File | What |
|---|---|
| `files/etc/init.d/pulseaudio` | the folders (below), `/dev/snd/*` root:pulse **0660** (the package: 0664, readable by any host user), both procd instances, respawned. An `apk upgrade` of `pulseaudio-daemon` puts the package's script back |
| `files/etc/pulse/system.pa` | replaces the package's: cards 0-7 opened with `module-alsa-card` (hardware volume; missing numbers skipped) instead of `module-detect`, the system socket, the desktop daemons' socket, `module-switch-on-port-available`, `module-switch-on-connect`; still includes `/etc/pulse/system.pa.d` |
| `files/etc/pulse/desktop1.pa` | desktop1's daemon: its socket, `out` (tunnel to the master's current output), `mic` (tunnel to the master's default input; remove the line to take the mic away), `waiting` (null sink that holds streams while the master restarts), switch-on-connect, device/stream restore |
| `files/etc/uci-defaults/96-audio-users` | group `audiotun` (65010), user `audio1` (65011); idempotent |
| `files/etc/hotplug.d/sound/50-pulseaudio` | a card's control device added: give its nodes to `pulse`, `pactl load-module module-alsa-card device_id=N` on the master (after 1 s, in the background); removed: `pactl unload-module` of that card's module. Not while PulseAudio isn't running (boot) |
| `files/etc/init.d/desktop` | `audio_up`: starts `/etc/init.d/pulseaudio` (if installed and enabled) before the desktops, so desktop1's socket folder exists when desktop1 mounts it |

Folders (tmpfs): `/run/audio-master` pulse:audiotun 0750; `/run/audio`
root:audiotun 0750 (no other host user gets through); in it `desktop1/`
(audio1, 0755: the socket) and `home1/` (audio1, 0700: its state).

Why replace `system.pa` instead of a drop-in: the package's file loads
`module-detect`, which opens every card as a plain sink without its mixer
(software volume only), and a drop-in can only add to that. Why module
loading on in the master: PulseAudio's `--disallow-module-loading` blocks
every load after startup, `pactl` and root included
(`pa_module_load`), so a card plugged in later could only be added by a
restart. Desktops can't use that: they only reach their own daemon.

desktop1's LXC config (`/srv/lxc/desktop1/config`): remove its `/dev/snd`
lines, add

```
lxc.mount.entry = /run/audio/desktop1 mnt/pulse none bind,optional,create=dir 0 0
```

and inside desktop1: `PULSE_SERVER=unix:/mnt/pulse/native` in the session
(e.g. `Environment=` in `desktop-session.service`), and its own sound server
masked: `systemctl --user mask pulseaudio pulseaudio.socket` (and
`pipewire pipewire-pulse wireplumber` if installed).

Tested in an OpenWrt 25.12.6 x86/64 rootfs chroot (no sound card, no procd:
`start_service` run with stand-in `procd_*` that record the instances,
which were then started as recorded):

| Test | Result |
|---|---|
| Users script, run twice | `audiotun`, `audio1` created once |
| `start_service` | folders with the owners/modes above; instances as in the tables |
| desktop1's daemon started before the master | keeps running; tunnels connect when the master comes up, `out` becomes default |
| uid 1000 through a bind mount of desktop1's folder (as in desktop1) | plays; desktop1's server lists only its own app; the master sees one stream (the tunnel) |
| uid 1000 `load-module` on desktop1's socket | refused |
| uid 1000 at the master's socket | refused |
| root `pactl load-module` on the master | works |
| a new output in the master | desktop1's playback moves to it; removed: back, app keeps playing |
| hotplug script, `add snd/controlC3` | runs `pactl load-module module-alsa-card device_id=3` on the master (fails here: no card); pcm nodes ignored |
| finding a card's module for removal | card 1 and card 10 told apart |

procd runs `/etc/hotplug.d/sound/` for sound events (`/etc/hotplug.json`:
`hotplug-call %SUBSYSTEM%` when the folder exists), and creates new
`/dev/snd` nodes 0660 group `audio`; the hotplug script makes them
root:pulse.

Not tested: real cards and hardware volume, real hotplug events (which
variables, order of a card's nodes), procd itself (`enabled`, `running`,
`user`/`group`, respawn), desktop1 itself. Known limits: the master keeps
`module-stream-restore`, fine with one desktop, but with several it files
all their tunnels under one key (below).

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
- **Mic:** a list in `/etc/config/superwrt`; only desktops on it get the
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
| Unprivileged desktop root (host uid 200000, no groups) | connects to its own desktop's socket; refused at the master socket and behind a root-only folder |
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
