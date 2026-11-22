#!/bin/sh
# Example first-boot script. image.sh -f firstboot/example.sh installs it as
# /etc/uci-defaults/99-example. It runs once on first boot (and after a
# factory reset); it is deleted after it exits 0, retried next boot otherwise.

uci -q batch <<'EOF'
set system.@system[0].hostname='openwrt-custom'
set system.@system[0].zonename='UTC'
commit system
EOF

exit 0
