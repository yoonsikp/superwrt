# wlroots nested: sharp at a fractional scale (MR !5395)

With desktop0's output at a fractional scale (`output HDMI-A-1 scale 1.5`),
a desktop's nested sway was blurry: wlroots' Wayland backend ignores the
parent's scale, renders its output at the window's logical size (1280x720
for a 1920x1080 screen at 1.5) and desktop0 stretches it. KDE (KWin's own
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

On the box: desktop1 (Debian sid, sway with `libwlroots-0.20`), desktop0
at `scale 1.5`: the nested sway is sharp with the patched package,
blurry without.

## Build Debian's package with the patch (Debian sid)

In a sid system or chroot with `deb-src` in its sources, as root:

```sh
apt-get install -y dpkg-dev devscripts quilt
mkdir -p ~/wlr && cd ~/wlr && apt-get source wlroots && cd wlroots-0.20.2
apt-get build-dep -y .
cp /path/to/mr5395-nested-hidpi.patch debian/patches/superwrt-mr5395-nested-hidpi.patch
echo superwrt-mr5395-nested-hidpi.patch >> debian/patches/series
dch -v 0.20.2-1+superwrt1 --distribution unstable "Apply wlroots MR !5395 (nested HiDPI)."
dpkg-buildpackage -b -uc -us
```

Result: `../libwlroots-0.20_0.20.2-1+superwrt1_amd64.deb` (the library
only; sway itself is unchanged).

## Install in a desktop

```sh
apt install ./libwlroots-0.20_0.20.2-1+superwrt1_amd64.deb
apt-mark hold libwlroots-0.20      # else the next Debian upload replaces it
```

then restart the desktop's session. Inside, `swaymsg -t get_outputs` shows
the nested output (`WL-1`) at desktop0's scale. Back to Debian's:
`apt-mark unhold libwlroots-0.20 && apt install --allow-downgrades
libwlroots-0.20=<Debian's version>`. Once the MR is in a wlroots release
Debian ships, drop the hold.
