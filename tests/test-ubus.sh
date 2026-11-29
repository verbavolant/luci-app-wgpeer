#!/bin/sh
# End-to-end test of the luci.wgpeer ubus object. Runs ON the router.
# IT: test end-to-end dell'oggetto ubus luci.wgpeer. Gira SUL router.
#
#   sh test-ubus.sh [iface] [port] [subnet_prefix]
#
# Defaults: wg0 51820 10.66.66   (use e.g. "wgtest 51899 10.99.99" on a
# router that already has a WireGuard server, the test removes everything
# it created at the end).
#
# IT: default wg0 51820 10.66.66 (usa ad es. "wgtest 51899 10.99.99" su un
# router che ha già un server WireGuard; alla fine il test rimuove tutto
# quello che ha creato).

IFACE="${1:-wg0}"
PORT="${2:-51820}"
NET="${3:-10.66.66}"
C1=t_client1
C2=t_client2

IFACE2="${IFACE}2"
PORT2=$((PORT + 1))
NET2="$(echo "$NET" | awk -F. '{ printf "%s.%s.%d", $1, $2, $3 + 1 }')"

PASS=0
FAIL=0

ok()   { PASS=$((PASS + 1)); echo "PASS: $*"; }
ko()   { FAIL=$((FAIL + 1)); echo "FAIL: $*"; }
call() { ubus call luci.wgpeer "$@"; }
jget() { jsonfilter -s "$1" -e "$2" 2>/dev/null; }

ubus list luci.wgpeer >/dev/null 2>&1 || { echo "luci.wgpeer not found on ubus (restart rpcd?)"; exit 2; }

if uci -q get "network.$IFACE" >/dev/null; then
	echo "network.$IFACE already exists, refusing to touch it"
	exit 2
fi

if uci -q get "network.$IFACE2" >/dev/null; then
	echo "network.$IFACE2 already exists, refusing to touch it"
	exit 2
fi

managed="$(uci -q get wgpeer.main.iface)"
if [ -n "$managed" ] && uci -q get "network.$managed" >/dev/null; then
	echo "luci.wgpeer already manages \"$managed\", refusing to run"
	exit 2
fi

# the app settings are restored at the end
# IT: le impostazioni dell'app vengono ripristinate alla fine
SETTINGS_BACKUP=/tmp/wgpeer-test-settings.$$
cp /etc/config/wgpeer "$SETTINGS_BACKUP" 2>/dev/null || : > "$SETTINGS_BACKUP"

# ---------------------------------------------------------------- setup
r="$(call setup "{\"iface\":\"$IFACE\",\"port\":$PORT,\"subnet\":\"$NET.0/24\",\"endpoint\":\"vpn.example.org\",\"fwd_lan\":true,\"fwd_wan\":true,\"tunnel\":\"full\",\"dns\":[\"$NET.1\"],\"keepalive\":25,\"keep_configs\":true}")"
[ "$(jget "$r" @.result)" = created ] && ok "setup created $IFACE" || ko "setup: $r"

r="$(call setup "{\"iface\":\"$IFACE\",\"port\":$PORT,\"subnet\":\"$NET.0/24\",\"endpoint\":\"vpn.example.org\",\"fwd_lan\":true,\"fwd_wan\":true,\"tunnel\":\"full\",\"dns\":[\"$NET.1\"],\"keepalive\":25,\"keep_configs\":true}")"
[ "$(jget "$r" @.result)" = updated ] && ok "setup is idempotent" || ko "second setup: $r"

[ "$(uci -q get "network.$IFACE.proto")" = wireguard ] && ok "network.$IFACE is wireguard" || ko "network.$IFACE missing"
[ "$(uci -q get "network.$IFACE.addresses")" = "$NET.1/24" ] && ok "router address $NET.1/24" || ko "address: $(uci -q get "network.$IFACE.addresses")"

for s in wg_zone wg_to_lan wg_to_wan wg_allow; do
	uci -q get "firewall.$s" >/dev/null && ok "firewall.$s present" || ko "firewall.$s missing"
done

ZONE="$(uci -q get firewall.wg_zone.name)"
sleep 3
fw4 print > /tmp/wgpeer-fw4.txt 2>&1
grep -q "input_$ZONE" /tmp/wgpeer-fw4.txt && ok "fw4 has chain input_$ZONE" || ko "fw4: no input_$ZONE chain"
grep -q "iifname \"$IFACE\"" /tmp/wgpeer-fw4.txt && ok "fw4 matches iifname $IFACE" || ko "fw4: $IFACE not in ruleset"
grep -q "udp dport $PORT" /tmp/wgpeer-fw4.txt && ok "fw4 accepts udp dport $PORT" || ko "fw4: no udp dport $PORT"
grep -q "jump forward_$ZONE\|forward_$ZONE" /tmp/wgpeer-fw4.txt && ok "fw4 has forward_$ZONE" || ko "fw4: no forward_$ZONE"
rm -f /tmp/wgpeer-fw4.txt

# ------------------------------------------------------------ servers list
r="$(call list_servers)"
[ "$(jget "$r" '@.servers[*].iface' | grep -c "^$IFACE$")" -ge 1 ] && ok "list_servers lists $IFACE" || ko "list_servers: $r"
[ "$(jget "$r" '@.servers[*].main' | grep -c true)" -ge 1 ] && ok "list_servers marks the main server" || ko "no main server in list_servers"

r="$(call set_server "{\"iface\":\"$IFACE\",\"port\":$PORT,\"endpoint\":\"vpn2.example.org\",\"fwd_lan\":true,\"fwd_wan\":true,\"tunnel\":\"split\",\"dns\":[\"$NET.1\"],\"keepalive\":30,\"keep_configs\":true}")"
[ "$(jget "$r" @.iface)" = "$IFACE" ] && ok "set_server updated $IFACE" || ko "set_server: $r"
[ "$(uci -q get "wgpeer.srv_$IFACE.endpoint")" = "vpn2.example.org" ] && ok "per-server settings stored" || ko "wgpeer.srv_$IFACE.endpoint: $(uci -q get "wgpeer.srv_$IFACE.endpoint")"
[ "$(uci -q get wgpeer.main.endpoint)" = "vpn2.example.org" ] && ok "legacy main section kept in sync" || ko "wgpeer.main.endpoint not synced"

r="$(call add_peer "{\"iface\":\"$IFACE\",\"name\":\"${C1}_split\"}")"
[ "$(jget "$r" @.conf | grep -c "Endpoint = vpn2.example.org:$PORT")" = 1 ] && ok "new client uses the server endpoint" || ko "endpoint in conf: $r"
[ "$(jget "$r" @.conf | grep -c "$NET.0/24")" = 1 ] && ok "split tunnel lists the VPN subnet" || ko "split conf: $r"
r="$(call remove_peer "{\"iface\":\"$IFACE\",\"name\":\"${C1}_split\"}")"
[ "$(jget "$r" @.removed)" = true ] && ok "removed ${C1}_split" || ko "remove split client: $r"

# --------------------------------------------------------------- clients
r1="$(call add_peer "{\"iface\":\"$IFACE\",\"name\":\"$C1\"}")"
r2="$(call add_peer "{\"iface\":\"$IFACE\",\"name\":\"$C2\"}")"
[ "$(jget "$r1" @.ip)" = "$NET.2" ] && ok "$C1 got $NET.2" || ko "$C1: $r1"
[ "$(jget "$r2" @.ip)" = "$NET.3" ] && ok "$C2 got $NET.3" || ko "$C2: $r2"

PRIV1="$(jget "$r1" @.conf | sed -n 's/^PrivateKey = //p')"
PRIV2="$(jget "$r2" @.conf | sed -n 's/^PrivateKey = //p')"
[ -n "$PRIV1" ] && [ -n "$PRIV2" ] && ok "conf contains a client private key" || ko "no PrivateKey in conf"

# The only private_key allowed in network is the server one.
# IT: l'unica private_key ammessa in network è quella del server.
bad="$(uci show network | grep '\.private_key=' | grep -v "^network\.$IFACE\.private_key=" | grep "wgpeer_")"
[ -z "$bad" ] && ok "no client private_key in uci show network" || ko "client private key in UCI: $bad"
if grep -rqF -e "$PRIV1" -e "$PRIV2" /etc/config/ 2>/dev/null; then
	ko "a client private key was found under /etc/config"
else
	ok "client private keys not present anywhere under /etc/config"
fi
[ -n "$(uci -q get "network.wgpeer_$C1.public_key")" ] && [ -n "$(uci -q get "network.wgpeer_$C1.preshared_key")" ] && ok "UCI has public_key and preshared_key" || ko "missing public material in UCI"

# the peers must be active in the running interface, not only in UCI
# IT: i peer devono essere attivi nell'interfaccia, non solo in UCI
PUB1="$(uci -q get "network.wgpeer_$C1.public_key")"
PUB2="$(uci -q get "network.wgpeer_$C2.public_key")"
wg show "$IFACE" allowed-ips | grep -q "^$PUB1	$NET.2/32" && ok "$C1 active in wg show with $NET.2/32" || ko "$C1 not in wg show $IFACE"
wg show "$IFACE" allowed-ips | grep -q "^$PUB2	$NET.3/32" && ok "$C2 active in wg show with $NET.3/32" || ko "$C2 not in wg show $IFACE"
wg show "$IFACE" preshared-keys | grep "^$PUB1" | grep -qv "(none)" && ok "$C1 has a preshared key in the kernel" || ko "$C1 has no preshared key in the kernel"

# keep_configs=1 -> stored with mode 600
# IT: keep_configs=1 -> salvato con permessi 600
f="/etc/wireguard/clients/$C1.conf"
[ -f "$f" ] && [ "$(ls -l "$f" | cut -c1-10)" = "-rw-------" ] && ok "$f stored with mode 600" || ko "$f missing or wrong mode"
r="$(call get_config "{\"iface\":\"$IFACE\",\"name\":\"$C1\"}")"
[ -n "$(jget "$r" @.conf)" ] && ok "get_config returns the stored conf" || ko "get_config: $r"

# validation / IT: validazione
r="$(call add_peer "{\"iface\":\"$IFACE\",\"name\":\"$C1\"}")"
[ "$(jget "$r" @.error)" = EEXIST ] && ok "duplicate name rejected" || ko "duplicate: $r"
r="$(call add_peer "{\"iface\":\"$IFACE\",\"name\":\"bad;name\"}")"
[ "$(jget "$r" @.error)" = EINVAL ] && ok "invalid name rejected" || ko "invalid name: $r"
r="$(call add_peer "{\"iface\":\"wg0;id\",\"name\":\"x\"}")"
[ "$(jget "$r" @.error)" = EINVAL ] && ok "invalid iface rejected" || ko "invalid iface: $r"

r="$(call list_peers "{\"iface\":\"$IFACE\"}")"
[ "$(jget "$r" '@.peers[*].name' | wc -l)" -ge 2 ] && ok "list_peers returns the clients" || ko "list_peers: $r"

# ------------------------------------------------------------ second server
r="$(call setup "{\"iface\":\"$IFACE2\",\"port\":$PORT2,\"subnet\":\"$NET2.0/24\",\"endpoint\":\"vpn2.example.org\",\"fwd_lan\":false,\"fwd_wan\":true,\"tunnel\":\"full\",\"dns\":[\"$NET2.1\"],\"keepalive\":25,\"keep_configs\":false}")"
[ "$(jget "$r" @.result)" = created ] && ok "setup created $IFACE2" || ko "setup $IFACE2: $r"
uci -q get "firewall.wg_${IFACE2}_zone" >/dev/null && ok "firewall.wg_${IFACE2}_zone present" || ko "no per-server zone for $IFACE2"
[ "$(uci -q get "firewall.wg_${IFACE2}_zone.network")" = "$IFACE2" ] && ok "per-server zone contains $IFACE2" || ko "zone network: $(uci -q get "firewall.wg_${IFACE2}_zone.network")"
[ "$(uci -q get firewall.wg_zone.network)" = "$IFACE" ] && ok "legacy wg_zone still belongs to $IFACE" || ko "wg_zone.network: $(uci -q get firewall.wg_zone.network)"
[ "$(uci -q get "network.$IFACE2.addresses")" = "$NET2.1/24" ] && ok "$IFACE2 address $NET2.1/24" || ko "$IFACE2 address: $(uci -q get "network.$IFACE2.addresses")"

r="$(call add_peer "{\"iface\":\"$IFACE2\",\"name\":\"$C1\"}")"
[ "$(jget "$r" @.error)" = EEXIST ] && ok "client names are unique across servers" || ko "duplicate across servers: $r"

r="$(call add_peer "{\"iface\":\"$IFACE2\",\"name\":\"${C1}_b\"}")"
[ "$(jget "$r" @.ip)" = "$NET2.2" ] && ok "second server assigns $NET2.2" || ko "second server ip: $r"

uci -q delete "wgpeer.srv_$IFACE2.endpoint"
uci commit wgpeer
r="$(call add_peer "{\"iface\":\"$IFACE2\",\"name\":\"${C1}_c\"}")"
[ "$(jget "$r" @.error)" = EINVAL ] && ok "no endpoint, no new client" || ko "endpoint gate: $r"
uci -q set "wgpeer.srv_$IFACE2.endpoint=vpn2.example.org"
uci commit wgpeer

r="$(call teardown "{\"iface\":\"$IFACE2\",\"confirm\":true,\"delete_iface\":false}")"
[ "$(jget "$r" @.removed.iface)" = false ] && ok "teardown can keep the interface" || ko "teardown keep: $r"
uci -q get "network.$IFACE2" >/dev/null && ok "$IFACE2 kept" || ko "$IFACE2 was deleted"
uci -q get "wgpeer.srv_$IFACE2" >/dev/null && ko "server settings left behind" || ok "server settings removed"
uci -q get "firewall.wg_${IFACE2}_zone" >/dev/null && ko "per-server zone left behind" || ok "per-server zone removed"

r="$(call teardown "{\"iface\":\"$IFACE2\",\"confirm\":true,\"delete_iface\":true}")"
[ "$(jget "$r" @.removed.iface)" = true ] && ok "teardown deletes the interface when asked" || ko "teardown delete: $r"
uci -q get "network.$IFACE2" >/dev/null && ko "$IFACE2 still present" || ok "$IFACE2 removed"

# ---------------------------------------------------------------- removal
r="$(call remove_peer "{\"iface\":\"$IFACE\",\"name\":\"$C1\"}")"
[ "$(jget "$r" @.removed)" = true ] && ok "remove_peer $C1" || ko "remove_peer: $r"
uci -q get "network.wgpeer_$C1" >/dev/null && ko "network.wgpeer_$C1 still present" || ok "network.wgpeer_$C1 removed"
[ -f "$f" ] && ko "$f still present" || ok "$f deleted"
wg show "$IFACE" peers | grep -q "^$PUB1$" && ko "$C1 still active in wg show" || ok "$C1 removed from the running interface"
wg show "$IFACE" peers | grep -q "^$PUB2$" && ok "$C2 still active after removing $C1" || ko "$C2 lost from wg show"

r="$(call add_peer "{\"iface\":\"$IFACE\",\"name\":\"$C1\"}")"
[ "$(jget "$r" @.ip)" = "$NET.2" ] && ok "freed address $NET.2 is reused" || ko "re-add: $r"

r="$(call teardown "{\"iface\":\"$IFACE\",\"confirm\":false}")"
[ "$(jget "$r" @.error)" = EINVAL ] && ok "teardown requires confirm" || ko "teardown without confirm: $r"

r="$(call teardown "{\"iface\":\"$IFACE\",\"confirm\":true,\"delete_iface\":true}")"
[ "$(jget "$r" @.removed.peers)" = 2 ] && ok "teardown removed 2 peers" || ko "teardown: $r"

uci -q get "network.$IFACE" >/dev/null && ko "network.$IFACE still present" || ok "network.$IFACE removed"
for s in wg_zone wg_to_lan wg_to_wan wg_allow; do
	uci -q get "firewall.$s" >/dev/null && ko "firewall.$s still present" || ok "firewall.$s removed"
done
uci show network | grep -q "wireguard_$IFACE" && ko "peers of $IFACE still in UCI" || ok "no peer of $IFACE left"
ls /etc/wireguard/clients/t_client* >/dev/null 2>&1 && ko "test confs left behind" || ok "no test conf left"
sleep 3
fw4 print 2>/dev/null | grep -q "udp dport $PORT" && ko "fw4 still opens udp $PORT" || ok "fw4 no longer opens udp $PORT"

cp "$SETTINGS_BACKUP" /etc/config/wgpeer && rm -f "$SETTINGS_BACKUP"

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
