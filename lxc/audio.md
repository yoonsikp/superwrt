# Audio: one sound server per desktop (plan, not implemented)

Status: step 1 below is implemented (one PulseAudio on the host, shared with
desktop1). The rest is design and test results, not built yet.

## Step 1: PulseAudio on the host, shared with desktop1

OpenWrt's PulseAudio packages (`packages.txt`), the package's own init
script (`/etc/init.d/pulseaudio`: system mode, user `pulse`, module loading
off), and:

| File | What |
|---|---|
| `files/etc/pulse/system.pa` | replaces the package's: cards 0-7 opened with `module-alsa-card` (hardware volume; missing numbers skipped), the system socket, desktop1's socket `/run/audio/desktop1/native` (anonymous: the folders are the gate), `module-switch-on-port-available`, `module-switch-on-connect`; still includes `/etc/pulse/system.pa.d` |
| `files/etc/init.d/desktop` | `audio_up`, before the desktops start: creates `/run/audio` (root:pulse 0750) and `/run/audio/desktop1` (pulse, 0755), then starts PulseAudio if its socket isn't there yet. Only if PulseAudio is installed and enabled |
| `files/etc/hotplug.d/sound/50-pulseaudio` | a card's control device added or removed: restart PulseAudio (after 1 s, in the background); not while PulseAudio isn't running (boot) |

Why replace `system.pa` instead of a drop-in: the package's file loads
`module-detect`, which opens every card as a plain sink without its mixer
(software volume only), and a drop-in can only add to that.

desktop1's LXC config (`/srv/lxc/desktop1/config`): remove its `/dev/snd`
lines, add

```
lxc.mount.entry = /run/audio/desktop1 mnt/pulse none bind,optional,create=dir 0 0
```

and inside desktop1: `PULSE_SERVER=unix:/mnt/pulse/native` in the session
(e.g. `Environment=` in `desktop-session.service`), and its own sound server
masked: `systemctl --user mask pulseaudio pulseaudio.socket` (and
`pipewire pipewire-pulse wireplumber` if installed).

Tested in an OpenWrt 25.12.6 x86/64 rootfs chroot (no sound card, no procd):

| Test | Result |
|---|---|
| PulseAudio with this `system.pa`, the package's flags | starts; missing cards skipped |
| `audio_up`'s folders | `/run/audio` root:pulse 0750, `desktop1` pulse 0755, socket 0777 |
| uid 1000 through a bind mount of the folder (as in desktop1) | connects, plays |
| uid 1000 at the system socket | "Access denied" |
| uid 1000 through the host path `/run/audio/...` | refused |
| Hotplug script, sourced like `hotplug-call` | restart on `add`/`remove` of `snd/controlC*`; nothing for pcm nodes, other actions, or when PulseAudio isn't running |

procd runs `/etc/hotplug.d/sound/` for sound events (`/etc/hotplug.json`:
`hotplug-call %SUBSYSTEM%` when the folder exists), and creates new
`/dev/snd` nodes 0660 group `audio`; the package's init script makes them
root:pulse on (re)start.

Not tested: real cards and hardware volume, real hotplug events, procd
(`/etc/init.d/pulseaudio enabled`/`running`), desktop1 itself. Known
limits: apps in desktop1 lose their stream when PulseAudio restarts (a
hotplug) and have to reconnect; all of desktop1 shares one server with
the host (no per-desktop isolation yet: the rest of this file). The
package's init script makes `/dev/snd/*` mode 0664, so host users can
read the cards. Tested in chroots on x86_64 (OpenWrt 25.12.6 rootfs, Alpine 3.23),
with a dummy output and a test-tone "mic": no real sound card, no LXC.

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
