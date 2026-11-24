#!/bin/sh
# Example first-boot script. image.sh -f firstboot/example.sh installs it as
# /etc/uci-defaults/99-example. It runs on first boot, after a factory
# reset, and after every sysupgrade (the image brings it back); it is
# deleted after it exits 0, retried next boot otherwise.

# Once only, so an upgrade doesn't undo later changes: the marker is in
# /etc/config/system, which sysupgrade keeps; a factory reset clears it.
[ "$(uci -q get system.@system[0].example_done)" = 1 ] && exit 0

uci -q batch <<'EOF'
set system.@system[0].hostname='openwrt-custom'
set system.@system[0].zonename='UTC'
set system.@system[0].example_done='1'
commit system
EOF

exit 0
