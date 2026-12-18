# sway patches for desktops (nested in d0)

| Patch | What |
|---|---|
| [`idle-inhibit-forward.patch`](idle-inhibit-forward.patch) | a nested sway passes idle inhibition on to its parent (d0), so a playing video keeps the screen on; needs [`../wlroots/idle-inhibit-forward.patch`](../wlroots/idle-inhibit-forward.patch). How it works and the test: [`../wlroots/README.md`](../wlroots/README.md), "Idle inhibition". |
| [`nested-relative-motion.patch`](nested-relative-motion.patch) | a nested sway's clients get the parent's relative motion only, not the parent's position as motion too: Blender's drags (a locked pointer) no longer run away. Below. |

Base: sway 1.12 (Debian sid). `lxc/misc/build-brave-rootfs.sh` builds Debian's sway package with them
(`+superwrt`, against the patched wlroots, depending on it) and holds both in the image.
d0's own sway patches are in `lxc/d0/sway/`.

## A locked pointer's motion (Blender), as the parent sends it

In a desktop, a drag in Blender (it locks the pointer and reads relative motion) ran away: too fast
and erratic; run on d0's socket directly, it was fine. wlroots' Wayland backend (since 0.10) reports
each movement of d0's pointer twice: as d0's position (`wl_pointer.motion`) and as its relative
motion (`zwp_relative_pointer_v1`). sway made each into a `pointer_motion()`, which moves the cursor
and sends clients relative motion; for the position, that is the distance from sway's cursor. With
the pointer locked, sway's cursor stays while d0's moves on, so each position sent the whole distance
since the lock again. [`nested-relative-motion.patch`](nested-relative-motion.patch): for a pointer
of the Wayland backend (`wlr_input_device_is_wl()`), the position only moves the cursor and the
relative motion only goes to clients. Other pointers are as before.

Tested (Debian sid chroot, headless, Debian's wlroots 0.20.2): a headless sway as the parent
(1280x720, its window fullscreen as d0 shows a desktop), a nested sway in it, a client in the nested
one that locks the pointer as Blender does, a virtual pointer moving the parent's. What the client saw:

| step | Debian's sway 1.12 | patched |
|---|---|---|
| unlocked, moved +300 | +300 in 6 events | +300 in 3 events |
| locked, moved +1000 (d0's cursor at the edge after +340) | +2389 in 27 events | +1000 in 20 events |
| unlocked, position before and after | 939, 638 | 939, 638 |
