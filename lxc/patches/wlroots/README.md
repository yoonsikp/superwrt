# wlroots nested: sharp at a fractional scale (MR !5395)

With d0's output at a fractional scale (`output HDMI-A-1 scale 1.5`),
a desktop's nested sway was blurry: wlroots' Wayland backend ignores the
parent's scale, renders its output at the window's logical size (1280x720
for a 1920x1080 screen at 1.5) and d0 stretches it. KDE (KWin's own
nested backend) follows the parent's fractional scale and stays sharp.

wlroots merge request
[!5395](https://gitlab.freedesktop.org/wlroots/wlroots/-/merge_requests/5395)
("backend/wayland: Fix HiDPI support for nested compositors", open at the
time of writing; a reworked !5186) fixes it: the backend follows the
parent's `wp_fractional_scale_v1` preferred scale (else `wl_surface`'s
preferred buffer scale), renders the output at logical size x scale, shows
it at the window's size through `wp_viewport`, and maps pointer and tablet
coordinates and the cursor hotspot.

[`mr5395-nested-hidpi.patch`](mr5395-nested-hidpi.patch) is the MR's diff
(fetched 3 Dec 2026). It applies unchanged to wlroots 0.19.2, 0.20.2 and
master.

Tested (Debian sid chroot, headless): a headless sway at
`scale 1.5` as the parent, a nested sway in it.

| wlroots | nested output | scale |
|---|---|---|
| Debian 0.20.2-1 | 1276x693 | 1.0 (stretched: blurry) |
| 0.20.2-1 + this patch | 1920x1080 | 1.5 (sharp) |

On the box: desktop1 (Debian sid, sway with `libwlroots-0.20`), d0
at `scale 1.5`: the nested sway is sharp with the patched package,
blurry without.

## The cursor (a fix on top of the MR)

With the MR, a nested sway's cursor was sometimes shown too big (by d0's
scale, 1.5) for a frame: e.g. each time it reappeared after being hidden,
as a browser hides it over a video. The MR gave the cursor surface a scale
of its own, the one the parent reports for that surface. That is only a
hint for future images, and it changes on its own: d0 reports 1.0 for a
surface with nothing on it (the cursor hidden), and 1.5 again a moment
after it is shown. But wlroots draws cursor images for the output's scale,
so each time the two disagreed, the image went out with the wrong size.
The hotspot went separately (`wl_pointer.set_cursor`, which applies at
once), so each new image was shown for a frame at the previous one's
hotspot.

[`mr5395-cursor.patch`](mr5395-cursor.patch) applies after the MR's:
- the cursor's size and hotspot come from the output's scale alone (the
  scale its image is drawn for); the cursor's own scale tracking is gone;
- the image, its size and its hotspot go to the parent in one commit: the
  hotspot moves with the attach offset (an attach at (x, y) moves a cursor
  surface's hotspot by (-x, -y)), from the one the parent has;
- `set_cursor` still follows, with the same hotspot, so that a wrong one
  couldn't outlast a frame.

Tested (Debian sid chroot): [`test/cursor-test`](test/cursor-test), a
headless sway at scale 1.5 as the parent, a nested sway in it, a virtual
pointer ([`test/vptr.c`](test/vptr.c)) that shows the cursor, lets it hide
and shows it again, then a cursor size change (Simp1e: image and hotspot
change). What the nested sway sends its parent (`WAYLAND_DEBUG=client`):

| wlroots 0.20.2 + MR | cursor shown again | cursor size 24 -> 32 |
|---|---|---|
| + the earlier fix (superwrt2) | `set_destination(32, 32)`, hotspot (3, 3); then `(21, 21)`, (2, 2) | `(32, 32)`, then `(48, 48)`, then `(32, 32)` |
| + this patch (superwrt3) | `attach(.., 0, 0)`, `set_destination(21, 21)`, one commit | `attach(.., -1, -1)`, `set_destination(32, 32)`, one commit |

With the parent at scale 2: `(24, 24)`, then `(36, 36)`, each with its
hotspot.

## Idle inhibition, passed on to the parent (with sway)

A video playing in a desktop didn't keep d0's screen on: the player's idle inhibitor
(idle-inhibit-unstable-v1) reaches the nested sway, which told only its own idle notifier, and
d0's `swayidle` switched the screen off after 10 minutes.
[`idle-inhibit-forward.patch`](idle-inhibit-forward.patch) gives the nested backend
`wlr_wl_output_set_idle_inhibit()`: an idle inhibitor on the output's toplevel in the parent, or
none; it flushes, so the change reaches the parent while nothing is drawn.
[`../sway/idle-inhibit-forward.patch`](../sway/idle-inhibit-forward.patch) calls it whenever sway
works out whether its clients inhibit, and for a new nested output. d0 needs no change: it
honours the inhibitor like any client's, while the desktop's window is visible (its
`swayidle` then waits; 10 minutes after the video stops, the screen goes off).

Tested (Debian sid chroot, headless): [`test/idle-test`](test/idle-test), a headless sway as the
parent, a nested sway in it, [`test/inhib.c`](test/inhib.c) in the nested one (an inhibitor that
SIGUSR1/SIGUSR2 drop and take). What the parent reports for the nested window (`inhibit_idle`):

| step | patched wlroots + sway | patched wlroots, Debian's sway | Debian's (both) |
|---|---|---|---|
| inhibitor on | true | false | false |
| inhibitor off | false | false | false |
| on again | true | false | false |
| nested window's workspace hidden | false | false | false |
| shown again | true | false | false |
| second nested output (`create_output`) | true (both) | false | false |

## Build Debian's package with the patches (Debian sid)

In a sid system or chroot with `deb-src` in its sources, as root:

```sh
apt-get install -y dpkg-dev devscripts quilt
mkdir -p ~/wlr && cd ~/wlr && apt-get source wlroots && cd wlroots-0.20.2
apt-get build-dep -y .
cp /path/to/mr5395-nested-hidpi.patch debian/patches/superwrt-mr5395-nested-hidpi.patch
cp /path/to/mr5395-cursor.patch debian/patches/superwrt-mr5395-cursor.patch
echo superwrt-mr5395-nested-hidpi.patch >> debian/patches/series
echo superwrt-mr5395-cursor.patch >> debian/patches/series
dch -v 0.20.2-1+superwrt3 --distribution unstable "Apply wlroots MR !5395 (nested HiDPI) and its cursor fix."
dpkg-buildpackage -b -uc -us
```

Result: `../libwlroots-0.20_0.20.2-1+superwrt3_amd64.deb` (the library
only; sway itself is unchanged).

## Install in a desktop

```sh
apt install ./libwlroots-0.20_0.20.2-1+superwrt3_amd64.deb
apt-mark hold libwlroots-0.20      # else the next Debian upload replaces it
```

then restart the desktop's session. Inside, `swaymsg -t get_outputs` shows
the nested output (`WL-1`) at d0's scale. Back to Debian's:
`apt-mark unhold libwlroots-0.20 && apt install --allow-downgrades
libwlroots-0.20=<Debian's version>`. Once the MR is in a wlroots release
Debian ships, drop the hold.
