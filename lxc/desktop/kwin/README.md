# KWin nested: scroll source, wheel steps and scroll stops

A KDE desktop runs KWin nested inside desktop0 (`lxc/compositor.md`, "KDE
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

Status: compiles against KWin 6.7.4 (Debian sid, Qt 6.11). Runtime test
(nested in a headless sway, a virtual pointer scrolling into `wev`): stock
6.7.4 gives `wev` only plain `axis` events (no source, no stop, no steps);
the patched result is pending.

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
