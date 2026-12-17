# Audio
Install `pavucontrol` or `pulsemixer` inside the container to change the volume, output, etc.

**Files**

- `packages.txt` — the PulseAudio packages: daemon, mixer profiles (hardware volume), and `pactl`.
- `feed/utils/d0-service/files/etc/init.d/d0-pulse` — the start script (the package's own is switched off): starts before `/etc/init.d/d0` and creates `/run/pulse-share` (`0750`, `pulse:165001`).
- `feed/utils/d0-service/files/etc/pulse/d0.pa` — PulseAudio's config: load each sound card with hardware volume, one socket at `/run/pulse-share/native`.
- `feed/utils/d0-service/files/etc/pulse/client.conf.d/d0.conf` — points host tools like `pactl` at that socket.
- `feed/utils/d0-service/files/etc/hotplug.d/sound/50-d0-pulse` — adds or removes a sound card in PulseAudio when it's plugged in or pulled.
- `lxc/d0/sec_pulse.c` — the filtering proxy inside d0

**Summary**

- **Design:** one PulseAudio on the host owns all sound cards. Desktops never talk to it directly; each goes through its own `sec_pulse` proxy in d0.
- **What the proxy allows:** playback, output volume and mute. Everything else is refused: recording (microphone and output monitors), loading modules, per-stream and mic volume, changing the default device, card profiles, moving streams. Lists of other programs' streams come back empty. At most 32 connections per slot.
- **How a desktop reaches it:** the socket sits in the desktop's slot next to the Wayland one, at `/mnt/slot/pulse/native`. No sound devices and no extra mount in the desktop's config; just `PULSE_SERVER` set and the desktop's own sound server masked.
- **Full sound for one desktop:** `option audio_full '1'` in its slot's section of `/etc/config/d0`, then restart the desktop service; that desktop's proxy passes everything, recording included, but loading or unloading modules: those would run in the host's PulseAudio, outside d0.
- **Volume keys:** d0's sway has a proxy of its own (`/run/audio/0/native`, for its group only), and `pamixer` in d0's image. The host's `/etc/d0/sway_config` binds the keys: the host's output volume in steps of 5 % up to 100 %, and mute. Desktops don't see these keys.
- **Permissions:** the proxy runs as d0's `audio` user, which can't reach the Wayland sockets or the login. The host's socket folder is open only to that user and root, so without the compositor a desktop has no way in.
- **Package upgrades:** our files have their own names (`d0-pulse`, `d0.pa`, `client.conf.d/d0.conf`), so an `apk upgrade` of the PulseAudio packages doesn't touch them.
- **Testing:** done in an OpenWrt 25.12.6 chroot without a sound card: start-up, socket permissions, playback as an ordinary user, module loading, and the hotplug command.

