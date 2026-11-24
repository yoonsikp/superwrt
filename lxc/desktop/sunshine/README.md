# Sunshine in a desktop container, with Wayland input

Sunshine (Moonlight host) running inside a desktop (desktop1 … desktop6),
streaming that desktop's nested sway. Video works with stock Sunshine; the
problem is input:

- Sunshine's keyboard and mouse are kernel devices made through
  `/dev/uinput` (via LizardByte's libvirtualhid). desktop1's sway runs
  nested on desktop0 and reads no devices, and desktop0 ignores virtual
  devices on purpose, so those keys and clicks go nowhere.
- Giving desktop0 those devices would let a desktop type into everything,
  including Ctrl+Alt+0 (see `../../compositor.md`).

[`libvirtualhid-wayland-input.patch`](libvirtualhid-wayland-input.patch)
adds a Wayland path to libvirtualhid: keyboard and mouse are sent to the
session's own compositor as a Wayland client (virtual keyboard and virtual
pointer protocols), like wayvnc does. No kernel device, no udev, and the
input only reaches the compositor `WAYLAND_DISPLAY` points at: desktop1's
sway, never desktop0 (desktop0 hides these protocols from tagged desktops).

## What the patch does

- **Keyboard:** `zwp_virtual_keyboard_v1`, with its own XKB keymap (US by
  default; `XKB_DEFAULT_LAYOUT` etc. change it), modifiers tracked, held keys
  released on disconnect. Key codes: libvirtualhid's existing mapping.
- **Mouse:** `zwlr_virtual_pointer_v1`: relative and absolute motion,
  buttons, wheel. `LIBVIRTUALHID_WAYLAND_OUTPUT=NAME` maps absolute motion to
  one output (default: the whole layout; nested sway has one output).
- **When:** automatically when `/dev/uinput` can't be opened (Wayland first,
  then libvirtualhid's X11/XTest fallback). With `LIBVIRTUALHID_LINUX_INPUT=wayland`
  always, for keyboard and mouse, even when uinput works (e.g. once a
  desktop gets uinput for gamepads).
- **Not changed:** gamepads, touch and pen still need uhid/uinput.
- **Build:** CMake option `LIBVIRTUALHID_ENABLE_WAYLAND` (on; switches itself
  off without `wayland-client`, `xkbcommon`, `wayland-scanner`). The two
  protocol XMLs are vendored under `third-party/wayland-protocols/`.
- Also fixes an existing build error without X11 headers (unused
  parameter with warnings as errors).

### Tested

libvirtualhid with the patch, built on Alpine 3.23, against desktop0's
sway 1.11 (headless):

| Test | Result |
|---|---|
| Typing into a terminal | exactly `hello World` + Enter (Shift, a repeated Shift press dropped) |
| Absolute click on the right / left half | focus moves to the right / left window |
| Scrolling | no errors (direction not checked) |
| Through a desktop's tagged socket | refused (protocols hidden from tagged clients) |
| No `WAYLAND_DISPLAY` | refused, with the reason for each path |
| libvirtualhid's own tests | 146/167 pass; the same 21 fail on unchanged upstream (they need a real `/dev/uinput`, `/dev/uhid`) |

Patch base: libvirtualhid `45443d6` (master, 23 Nov 2026); also applies to
and builds at `dd8153d`, the commit Sunshine `433c876` pins.

Sunshine `433c876` built with it by these instructions (Debian 13.8
chroot, gcc 14): `sunshine_2026.1123.0-superwrt1_amd64.deb`, 20 MB. On a
fresh minimal trixie it installs from Debian's repositories, all libraries
found. Run under a headless sway 1.10 (Debian's) with `capture = wlr` and
no `/dev/uinput`: screen capture finds the output, libvirtualhid creates
the mouse, and sway lists `wlr_virtual_pointer_v1` and
`wlr_virtual_keyboard_v1` as inputs; web UI on port 47990.

Super (Windows key) + Enter through the Wayland keyboard fires a sway
`Mod4+Return` binding.

**On the box:** that package installed over Sunshine 2025.924 in desktop1
(Debian trixie, nested sway on desktop0), existing config and pairing
kept: streaming to Moonlight on macOS with keyboard and mouse input
working. Ctrl, Alt and Shift arrive; Cmd doesn't (Moonlight's setting, see
Limits). The backend itself handles Super+Enter.

**Not tested:** relative motion, scroll direction.

### Limits

- **Text from a phone/tablet keyboard** (`type_text`: accented letters,
  emoji, other scripts) still uses Ctrl+Shift+U + hex code, which only GTK
  and IBus apps understand (not Brave, foot or Qt apps). Plain letters,
  numbers, punctuation, Backspace and Enter come as normal key presses and
  work everywhere. Fix (TODO): a temporary keymap with the wanted keysym,
  like `wtype`.
- **Gamepads** are not covered (they need uhid/uinput in the desktop).
- **Cmd from a Mac:** Moonlight on macOS keeps Cmd (system shortcuts) on
  the Mac by default; Ctrl, Alt and Shift go through. Moonlight's "Capture
  system keyboard shortcuts" setting sends Cmd as the Windows key (`Super`,
  sway's `Mod4`); macOS may want Accessibility/Input Monitoring permission
  for it. Or: `key_rightalt_to_key_win = enabled` in `sunshine.conf`
  (right Option becomes the Windows key). Check what arrives with
  `wev -f wl_keyboard:key` in the desktop (Cmd: key 125, `Super_L`).

## Build Sunshine with the patched libvirtualhid (Debian trixie, inside the desktop)

As root inside the desktop (e.g. `lxc-attach -n desktop1`). Sunshine's own
script installs the build dependencies; the build itself is done by hand
so CPM uses the local, patched libvirtualhid instead of downloading it.
Copy `libvirtualhid-wayland-input.patch` into the desktop first (e.g. from
the host to `/srv/lxc/desktop1/rootfs/root/`).

```sh
apt install -y git ca-certificates
mkdir -p ~/src && cd ~/src
git clone --recurse-submodules https://github.com/LizardByte/Sunshine.git
git clone https://github.com/LizardByte/libvirtualhid.git

# libvirtualhid at the commit this Sunshine pins, plus the patch
pin=$(sed -n 's/^set(LIBVIRTUALHID_COMMIT \(.*\))$/\1/p' Sunshine/package-lock.cmake)
git -C libvirtualhid checkout "$pin"
git -C libvirtualhid apply ~/libvirtualhid-wayland-input.patch

# Build dependencies (Sunshine's list), plus xkbcommon for the patch
cd Sunshine
scripts/linux_build.sh --sudo-off --skip-cuda --step=deps
apt install -y libxkbcommon-dev

# Version for the package (a shallow clone has no tags: else 0.0.0);
# the -superwrt1 release marks it as a modified build
export BRANCH=master BUILD_VERSION=2026.1123.0 DEBIAN_PACKAGE_RELEASE=superwrt1
cmake -B build -S . -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX=/usr \
    -DSUNSHINE_ASSETS_DIR=share/sunshine \
    -DSUNSHINE_EXECUTABLE_PATH=/usr/bin/sunshine \
    -DSUNSHINE_ENABLE_WAYLAND=ON \
    -DSUNSHINE_ENABLE_CUDA=OFF \
    -DBUILD_DOCS=OFF -DBUILD_TESTS=OFF \
    "-DSUNSHINE_PUBLISHER_NAME=superwrt (unofficial build, Wayland input patch)" \
    -DCPM_libvirtualhid_SOURCE="$HOME/src/libvirtualhid"
ninja -C build
cpack -G DEB --config build/CPackConfig.cmake
apt install -y ./build/cpack_artifacts/sunshine_*.deb
```

- Check that CMake's `CPM: ... libvirtualhid` line shows your local path,
  not a download.
- `BUILD_VERSION` is Sunshine's date scheme (YYYY.MMDD.N); use the date
  of the Sunshine commit you build.
- The patch must apply cleanly (`git apply` prints nothing). If a newer
  Sunshine pins a libvirtualhid where it doesn't, check out Sunshine
  `433c876` (pins `dd8153d`, known to work) and repeat.
- Updating: pull Sunshine, repeat from "libvirtualhid at the commit".

## Run it in the desktop

- **Start it from the desktop's sway** so it gets that sway's
  `WAYLAND_DISPLAY` (for capture and input), in the user's sway config:

  ```
  exec sunshine
  ```

  (Sunshine's own user service waits for `graphical-session.target`, which
  this setup doesn't start.)
- **Capture:** wlroots screencopy of the nested sway. In
  `~/.config/sunshine/sunshine.conf`: `capture = wlr`. Hardware encoding
  needs `/dev/dri/renderD128` usable by the user (`encoder = vaapi`),
  otherwise software encoding.
- **Input:** a desktop without `/dev/uinput` (the default here) uses the
  Wayland path by itself. If the desktop does get `/dev/uinput` (for
  gamepads), set `LIBVIRTUALHID_LINUX_INPUT=wayland` in sway's environment
  (e.g. `Environment=` in `desktop-session.service`) so keyboard and mouse
  still go to the desktop's own sway.
- **Pairing:** `https://<desktop IP>:47990`, then add the desktop in
  Moonlight. The desktop needs its own network (as desktop1 has: `br-lan`).
- Sunshine's udev rules and `input` group (for uinput) aren't needed for
  this.

### Installing over an existing Sunshine

- `apt install ./sunshine_*.deb` (a path with `/`, else apt looks for a
  package of that name) replaces a `sunshine` `.deb` in place; settings and
  pairing (`~/.config/sunshine`) stay. Newer installed version: add
  `--allow-downgrades`. Flatpak/AppImage: make sure `/usr/bin/sunshine` is
  the one started.
- The package's install script prints errors that don't matter in a
  container: `modprobe: … uhid not found` (gamepads only), `udevadm not
  found` (no udev; not needed for Wayland input).
- It also gives the binary `cap_sys_admin,cap_sys_nice`, which only KMS
  capture needs (reading the screen from the GPU). With `wlr` capture,
  remove them, after every Sunshine update: `setcap -r /usr/bin/sunshine`.
- If the desktop has `/dev/uinput`, Sunshine keeps using it: set
  `LIBVIRTUALHID_LINUX_INPUT=wayland` (above) or remove uinput from the
  container. Check after connecting from Moonlight:
  `swaymsg -t get_inputs | grep identifier` should list
  `wlr_virtual_pointer_v1` and `wlr_virtual_keyboard_v1`, not Sunshine's
  uinput devices (`beef:dead`).
