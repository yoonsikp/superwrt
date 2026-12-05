# files-desktop

Added to images with the compositor (`image.sh -F files-desktop -F <desktop0-out>`): desktop0 and its
desktop slots, sound, the backlight (lxc/misc/compositor.md, lxc/audio.md).

```
etc/config/desktop                      settings: desktop0's input, per-desktop autostart and memory.high
etc/init.d/desktop                      starts desktop0 and the desktops, makes their slots /run/desktop/N
etc/init.d/login_sock                   the root login socket for desktop0 (/run/desktop/login)
etc/profile.d/resize.sh                 that login's terminal size: BusyBox resize when the size is 0x0
etc/init.d/pulseaudio                   PulseAudio's system instance (state in /etc/pulse-state)
etc/init.d/backlight                    the screen backlight for sway's brightness keys
etc/pulse/system.pa                     PulseAudio's socket: /run/pulse-share (desktop0's sec_pulse, root)
etc/pulse/client.conf                   pactl and friends on the host use /run/pulse-share
etc/hotplug.d/sound/50-pulseaudio       adds and removes sound cards in PulseAudio
etc/sway/config                         local sway settings for desktop0 (kept across sysupgrade)
lib/upgrade/keep.d/desktop              kept across sysupgrade: sway config, machine-id, PulseAudio state
usr/share/lxc-system/desktop0/config    desktop0's LXC config (read-only, from /rom)
usr/share/lxc-system/desktop0/rootfs/   desktop0's root filesystem (made by lxc/desktop0/build-rootfs.sh)
```
