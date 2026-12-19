# display bugs

Found on an Intel N3450 (Apollo Lake, i915), HDMI-A-1 at 1920x1080 @ 120 Hz;
d0's sway 1.11 / wlroots 0.19.2 on OpenWrt v25.12.6 (Linux 6.12.112); a
desktop running nested sway on Debian sid (Mesa 26.2.7). Neither bug comes
from the containers, a desktop or OpenWrt: plain sway on this laptop has both.

## 1. Broken frames with direct scan-out

**Status:** gone with bug 2's kernel patch (first version), direct scan-out
on: most likely a side effect of bug 2, not a bug of its own. Watch for it.

**Symptoms:** small sparkles around blocks in fullscreen video (YouTube in
Brave), each time sway starts showing the desktop's frames directly.

**Findings:**
- With direct scan-out, sway hands the desktop's buffer straight to the
  screen: during the video the primary plane showed FB 148–153 (the desktop's
  AB24 buffers), not sway's own (FB 116/141/143). With direct scan-out off
  only sway's own buffers appear.
- The buffers are compressed (modifier `0x0100000000000004`, `Y_TILED_CCS`),
  sway's own too, and those look fine.
- `INTEL_DEBUG=noccs` in the desktop (no compression) only turned the
  sparkles into black strips, so compression isn't the cause.
- `WLR_SCENE_DISABLE_DIRECT_SCANOUT=1` in the desktop's nested sway: slightly
  better. The same in d0's sway: no artifacts.
- A similar fault was seen on AMD.

**With bug 2's kernel patch** (first version, `display-init` unchanged, so
direct scan-out on): no sparkles. During fullscreen video the primary plane
showed FB 148/149/151 (`AB24`, the desktop's buffers), after leaving
fullscreen FB 144/153 (`XR24`, sway's own), so scan-out did happen and the
plane's format changed at each switch. Neither the format change (a FIFO
underrun at the plane's reconfiguration was a suspect) nor scan-out itself
causes it, then. Most likely: refused commits (bug 2) around the switch,
where the buffers change, so the screen briefly showed a mix of old and new.

**Earlier theory (unproven, from before the patch):** the screen shows a frame the desktop hasn't finished
drawing, or one it's drawing again because the buffer was reported free too
early. Half-drawn blocks show as sparkles when compressed, black strips when
not. Seen on two GPU vendors, so most likely in wlroots' direct scan-out path,
not in a driver.

**Workaround, if it comes back:** `WLR_SCENE_DISABLE_DIRECT_SCANOUT=1` for d0's sway, on
the `export` line in `rootfs/usr/local/sbin/display-init`. Costs one
full-screen copy per frame of fullscreen video. To try it on the box until the
next reboot:

```sh
R=/rom/usr/share/lxc-system/d0/rootfs/usr/local/sbin/display-init
sed 's/LIBSEAT_BACKEND=seatd$/LIBSEAT_BACKEND=seatd WLR_SCENE_DISABLE_DIRECT_SCANOUT=1/' $R > /tmp/display-init
chmod 755 /tmp/display-init && mount --bind /tmp/display-init $R && /etc/init.d/d0 restart
```

## 2. Refused frames: the screen keeps an old picture

**Status:** fixed by the kernel patch `patches/0003-*` (tested on the box, see
Fix).

**Symptoms:** the screen stops updating until a key, a pointer move or the
next change: a desktop switch's old label, frozen fullscreen video (YouTube,
Moonlight). sway's log (`/run/sway.log`):

```
[backend/drm/atomic.c:81] connector HDMI-A-1: Atomic commit failed: Resource busy
[sway/desktop/output.c:300] Page-flip failed on output HDMI-A-1
```

and the kernel's (`echo 0x10 > /sys/module/drm/parameters/debug`):

```
[PLANE:56:cursor A] busy with a previous commit
```

Only while the pointer is hidden (a fullscreen video hides it, a desktop
switch changes it).

With a desktop's fullscreen client (Moonlight, YouTube) one refused frame can
freeze the picture completely, until a key press in d0 itself
(Ctrl+Alt) makes it redraw. Seen with Moonlight: one "Resource busy", then no
commits at all in sway's log or the kernel's, with the kernel idle (the last
commit completed, the CRTC active). Ctrl+Alt unfroze it.

**Cause** (from the source, Linux 6.12.112 and wlroots 0.19.2):
1. wlroots includes the cursor plane in every commit, switched off
   (`FB_ID 0`, no CRTC) when the pointer is hidden, and commits the next
   frame as soon as the previous page-flip event arrives. It never commits
   while a page flip is pending.
2. `drm_atomic_helper_setup_commit()` refuses a nonblocking commit when a
   plane's previous commit hasn't reached `flip_done`. A plane with no CRTC is
   tracked by the commit's fake commit, whose `flip_done` is only completed
   in `drm_atomic_helper_wait_for_flip_done()` / `commit_hw_done()`, from the
   driver's commit work.
3. i915's `intel_atomic_commit_tail()` gets there after the CRTC's event has
   reached userspace (it also calls `hw_done` last, see its FIXME). So sway's
   next commit can find the off cursor plane "busy": EBUSY.
4. wlroots then drops the frame without retrying, so nothing redraws until
   something else changes.
5. sway repaints, and sends its clients their frame events, from the output's
   frame event, which only comes after a page flip. A refused commit has
   none, so the desktop's nested sway gets no frame event and draws nothing
   more, and d0's sway has nothing new to draw: each waits for the
   other. Only a change in d0 itself (Ctrl+Alt's label) starts it
   again.

It's a race against the kernel's commit work waking up: more often under load
(video decoding) and at 120 Hz. The same symptom was reported elsewhere as
swaywm/sway#9179.

The check and the fake commit are generic DRM code, but in practice only
i915 hits it, as it completes the fake commit late. The core's default
`drm_atomic_helper_commit_tail()` calls `hw_done` right after programming the
planes, before waiting for the vblank; amdgpu calls it right after programming
too, then `wait_for_flip_done()`. Both are normally done before the flip's
event reaches userspace. The AMD machine that showed bug 1 had no frozen
frames.

**Ruled out / tried:**
- desktop1, OpenWrt: a desktop only has `renderD128` (no display access).
- i915 power saving off (`enable_psr=0 enable_fbc=0 enable_dc=0
  disable_power_well=0`): no change.
- `WLR_NO_HARDWARE_CURSORS=1`: more refusals (the cursor plane is then always
  off, so every commit hits it).
- Direct scan-out off: fixes bug 1 only; desktop switches still refused.
- `output * max_render_time 6` (or 8): no refusals at 6 ms, but the screen
  froze completely with Moonlight (and with YouTube at 8 ms). Not usable.
  It also gave "Failed to page-flip output: a page-flip is already pending"
  (`backend/drm/drm.c:957`) twice, during that test.

**Fix:** `patches/0003-kernel-drm-no-EBUSY-for-a-plane-that-was-off.patch`
adds `target/linux/x86/patches-6.12/950-drm-atomic-fake-commits.patch`,
patches 1-3 of a proposed series (based on Ville Syrjälä's), combined: a fake
commit has no flip, so its `flip_done` is completed when it is set up, and
the "busy" check no longer waits on it. A nonblocking commit with no CRTC is
held back by the previous fake commit's `hw_done` instead; commits with a
CRTC keep their checks, and `drm_atomic_helper_wait_for_dependencies()` still
orders each commit after the previous one. A fake commit that times out no
longer dereferences its NULL CRTC to log it. Other ways out: wlroots leaving
an off cursor plane out of a commit that keeps it off, or retrying a refused
commit.

Tested on the box with an earlier fix, which skipped the check for a plane
off before and after the commit: desktop switches smooth, 1 refusal in a
session instead of thousands, most likely the commit that showed the
pointer again (off before, on after). Tested on the box with this one: no
refusals, neither in sway's log nor as "busy" in the kernel's log (atomic
debugging on), with the pointer hidden and across desktop switches.

**Check** (after a restart; the log is in d0's `/run`):

```sh
lxc-attach -P /rom/usr/share/lxc-system -n d0 -- grep -c "commit failed" /run/sway.log
```
