# sway patches for desktops (nested in d0)

| Patch | What |
|---|---|
| [`idle-inhibit-forward.patch`](idle-inhibit-forward.patch) | a nested sway passes idle inhibition on to its parent (d0), so a playing video keeps the screen on; needs [`../wlroots/idle-inhibit-forward.patch`](../wlroots/idle-inhibit-forward.patch). How it works and the test: [`../wlroots/README.md`](../wlroots/README.md), "Idle inhibition". |

Base: sway 1.12 (Debian sid). `lxc/misc/build-brave-rootfs.sh` builds Debian's sway package with it
(`+superwrt`, against the patched wlroots, depending on it) and holds both in the image.
d0's own sway patches are in `lxc/d0/sway/`.
