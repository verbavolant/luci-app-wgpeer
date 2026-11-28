#!/bin/sh
# Boots OpenWrt 25.12 x86_64 in QEMU, installs luci-app-wgpeer and runs
# tests/test-ubus.sh inside the VM. Runs on a Linux host.
#
# IT: avvia OpenWrt 25.12 x86_64 in QEMU, installa luci-app-wgpeer ed esegue
# tests/test-ubus.sh dentro la VM. Gira su un host Linux.
#
#   tests/qemu-run.sh path/to/luci-app-wgpeer-*.apk
#
# Requirements: qemu-system-x86_64, wget, gunzip, ssh.
# The VM LAN (eth0, 192.168.1.1) is reachable on 127.0.0.1:2222 (ssh),
# the WAN (eth1) gets Internet access through QEMU user networking.
#
# IT: requisiti: qemu-system-x86_64, wget, gunzip, ssh.
# La LAN della VM (eth0, 192.168.1.1) è raggiungibile su 127.0.0.1:2222 (ssh),
# la WAN (eth1) esce su Internet tramite la rete "user" di QEMU.

set -e

APK="$1"
VER="${OPENWRT_VERSION:-25.12.6}"
WORK="${WORK:-$(dirname "$0")/.qemu}"
IMG="openwrt-$VER-x86-64-generic-ext4-combined.img"
URL="https://downloads.openwrt.org/releases/$VER/targets/x86/64/$IMG.gz"
SSH="ssh -p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR root@127.0.0.1"

[ -f "$APK" ] || { echo "usage: $0 luci-app-wgpeer-*.apk"; exit 1; }

mkdir -p "$WORK"
if [ ! -f "$WORK/$IMG" ]; then
	wget -O "$WORK/$IMG.gz" "$URL"
	# gunzip warns about trailing garbage / IT: gunzip avvisa di dati in coda all'immagine
	gunzip -f "$WORK/$IMG.gz" || [ -f "$WORK/$IMG" ]
fi

# fresh copy of the disk for every run
# IT: copia pulita del disco a ogni esecuzione
cp "$WORK/$IMG" "$WORK/run.img"

ACCEL=""
[ -w /dev/kvm ] && ACCEL="-enable-kvm -cpu host"

qemu-system-x86_64 $ACCEL -m 512 -smp 2 -nographic \
	-drive file="$WORK/run.img",format=raw,if=virtio \
	-netdev user,id=lan,net=192.168.1.0/24,dhcpstart=192.168.1.100,hostfwd=tcp:127.0.0.1:2222-192.168.1.1:22 \
	-device virtio-net-pci,netdev=lan \
	-netdev user,id=wan \
	-device virtio-net-pci,netdev=wan \
	> "$WORK/console.log" 2>&1 &
QEMU_PID=$!
trap 'kill $QEMU_PID 2>/dev/null' EXIT INT TERM

echo "waiting for the VM to boot..."
i=0
until $SSH true 2>/dev/null; do
	i=$((i + 1))
	[ $i -gt 90 ] && { echo "VM did not come up, see $WORK/console.log"; exit 1; }
	sleep 2
done

echo "installing dependencies..."
$SSH 'for i in $(seq 30); do ping -c1 -W1 downloads.openwrt.org >/dev/null 2>&1 && break; sleep 2; done;
      apk update && apk add luci-base luci-proto-wireguard wireguard-tools kmod-wireguard rpcd-mod-ucode luci-lib-uqr jsonfilter'

echo "installing $(basename "$APK")..."
$SSH 'cat > /tmp/luci-app-wgpeer.apk' < "$APK"
$SSH 'apk add --allow-untrusted /tmp/luci-app-wgpeer.apk && /etc/init.d/rpcd restart && sleep 2'

echo "running the test suite..."
$SSH 'cat > /tmp/test-ubus.sh' < "$(dirname "$0")/test-ubus.sh"
$SSH 'sh /tmp/test-ubus.sh wg0 51820 10.66.66'
