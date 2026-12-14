# Ideas:

Ideas not built yet.

## Device ownership

Host uid/gid 0 isn't mapped into an unprivileged container, so host
`root:root` nodes show up as `nobody`, and `crw------- root root` devices
can't be opened, not even by container root. Give them a group the
container has:

**Map one host group 1:1** (e.g. gid 44 for video/render):

```
lxc.idmap = u 0 100000 65536
lxc.idmap = g 0 100000 44
lxc.idmap = g 44 44 1          # host gid 44 = container gid 44
lxc.idmap = g 45 100045 65491
```

and on the host, before the container starts:

```sh
chgrp 44 /dev/dri/renderD128 && chmod 660 /dev/dri/renderD128
```

`/dev` is rebuilt at boot and on hotplug, so this belongs in an
`lxc.hook.pre-start` script. (d0 needs none of this: the host's
`/usr/libexec/d0-devices` hands its device files to its root group.)

(Alternative: `chown 100000:100000 <node>`, i.e. hand the node to container
root; then anything using the GPU there has to run as root.)

Don't pass `/dev/uinput` (`c 10:223`): it creates virtual input devices.

## A desktop's host IDs come from its slot

Built: `d0-sanitize` writes the ID range from the slot number (N * 1000000)
into the config LXC gets, at every start, and mounts the rootfs
`idmap=container`. The desktop's own file needs no map and is never
rewritten. So a desktop moves slots by changing its slot in
`/etc/config/d0`, and a rootfs copied to another box works with that box's
ranges.

An older desktop whose files are stored shifted (1000000+): a chown loop
clears setuid bits and leaves v3 file capabilities pointing at 1000000.
Simpler: a fresh `lxc-create` (`README.md`), then copy `/home` over (owners
shifted down by 1000000; no setuid files there) with `rsync -a --numeric-ids`.

### A dataset owned by one desktop (`zfs zone`)

OpenZFS 2.2+ can hand a dataset to a user namespace: `zfs set zoned=on
card/x`, then `zfs zone /proc/PID/ns/user card/x` (PID: a process in the
desktop); `zfs unzone` takes it back. Root in the desktop then mounts it and
manages it itself (child datasets, snapshots, properties), through `/dev/zfs`
and ZFS tools of the box's version in the desktop. Untested here.

- Files are stored with host IDs (300000+), as in a shifted rootfs, not
  plain 0 and 1000 as with idmapped binds.
- Tied to one namespace: every start of the desktop makes a new one, so the
  box has to zone it again each time (e.g. from `/etc/init.d/d0`).
- `/dev/zfs` gives the desktop ZFS's whole control interface: more to trust
  than a bind. For sharing between desktops, idmapped binds are simpler;
  this is for one desktop that should own its snapshots.

## Security keys (FIDO)

Not built. The branch `fido` has an older version (a hotplug script, a
folder per desktop, an `lxc.hook.autodev` for the links in `/dev`); it
predates `d0-sanitize`.

**The rule, as for shares:** `list allow 'fido'` in a slot decides who gets
the key. A desktop that has it is trusted with it entirely: it can reset it
or use up its PIN tries, as a desktop with a writable share can delete
everything in it. What it sends to the key is not filtered.

**One desktop allowed the key:** it gets the device itself. The host puts a
device file for each key into the slot's `dev` folder when one is plugged in
(only keys: HID usage page 0xF1D0, never a keyboard), `d0-sanitize` adds the
device rule and the hook that links `/dev/hidrawN` to it.

**Several desktops allowed the same key:** sharing the device file is not
enough. Each program gets its own channel from the key, but every opener
reads every reply, can send on another's channel, and a touch approves
whichever request is waiting: you can't tell whose. The design for that:

- A daemon on the host makes one virtual key per slot (`uhid`) and passes
  the packets between it and the real key. Which desktop a packet is from
  is known from which virtual key it arrived on.
- Only the desktop on display can have the key. A hidden one never gets it.
- A request that will want a touch (log in, register: one byte of the
  request says so) makes d0 show "exclusive" over that desktop. It is passed
  to the key only once d0 confirms the overlay is up, and until the key has
  answered (or the request is cancelled or times out) every other desktop is
  blocked. Other traffic ("what can you do?", opening a channel) passes with
  no overlay: nothing is shown unless a touch is likely to be asked for.
- On a switch of desktops the key is taken from the old one.
- **Always true:** "exclusive" on the screen in front of you means the
  key's answer goes to that desktop. This holds in a lag or hang too, where
  the old desktop may keep the key a moment longer: the new one shows
  nothing. No overlay, no touch.
- Nice to have: when the overlay comes down because of a switch, the daemon
  cancels that desktop's pending request at the key, so it stops blinking.

It needs a piece in d0 (the overlay, drawn where no desktop can draw; which
desktop is displayed), so a new d0 build; `uhid` in the kernel; and a real
key for the last test.

Looked at and left: holding the key's reply until a click on a prompt
(more machinery: the daemon has to keep the browser waiting itself), and
refusing requests that change the key (reset, PIN, stored logins), which
the rule above makes the allowed desktop's own business.

About the protocol (from the specification, to be checked against it):
packets are 64 bytes; a message is all or nothing, and the key gives up on
one whose packets stall; between messages a program may wait as long as the
key keeps sending "still waiting" (about ten a second); a login is some 10
to 20 packets; unplugged, the key forgets every channel.

## To do

- [ ] Shares, later: read-only (the host has to make that mount, a flag in
      the line LXC gets can be remounted away), and a disk with real owners
      (an ID-mapped bind per desktop, made by the host).
- [ ] Security keys: one desktop first (the `fido` branch, ported to the
      slot's `dev` folder and `list allow 'fido'`); then the daemon.

## Security findings

From two reviews (of d0-base and of d0-service), and what turned up later. Checked: fixed (the
commit says how). ✔: reproduced or confirmed by hand, not only read in the code.

### Review 1: d0-base (the compositor container)

- [x] ✔ Critical: a desktop can grab the keyboard from a popup so that the root password typed
      after Ctrl+Alt+0 goes to the desktop. The switch to SYSTEM now ends every grab, and
      desktops get no popups (`5e95806`, `e6eb93e`).
- [x] High: desktop popups draw above everything, even from a hidden workspace, so a desktop
      can fake slot labels or draw over the SYSTEM login. sway now refuses all popups from
      desktops (`e6eb93e`).
- [x] ✔ High: in a slot with `audio_full`, `sec_pulse` passes module loading through to the
      host's PulseAudio. Full mode now refuses loading and unloading modules (`0d33028`).
- [x] ✔ Medium: every desktop gets the idle notifier, which lets it time each keystroke,
      including the root password's. It's hidden from desktops (`db41b6f`).
- [ ] Medium to low: one slot can use up PulseAudio's connection limit and cut off the other
      slots' audio.
- [ ] Low to medium: d0 has no memory limit, and both `sec_pulse` and sway can be flooded until
      d0 or the host runs out of memory.
- [x] ✔ Low: the root terminal pastes from a desktop with Shift+Insert and Ctrl+Shift+V, and a
      pasted newline runs at once. Desktops can no longer set the clipboard or the primary
      selection, so there's nothing of theirs to paste (`db41b6f`).
- [ ] Low: slots share PulseAudio's sample cache and can see when other slots are playing.
- [ ] Low: the Alpine base and its packages, wlroots included, are protected only by TLS and
      apk signatures, not pinned.
- [ ] Info: one unchecked return value in `sec_ctx_wl.c` is harmless because a later check
      covers it.

### Review 2: d0-service (the host package)

- [x] ✔ High: the same PulseAudio module loading, found independently; slot 1 has
      `audio_full` in the shipped config (`0d33028`).
- [x] ✔ Medium: the line-break check caught only `\n`, so a `\r` in a config value still
      injected shares or device grants (reproduced with `/etc` and `kvm`). Fixed (`e836b8f`),
      also for the `desktops` path (`02507c1`).
- [ ] Medium: `share_idmap` checks `nosuid` only on the given mount, not on other mounts of the
      same disk.
- [ ] ✔ Medium: desktops have no process or memory limit, so a fork bomb in one can take down
      the whole box.
- [ ] Medium, design: all desktops share `br-lan` unfiltered, so one can spoof ARP, DHCP or
      router advertisements against the others and the LAN.
- [ ] Low to medium: `grant_share` exempts mount points from the root-only rule and doesn't
      check subfolders or parent folders.
- [ ] Low: host service users like `pulse` can squat LXC's control socket names, so `d0`
      silently doesn't start or `d0-attach` talks to a fake.
- [ ] Low: `d0_up` does a `chown` and a mount that would follow a link, though nothing can
      plant one there today.
- [ ] Low: LXC's `create=dir` follows absolute links in a rootfs, so it can create empty
      folders in a few host places.
- [ ] Low: `d0-devices` crashes on a device name that isn't valid UTF-8, and a newline in a
      device name forges log lines.
- [ ] Low: the `/srv/private` check only warns, so desktops still start when the folder isn't
      root-only.
- [ ] Info: during a start, the sanitized config is briefly readable by any host user, and
      `d0-login`'s socket chown could follow a link planted by d0's root.

### Found later

- [x] ✔ The clipboard crossed slots: one desktop could set it and another read it. Hidden
      from desktops (`db41b6f`).
- [x] ✔ Under dash, `echo` turned the two characters `\n` in a grant into a real line break.
      `printf` instead (`71ea815`).
- [x] ✔ A grants file that isn't UTF-8 crashed the sanitizer with a traceback. It still failed
      closed; now it gives a clear error (`57134a5`).
