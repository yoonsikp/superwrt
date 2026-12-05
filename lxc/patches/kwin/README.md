# KWin nested: scroll source, wheel steps and scroll stops

A KDE desktop runs KWin nested inside desktop0 (`lxc/misc/compositor.md`, "KDE
Plasma in a desktop"). KWin's nested Wayland backend passes every scroll
event on as a continuous scroll of unknown source (in its code: `TODO: Send
discreteDelta and source as well`, still there in 6.8.3 and master). So in
the KDE desktop:

- wheel scrolling is far too fast in Brave/Chromium and Alacritty (they
  scale continuous scroll values; in a sway desktop it's right);
- Brave's two-finger swipe back/forward doesn't work (it needs a "finger"
  scroll and its end, `axis_stop`).

Pinch and three-finger swipes work: they use the pointer-gestures protocol,
which the backend already forwards.

## The patch

KWayland (which the backend uses) already delivers `axis_source`,
`axis_discrete` and `axis_stop` (`wl_pointer` version 5). The patch collects
them per `wl_pointer.frame` and passes them on together: the source, wheel
steps as `deltaV120` (steps × 120), and a stop as a zero scroll value, which
KWin already turns into `axis_stop` for its own clients, as with a local
device. Without frames (`wl_pointer` before version 5) every event is passed
on right away, as before. Not covered: `axis_value120` and
`axis_relative_direction` (`wl_pointer` 8 and 9; KWayland binds `wl_seat`
version 5).

| File | For |
|---|---|
| `0001-backends-wayland-forward-scroll-source-steps-stops.patch` | KWin master (upstream merge request) |
| `0001-backends-wayland-forward-scroll-source-steps-stops-6.7.4.patch` | KWin 6.7.4 (Debian sid's); the same change, `pointerAxisChanged` there has no `autoscroll` argument |

Tested: KWin 6.7.4 (Debian sid, Qt 6.11) nested in a headless sway 1.11
(software rendering, `KWIN_COMPOSE=Q`), a virtual pointer on the host
scrolling into `wev` running in the nested KWin (`WAYLAND_DEBUG`):

| | stock 6.7.4 | patched |
|---|---|---|
| finger scroll (10, then stop) | `axis(…, 10)` | `axis_source(1)`, `axis(…, 10)`; `axis_source(1)`, `axis_stop` |
| wheel, 2 steps (30) | `axis(…, 30)` | `axis_source(0)`, `axis_value120(0, 240)`, `axis(…, 30)` |

Not tested yet: Brave and Alacritty in the KDE desktop on the box.

## Using it in a Debian sid KDE desktop

The nested backend is in `libkwin.so`, so only that library changes. Build
it from Debian's source with the 6.7.4 patch (or use a copy built that
way) and put it in place of Debian's with `dpkg-divert`, which moves
Debian's file aside and keeps it for apt. (`LD_LIBRARY_PATH` doesn't work:
Debian gives `kwin_wayland` the `cap_sys_nice` file capability, and the
loader ignores the variable for such programs.)

```sh
# inside the desktop, as root (Debian's kwin 6.7.4 installed)
L=/usr/lib/x86_64-linux-gnu/libkwin.so.6.7.4
dpkg-divert --add --rename --divert $L.debian $L
cp libkwin.so.6.7.4 $L.new && mv $L.new $L
systemctl --user -M browser@ restart desktop-session
```

Copy to a new name and rename (as above), not over the file: KWin has it
mapped while running. Check that it's loaded: `grep -m1 libkwin
/proc/$(pidof kwin_wayland)/maps` (no `(deleted)` at the end).

Back to Debian's: `rm $L && dpkg-divert --remove --rename $L`, then restart
the session. It only fits Debian's kwin 6.7.4: when apt upgrades kwin, the
new version's library has another name and is used as is; remove the
divert then (same command).

Building it: `apt source kwin` and `apt build-dep kwin` in a Debian sid
system, apply the patch, `cmake -S . -B build -G Ninja
-DCMAKE_BUILD_TYPE=RelWithDebInfo -DBUILD_TESTING=OFF`, `ninja -C build
kwin_wayland`, `strip --strip-unneeded` on `build/bin/libkwin.so.6.7.4`. (The
full Debian package doesn't build against today's sid: Qt 6.11 moved
`qqmlregistration.h`, and the virtual keyboard settings module misses it;
unrelated to the patch.)

## Upstream

KWin is on KDE's GitLab: <https://invent.kde.org/plasma/kwin>. A merge
request needs a KDE Identity account: fork, apply the master patch on a
branch, push, open the merge request with this text:

> **backends/wayland: forward the scroll source, wheel steps and scroll stops**
>
> The nested Wayland backend passed every wl_pointer.axis event on as a
> continuous scroll of unknown source (the "TODO: Send discreteDelta and
> source as well"). Clients of a nested KWin therefore saw no wheel steps and
> no end of a touchpad scroll: wheel scrolling is far too fast in clients that
> scale continuous scroll values (Chromium, Alacritty), and Chromium's
> two-finger swipe navigation doesn't trigger.
>
> KWayland already delivers axis_source, axis_discrete and axis_stop
> (wl_pointer version 5). Collect them per wl_pointer.frame and pass them on
> together at the frame: the source, wheel steps as deltaV120 (steps * 120),
> and a stop as a zero scroll value, which PointerInterface::sendAxis turns
> into wl_pointer.axis_stop for KWin's clients, as with a local libinput
> device. Without frames (wl_pointer before version 5) every event is passed
> on right away, as before.
>
> Not covered: axis_value120 and axis_relative_direction (wl_pointer 8 and
> 9), since KWayland binds wl_seat at version 5.
