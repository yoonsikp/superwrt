#!/bin/sh
# PACKAGES: luci kmod-usb-net-qmi-wwan kmod-usb-serial-option luci-proto-mbim picocom luci-proto-qmi kmod-rtw88 kmod-rtw88-8723du hostapd-wolfssl 464xlat

## Switch to QMI
# ssh root@192.168.1.1
# picocom /dev/ttyUSB3
# AT+QCFG="usbnet",0

## Force Roaming
# AT+QCFG="roamservice",2,1

# log potential errors
exec >/tmp/setup.log 2>&1

# Once only: uci-defaults scripts run again after every sysupgrade (the
# image brings them back), and this one isn't safe to repeat (duplicate
# sections, Wi-Fi reset to the values below). The marker is in
# /etc/config/system, which sysupgrade keeps; a factory reset clears it.
if [ "$(uci -q get system.@system[0].ec25_done)" = 1 ]; then
    echo "ec25 setup already done, skipped"
    exit 0
fi

# WiFi Settings
SSID="WiFiFreedom"
WIFI_PASS="my_password"

# Modem Settings
APN="ltedata.apn"

# Uncomment to set a root password
# ROOT_PASS="root_pass"

if [ -n "${ROOT_PASS}" ]; then
  (echo "${ROOT_PASS}"; sleep 1; echo "${ROOT_PASS}") | passwd > /dev/null
fi

# Create the radios now: the hotplug events of the Wi-Fi drivers (loaded
# by kmodloader just before) may not have added them to the config yet
wifi config

for RADIO in 'radio0' 'radio1'
do
    # Radio doesn't exist.
    uci -q get wireless."${RADIO}" || continue

    # Set fixed channel
    BAND="$(uci -q get wireless."${RADIO}".band)"
    if [ "${BAND}" = "2g" ]; then
        uci set wireless."${RADIO}".channel=6
    fi
    if [ "${BAND}" = "5g" ]; then
        uci set wireless."${RADIO}".channel=36
    fi

    # Set country
    uci set wireless."${RADIO}".country="CA"

    # Enable radio
    uci set wireless."${RADIO}".disabled="0"

    # Set SSID and password
    uci set wireless.default_"${RADIO}".ssid="${SSID}"
    uci set wireless.default_"${RADIO}".encryption="psk2+ccmp"
    uci set wireless.default_"${RADIO}".key="${WIFI_PASS}"
    uci set wireless.default_"${RADIO}".short_preamble='0'
    uci set wireless.default_"${RADIO}".disabled='0'

    uci commit wireless
done

# Set up the WWAN Interface
uci set network.WWAN=interface
uci set network.WWAN.proto='qmi'
uci set network.WWAN.device='/dev/cdc-wdm0'
uci set network.WWAN.apn="${APN}"
uci set network.WWAN.auth='none'
# For IPv6 support change to 'ipv4v6'
uci set network.WWAN.pdptype='ipv4'
uci set network.WWAN.delay='30'

# Set common MTU for cellular networks
uci add network device
uci set network.@device[-1].name='wwan0'
uci set network.@device[-1].mtu='1420'

# Use multiple CPUs for receiving packets
uci set network.globals.packet_steering='1'

# Keep br-lan when its own ports are gone (e.g. Wi-Fi restarted): netifd would delete and recreate it, and
# the containers' veths (added by LXC, unknown to netifd) would be left outside the new bridge
uci set network.@device[0].bridge_empty='1'   # @device[0]: br-lan, generated first (wwan0's section comes later)

# Commit Networking Settings
uci commit network

# Enable fast network flows in the kernel
uci set firewall.@defaults[0].flow_offloading='1'

# Add WWAN to the WAN firewall group
uci add_list firewall.@zone[1].network='WWAN'

# Commit Firewall Settings
uci commit firewall

cat << 'EOF' > /etc/rc.local
#!/bin/sh

# Decrease power usage (change backlight to '0' to shut off screen)
echo 1 > /sys/class/backlight/intel_backlight/brightness
echo 0 > /sys/class/graphics/fbcon/cursor_blink

# Any card number: with simpledrm (kernel-config) the GPU is often card1
if grep -qs enabled /sys/class/drm/card*-HDMI-A-1/enabled; then
    for s in /sys/class/drm/card*-eDP-1/status; do
        [ -e "$s" ] && echo off > "$s"
    done
fi

#chmod 666 /dev/dri/card0
chmod 666 /dev/dri/renderD128
chmod 666 /dev/net/tun
chmod 666 /dev/fuse

# Unfiltered PulseAudio for every host user (and any desktop that mounts
# /run/pulse-share), mic included; undone by a pulseaudio restart. Better:
# audio_full=1 for its slot in /etc/config/d0-service.
#chmod 0755 /run/pulse-share

EOF

# zram swap (zram-swap, packages.txt): lzo-rle, LZO's faster variant for
# runs of zeros (the package's default is plain lzo). uci-defaults run in
# boot (S10), before zram starts (S15), so the first boot already uses it
uci set system.@system[0].zram_comp_algo='lzo-rle'

# LuCI firmware upload: uhttpd kills a CGI request after script_timeout from its start, and the
# upload (cgi-upload) is one request, so a large image on a slower link needs more than 60 s
uci set uhttpd.main.script_timeout='120'
uci commit uhttpd

uci set system.@system[0].ec25_done=1
uci commit system

exit 0
