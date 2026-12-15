# GStreamer patches for the UxPlay desktop

| Patch | What |
|---|---|
| [`waylandsink-idle-inhibit.patch`](waylandsink-idle-inhibit.patch) | waylandsink's window holds an idle inhibitor, so d0's screen stays on while it is shown (while mirroring) |

Base: gst-plugins-bad 1.28.9 (Alpine 3.25's GStreamer). `lxc/misc/build-uxplay-rootfs.sh` builds
GStreamer's Wayland library and waylandsink with it, over Alpine's copies. d0 honours the inhibitor
while the desktop is visible.
