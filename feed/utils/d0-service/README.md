# d0-service

The host side of the desktops: starts d0 (the compositor: `image.sh -F`, or the package `d0-base`) and the desktop
containers in their slots, shares sound, sets the backlight.

```
etc/config/d0                             settings: d0's input, each slot's container and sound
etc/init.d/d0                             starts d0 and the desktops, makes their slots /run/d0/N
etc/init.d/d0-login                       the root login socket for d0 (/run/d0/login)
etc/profile.d/resize.sh                   that login's terminal size: BusyBox resize when the size is 0x0
etc/init.d/d0-pulse                       PulseAudio's system instance (state in /etc/pulse-state)
etc/uci-defaults/50-d0-pulse              switches off the pulseaudio-daemon package's own start script
etc/pulse/d0.pa                           PulseAudio's socket: /run/pulse-share (d0's sec_pulse, root)
etc/pulse/client.conf.d/d0.conf           pactl and friends on the host use /run/pulse-share
etc/hotplug.d/sound/50-d0-pulse           adds and removes sound cards in PulseAudio
etc/init.d/backlight                      the screen backlight for sway's brightness keys
etc/hotplug.d/block/05-mnt-shared         disks mounted under /mnt later reach the desktops
etc/init.d/mount_propagate                boot waits here until that script has run
etc/d0/sway_config                        local sway settings for d0
etc/hotplug.d/{input,drm}/50-d0-device    a device came or went: usr/libexec/d0-devices again
etc/hotplug.d/net/50-d0-net               a granted network device came back: usr/libexec/d0-net again
etc/hotplug.d/ieee80211/12-wifi-replug    a replugged radio (e.g. a USB Wi-Fi) is set up again
usr/libexec/d0-devices                    which input devices and GPU cards d0 gets
usr/libexec/d0-sanitize                   a desktop's config, filtered for LXC (../tests)
usr/libexec/d0-fnv1a                      the hash in the socket name of a container with a long name
usr/libexec/d0-reboot                     a desktop rebooted from inside: started again (LXC's post-stop hook)
usr/libexec/d0-net                        a desktop's extra interfaces, list ipvlan (LXC's start-host, post-stop hooks)
usr/bin/d0-ls                             each slot's desktop: running, stopped, missing
usr/bin/d0-start                          d0-start NAME [--unsafe]: starts a desktop (through d0-sanitize, or as its config says)
usr/bin/d0-stop                           d0-stop NAME [-t SECONDS]
usr/bin/d0-attach                         d0-attach [NAME] [-- COMMAND...]: a shell in a running desktop, or in d0
usr/share/d0/br-lan-guard.nft             only the router is the router on br-lan (etc/init.d/d0 loads it)
lib/functions/d0.sh                       shared library functions
lib/upgrade/keep.d/d0-service             kept across sysupgrade: machine-id, PulseAudio state
```

`/etc/config/d0` and `/etc/d0/sway_config` are the package's config files: kept across sysupgrade
and package upgrades.
