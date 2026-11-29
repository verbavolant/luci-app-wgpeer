# HOWTO – luci-app-wgpeer

🇬🇧 **English** · 🇮🇹 [Italiano](HOWTO.it.md)

Complete guide to **luci-app-wgpeer**, the WireGuard "road warrior"
configurator for LuCI on OpenWrt 25.12: from building the package to the first
phone connected over the VPN, through to troubleshooting.

---

## Contents

1. [What it is and what it does](#1-what-it-is-and-what-it-does)
2. [Requirements](#2-requirements)
3. [Installing on the router](#3-installing-on-the-router)
4. [Building the apk package](#4-building-the-apk-package)
5. [First server setup](#5-first-server-setup)
6. [Adopting an existing WireGuard server](#6-adopting-an-existing-wireguard-server)
7. [Managing clients](#7-managing-clients)
8. [Importing the configuration on devices](#8-importing-the-configuration-on-devices)
9. [Full tunnel or split tunnel](#9-full-tunnel-or-split-tunnel)
10. [What is written to the system](#10-what-is-written-to-the-system)
11. [Security](#11-security)
12. [Using the ubus API from the command line](#12-using-the-ubus-api-from-the-command-line)
13. [Troubleshooting](#13-troubleshooting)
14. [Tests](#14-tests)
15. [Removing everything or uninstalling](#15-removing-everything-or-uninstalling)
16. [FAQ](#16-faq)

---

## 1. What it is and what it does

A "road warrior" WireGuard server lets phones and laptops away from home reach
the home network (or browse through the home connection) over an encrypted
tunnel. Setting it up by hand on OpenWrt means: creating the interface,
generating keys, creating a firewall zone and forwardings, opening the UDP port
on the WAN, creating a peer with its own IP for every client, writing the
client `.conf` by hand and turning it into a QR code.

luci-app-wgpeer does all of this from two pages under **VPN → WireGuard**:

| Page | What it does |
|---|---|
| **Servers** | Every WireGuard interface on the router: status, endpoint, client defaults, firewall state; creating a new server, adopting an existing one, removing the app data |
| **Clients** | Server selector; client list with IP, latest handshake and traffic (refreshed every 5 s); creating a client from just a name → ready-to-use QR code and `.conf` |

Architecture:

```
Browser (LuCI JS)                       Router
┌────────────────────────┐   ubus/rpc   ┌─────────────────────────────────────┐
│ view/wgpeer/servers.js │ ───────────► │ rpcd + rpcd-mod-ucode                │
│ view/wgpeer/clients.js │              │   /usr/share/rpcd/ucode/wgpeer.uc    │
│   QR: luci-lib-uqr     │ ◄─────────── │   ubus object luci.wgpeer            │
└────────────────────────┘     JSON     │     ├─ uci: network, firewall, wgpeer│
                                        │     ├─ wg genkey/genpsk/pubkey/set   │
                                        │     └─ network reload / fw reload    │
                                        └─────────────────────────────────────┘
```

The QR code is rendered **in the browser**: the client configuration travels
once from the router to the browser, in the `add_peer` response.

---

## 2. Requirements

**Router**

- OpenWrt **25.12.x** (`apk` package manager, firewall4/nftables, JavaScript LuCI)
- Packages (pulled in automatically as dependencies):
  `luci-base`, `luci-proto-wireguard`, `wireguard-tools`, `kmod-wireguard`,
  `rpcd-mod-ucode`, `luci-lib-uqr`
- A reachable public address: a static public IP, or a dynamic DNS name
  (`luci-app-ddns` recommended; the app pre-fills the `lookup_host` of the
  first enabled DDNS section)

**Network**

- The chosen UDP port (default **51820**) must reach the router from the WAN.
  If the router sits behind another router/modem, that device needs a UDP port
  forward to it. If the ISP uses **CGNAT** (no public IP) a road-warrior server
  cannot be reached: you need a public IP or a relay VPS.

**To build an apk (optional, see [§4](#4-building-the-apk-package))**

- A Linux x86_64 machine (an LXC container or WSL2 works too) with the OpenWrt 25.12 SDK.

---

## 3. Installing on the router

### 3.1 Manual installation (recommended, no build needed)

The app is made only of text files (ucode, JavaScript, JSON), so it can be
copied straight from a clone of the repository: no SDK and no build needed.
This is the quickest way to install it. From a Linux/macOS
machine or Git Bash on Windows:

```sh
git clone https://github.com/verbavolant/luci-app-wgpeer.git
cd luci-app-wgpeer
R=root@192.168.1.1

# dependencies
ssh $R 'apk update && apk add luci-proto-wireguard wireguard-tools kmod-wireguard rpcd-mod-ucode luci-lib-uqr'

# backend, ACL, menu (etc/config/wgpeer is left out so existing settings are kept;
# the backend creates it when missing)
tar -C root --owner=0 --group=0 -cf - usr | ssh $R 'tar -C / -xf -'
# web views
tar -C htdocs --owner=0 --group=0 -cf - luci-static | ssh $R 'tar -C /www -xf -'

ssh $R 'rm -f /tmp/luci-indexcache.*; rm -rf /tmp/luci-modulecache/; /etc/init.d/rpcd restart'

# check
ssh $R 'ubus -v list luci.wgpeer'
```

Then log back into LuCI: the app is under **VPN → WireGuard**.

Differences from the apk:

| | apk | manual copy |
|---|---|---|
| dependencies | resolved automatically | installed by hand (first command) |
| Italian translation | `luci-i18n-wgpeer-it` package | not available: the `.po` must be compiled to `.lmo` with `po2lmo` (SDK); the UI stays in English |
| updates | `apk add` of the new version | repeat the copy |
| uninstall | `apk del` | remove the files by hand (below) |
| visible in `apk info` | yes | no |

Manual removal:

```sh
rm -f /usr/share/rpcd/ucode/wgpeer.uc \
      /usr/share/rpcd/acl.d/luci-app-wgpeer.json \
      /usr/share/luci/menu.d/luci-app-wgpeer.json
rm -rf /www/luci-static/resources/view/wgpeer
rm -f /tmp/luci-indexcache.*; rm -rf /tmp/luci-modulecache/; /etc/init.d/rpcd restart
```

### 3.2 Installing an apk package

If you have built the package (see [§4](#4-building-the-apk-package)) or downloaded it:

```sh
scp -O luci-app-wgpeer-*.apk luci-i18n-wgpeer-it-*.apk root@192.168.1.1:/tmp/
ssh root@192.168.1.1

apk update                                   # to resolve dependencies
apk add --allow-untrusted /tmp/luci-app-wgpeer-*.apk
apk add --allow-untrusted /tmp/luci-i18n-wgpeer-it-*.apk   # Italian, optional
```

- `--allow-untrusted` is required because the package is not signed with the
  key of the official repositories.
- `scp -O` uses the legacy scp protocol, which works with dropbear without an sftp server.
- The post-install script clears the LuCI cache and reloads rpcd.
  If the menu does not show up, log out and back into LuCI, or run
  `/etc/init.d/rpcd restart` (this closes open LuCI sessions).

Check:

```sh
ubus -v list luci.wgpeer
ubus call luci.wgpeer defaults
```

---

## 4. Building the apk package

The package contains no compiled code (`LUCI_PKGARCH:=all`): the SDK of **any**
25.12 target works, and the resulting `.apk` installs on any router.

### 4.1 Preparing the build machine (Debian 12 / Ubuntu 24.04)

```sh
apt update
apt install -y build-essential clang flex bison g++ gawk gcc-multilib g++-multilib \
  gettext git libncurses-dev libssl-dev python3-setuptools rsync swig unzip \
  zlib1g-dev file wget zstd
```

> In a Proxmox LXC container 2 cores, 2 GB of RAM and 10 GB of disk are enough.
> Avoid building as root if you can; if you do, export `FORCE_UNSAFE_CONFIGURE=1`.

### 4.2 Downloading the SDK

```sh
VER=25.12.6
BASE=https://downloads.openwrt.org/releases/$VER/targets/x86/64
SDK=$(wget -qO- $BASE/ | grep -o 'openwrt-sdk-[^"]*\.tar\.zst' | head -1)
wget $BASE/$SDK
tar xf $SDK
cd ${SDK%.tar.zst}
```

### 4.3 Adding the package to the luci feed and building

```sh
./scripts/feeds update base luci
./scripts/feeds install luci-base

git clone https://github.com/verbavolant/luci-app-wgpeer.git feeds/luci/applications/luci-app-wgpeer
./scripts/feeds update -i luci
./scripts/feeds install luci-app-wgpeer

make defconfig
make package/luci-app-wgpeer/compile V=s -j$(nproc)
```

The first build takes 10–20 minutes (host tools such as `po2lmo` are built);
later builds take a few seconds.

Result:

```sh
find bin/ -name 'luci-*wgpeer*.apk'
# bin/packages/x86_64/luci/luci-app-wgpeer-<ver>.apk
# bin/packages/x86_64/luci/luci-i18n-wgpeer-it-<ver>.apk
```

The Makefile includes `../../luci.mk`, which is why the package must live
inside `feeds/luci/applications/`: it does not work when copied to `package/`.

### 4.4 Rebuilding after a change

```sh
cd feeds/luci/applications/luci-app-wgpeer && git pull && cd -
make package/luci-app-wgpeer/{clean,compile} V=s
```

---

## 5. First server setup

Open **VPN → WireGuard → Servers** and press **New server** (when the router has
no WireGuard interface yet, the same form is linked from the empty list).

```
┌──────────────────────────────────────────────────────────────┐
│ New WireGuard server                                         │
│   Interface name   [wg0          ]                           │
│   UDP port         [51820        ]                           │
│   VPN subnet       [10.66.66.0/24]  router = 10.66.66.1      │
│   Public endpoint  [home.example.org]                        │
│ Firewall                                                     │
│   [x] Allow clients to reach the LAN                         │
│   [x] Allow clients to reach the Internet                    │
│ Client defaults                                              │
│   Routing          (Full tunnel ▾)                           │
│   DNS servers      [192.168.1.1]                             │
│   Persistent keepalive [25]                                  │
│   [ ] Keep client configurations on the router               │
│                                        [ Save & Apply ]      │
└──────────────────────────────────────────────────────────────┘
```

| Field | Meaning | Suggestion |
|---|---|---|
| Interface name | OpenWrt interface name (max 11 characters, letters/digits/_) | `wg0` |
| UDP port | Port listening on the WAN | `51820`, or any high port |
| VPN subnet | /24 network inside the VPN; the router takes `.1`, clients `.2`, `.3`, … | an unused private network, **different from the LAN** and from typical hotspot networks (avoid 192.168.0.0/24 and 192.168.1.0/24) |
| Public endpoint | DNS name or public IP the clients connect to | the DDNS name |
| Allow clients to reach the LAN | `wg → lan` forwarding | on, to reach NAS, printers, etc. |
| Allow clients to reach the Internet | `wg → wan` forwarding | on, needed for full tunnel |
| Routing | full or split tunnel, see [§9](#9-full-tunnel-or-split-tunnel) | full tunnel |
| DNS servers | DNS servers written to the client `.conf` | the router LAN IP (pre-filled) |
| Persistent keepalive | seconds between client keepalive packets | `25`, keeps the phone's NAT mapping open |
| Keep client configurations | store the `.conf` files on the router so they can be shown again | off, see [§11](#11-security) |

Press **Save & Apply**. The backend:

1. generates the server private key on the router (`wg genkey`);
2. creates `network.wg0` (`proto wireguard`, `listen_port`, `addresses 10.66.66.1/24`);
3. creates the firewall sections `wg_zone`, `wg_to_lan`, `wg_to_wan`, `wg_allow`
   (the **first** server uses these legacy names; every other server gets
   `wg_<iface>_zone`, `wg_<iface>_to_lan`, `wg_<iface>_to_wan`, `wg_<iface>_allow`);
4. stores the settings in `/etc/config/wgpeer` (`srv_wg0`, plus the legacy `main`);
5. runs `uci commit`, `ubus call network reload`, `/etc/init.d/firewall reload`.

After the page reloads, the **Servers** table shows the interface state, public
key, number of clients, endpoint and firewall summary. The form below it edits
the selected server.

The page is **idempotent**: pressing Save & Apply again neither regenerates the
key nor recreates the interface; only the port, endpoint, firewall checkboxes
and client defaults are updated. Interface name and subnet become read-only.

> **Changing the port or endpoint** does not update the `.conf` of clients
> already created: edit the `Endpoint` field on the devices, or recreate the clients.

---

## 6. Adopting an existing WireGuard server

If the router already has a WireGuard interface (created by hand, from LuCI or
by a script such as `wg-peer.sh`), the Servers page lists it like any other
server, with its own **Configure** button.

Pressing Save & Apply **adopts** the interface:

- private key, addresses and subnet are **not touched**;
- only `listen_port` is updated, and the endpoint and client defaults are saved;
- for the firewall the app looks for **equivalent** sections that already
  exist and reuses them without modifying them:

| What is needed | Considered present if there is… |
|---|---|
| zone | any zone whose `network` contains the interface |
| forwarding to LAN/WAN | a `forwarding` section with `src=<zone>` and `dest=lan`/`wan` |
| open port | a `rule` with `src=wan`, `target=ACCEPT`, UDP protocol and `dest_port` equal to the port |

The fixed-name sections are created **only for what is missing**: the first
server keeps the legacy names (`wg_zone`, …), every other server gets its own
`wg_<iface>_*` set. In the status box, sections not created by the app are
shown as *present (not managed by this app)*.

Special cases:

- if you untick a forwarding that exists in an unmanaged section, the app does
  not delete it and shows a warning;
- if you change the port and the old port was opened by an unmanaged rule, the
  app creates `wg_allow` for the new port and warns that the old one stays open;
- existing peers show up on the Clients page as **manual** (see [§7.5](#75-manually-created-peers)).

---

## 7. Managing clients

Open **VPN → WireGuard → Clients** and pick the server from the **Server**
selector at the top.

```
┌──────────────────────────────────────────────────────────────┐
│ Server  [wg0 — 10.66.66.0/24 (2) ▾]                          │
│ New client   Name [phone_alice      ] [ Create ]             │
│                                                              │
│ Name         IP           Latest handshake  Received / Sent  │
│ phone_alice  10.66.66.2   12s ago           1.20 MB / 340 KB │ [Remove]
│ laptop       10.66.66.3   never             0 B / 0 B        │ [Show again] [Remove]
│ macbook      10.66.66.9   3m 2s ago         …                │ manual
└──────────────────────────────────────────────────────────────┘
```

The list, the handshakes and the traffic are read from the selected interface;
the page refreshes every 5 seconds. If the server has no public endpoint, new
clients cannot be created (the app shows a warning and a link to its settings);
existing peers are still listed and removable.

### 7.1 Creating a client

1. Type a name: letters, digits and `_` only, max 32 characters
   (e.g. `phone_alice`, `laptop_office`). No spaces, dashes or dots: the
   name becomes the UCI section `network.wgpeer_<name>`. Names are unique
   across all servers, so the same name cannot be used on two interfaces.
2. Press **Create** (or Enter).

The backend:

- picks the **first free IP** in the subnet of the selected server (skipping the
  router and the IPs of every existing peer, manual ones included);
- generates private key, public key and preshared key;
- writes **only** `description`, `public_key`, `preshared_key`, `allowed_ips` to UCI;
- applies the peer to the running interface with `wg set` (no restart: the
  other clients stay connected);
- returns the `.conf` to the browser.

### 7.2 The configuration dialog

A dialog opens with:

- the **QR code** to scan with the WireGuard app;
- the `.conf` text;
- **Download .conf** – downloads `<name>.conf`;
- **Copy** – copies the text to the clipboard (works on plain-http LuCI too).

Example of a generated `.conf`:

```ini
[Interface]
PrivateKey = <client private key>
Address = 10.66.66.2/32
DNS = 192.168.1.1

[Peer]
PublicKey = <server public key>
PresharedKey = <psk>
AllowedIPs = 0.0.0.0/0, ::/0
Endpoint = home.example.org:51820
PersistentKeepalive = 25
```

> With **Keep client configurations** off (default) the dialog warns that the
> configuration is shown **only once**: the client private key exists nowhere
> else. If you close it without saving, remove the client and create a new one.

### 7.3 Showing a configuration again

The **Show again** button appears only for clients whose `.conf` is stored in
`/etc/wireguard/clients/<name>.conf`, i.e. created while *Keep client
configurations on the router* was enabled. Enabling the option later does not
recover clients created before.

### 7.4 Removing a client

**Remove** → confirm. The UCI section, the peer on the running interface
(`wg set … remove`) and any stored `.conf` are removed. The IP becomes free and
is reassigned to the next client.

### 7.5 Manually created peers

Peers of the interface not created by the app (anonymous sections or names
other than `wgpeer_*`) are labelled **manual**: IP, handshake and traffic are
shown, but they cannot be removed from the Clients page. Manage them from
**Network → Interfaces → wg0 → Peers**.

### 7.6 Reading the table

- **Latest handshake**: WireGuard renews the handshake about every 2 minutes
  while there is traffic. "never" means the client has not connected since the
  interface came up. A recent handshake is proof that the tunnel works.
- **Received / Sent**: bytes as seen by the router, reset when the interface restarts.
- The table refreshes itself every 5 seconds.

---

## 8. Importing the configuration on devices

| Device | App | How |
|---|---|---|
| iPhone / iPad | WireGuard (App Store) | **+** → *Create from QR code* → scan |
| Android | WireGuard (Play Store / F-Droid) | **+** → *Scan from QR code* |
| macOS | WireGuard (Mac App Store) | *Import tunnel(s) from file* → downloaded `.conf` |
| Windows | WireGuard for Windows | *Import tunnel(s) from file* |
| Linux | `wireguard-tools` | copy to `/etc/wireguard/wg0.conf` (`chmod 600`), then `wg-quick up wg0`; the `DNS` field needs `resolvconf`/`systemd-resolved` |

To test from a phone, **turn Wi-Fi off** and use mobile data: a test from
inside the LAN proves nothing (and with some routers does not work at all
without NAT loopback).

On the router, while the phone connects:

```sh
wg show wg0 latest-handshakes
wg show wg0 transfer
wg show wg0 endpoints
```

---

## 9. Full tunnel or split tunnel

| Mode | `AllowedIPs` in the client | Effect |
|---|---|---|
| **Full tunnel** | `0.0.0.0/0, ::/0` | all device traffic goes through home: protects you on public Wi-Fi, you browse with the home IP. Requires *Allow clients to reach the Internet*. |
| **Split tunnel** | LAN subnet + VPN subnet (e.g. `192.168.1.0/24, 10.66.66.0/24`) | only traffic to home enters the tunnel, browsing stays direct. Uses less home bandwidth. |

Notes:

- the mode applies to clients created **after** setting it;
- in split tunnel, if the `.conf` uses the router LAN IP as DNS, DNS queries
  still go through the tunnel (the LAN IP is inside AllowedIPs): this is intended;
- the VPN itself is IPv4 only. `::/0` in full tunnel keeps IPv6 traffic from
  leaking outside the tunnel.

---

## 10. What is written to the system

### `/etc/config/network`

```
config interface 'wg0'
	option proto 'wireguard'
	option private_key '<SERVER private key>'
	option listen_port '51820'
	list addresses '10.66.66.1/24'

config wireguard_wg0 'wgpeer_phone_alice'
	option description 'phone_alice'
	option public_key '<client public key>'
	option preshared_key '<psk>'
	list allowed_ips '10.66.66.2/32'
```

### `/etc/config/firewall`

```
config zone 'wg_zone'
	option name 'wg'
	list network 'wg0'
	option input 'ACCEPT'
	option output 'ACCEPT'
	option forward 'REJECT'

config forwarding 'wg_to_lan'
	option src 'wg'
	option dest 'lan'

config forwarding 'wg_to_wan'
	option src 'wg'
	option dest 'wan'

config rule 'wg_allow'
	option name 'Allow-WireGuard'
	option src 'wan'
	option proto 'udp'
	option dest_port '51820'
	option target 'ACCEPT'
```

The zone is named `wg`; if a zone named `wg` already exists and does not
contain the interface, the interface name is used instead. These names belong to
the **first** server (the interface in `wgpeer.main.iface`). Every other server
gets its own set:

```
config zone 'wg_wg1_zone'
	option name 'wg_wg1'
	list network 'wg1'
	option input 'ACCEPT'
	option output 'ACCEPT'
	option forward 'REJECT'

config forwarding 'wg_wg1_to_lan'
	option src 'wg_wg1'
	option dest 'lan'

config forwarding 'wg_wg1_to_wan'
	option src 'wg_wg1'
	option dest 'wan'

config rule 'wg_wg1_allow'
	option name 'Allow-WireGuard'
	option src 'wan'
	option proto 'udp'
	option dest_port '51822'
	option target 'ACCEPT'
```

If the interface is already in a zone, that zone is reused and nothing is
created; the same happens for existing forwardings and WAN rules.

### `/etc/config/wgpeer`

```
config wgpeer 'main'
	option iface 'wg0'
	option endpoint 'home.example.org'
	option tunnel 'full'
	list dns '192.168.1.1'
	option keepalive '25'
	option keep_configs '0'

config server 'srv_wg0'
	option endpoint 'home.example.org'
	option tunnel 'full'
	list dns '192.168.1.1'
	option keepalive '25'
	option keep_configs '0'
	option fwd_lan '1'
	option fwd_wan '1'
	option created '1'
```

`main` is the legacy section of the first server (kept in sync for compatibility);
`srv_<iface>` holds the settings of each server, `created` tells whether the
interface was created by the app. Installations coming from a previous version
have no `srv_` section: `main` is used as fallback until the server is saved once.

### `/etc/wireguard/clients/` (only with *Keep client configurations*)

Directory `0700`, one `<name>.conf` file with mode `0600` per client.

### How changes are applied

| Operation | Applied with |
|---|---|
| setup / server change / remove everything | `uci commit` + `ubus call network reload` + `/etc/init.d/firewall reload` |
| add / remove client | `uci commit network` + `wg set <iface> peer …` on the running interface, **no restart**. Only if `wg set` fails while the interface is up, `ifup <iface>` is run. |

Why `wg set`: `network reload` does not notice changes to `wireguard_<iface>`
sections alone, so a peer added to UCI would not become active until the next
interface restart.

---

## 11. Security

- **The client private key is never written to `/etc/config/network`.**
  It is generated in memory, put into the `.conf` and returned to the browser.
  UCI only holds the public key, PSK, IP and description.
- **Keep client configurations** (default off): when on, the full `.conf`,
  private key included, is stored in `/etc/wireguard/clients` with mode 600.
  Handy for showing the QR again, but anyone who gets root on the router (or a
  configuration backup that includes that directory) can impersonate the
  clients. If you enable it, keep this in mind for backups (`sysupgrade -b`
  only includes the files listed in `/etc/sysupgrade.conf` and the conffiles).
- **No shell with unvalidated user input.** Every parameter is validated
  before use (names `^[A-Za-z0-9_]{1,32}$`, interface
  `^[A-Za-z][A-Za-z0-9_]{0,10}$`, port 1–65535, /24 subnet, host, DNS IPs,
  base64 keys). The only external commands are `wg genkey`, `wg genpsk`,
  `wg pubkey`, `wg show <iface> dump`, `wg set …`, `/etc/init.d/firewall reload`
  and `ifup <iface>`, with fixed or validated arguments.
- **Keys never appear on a command line** (visible with `ps`): the private key
  is fed to `wg pubkey` and the PSK to `wg set` through stdin.
- **Minimal ACL** (`/usr/share/rpcd/acl.d/luci-app-wgpeer.json`): read access to
  `network` and `firewall`, the read-only `luci.wgpeer` methods for the *read*
  permission, the methods that change the system for the *write* permission.
  `get_config` returns a private key and is therefore in the *write* group.
- The preshared key adds a layer of symmetric encryption (post-quantum
  resistance) to every client.
- **Revocation**: if a device is lost, remove the client: the peer is dropped
  from the running interface immediately.

---

## 12. Using the ubus API from the command line

Every feature is also available through `ubus` on the router, useful for
scripts and automation.

```sh
ubus -v list luci.wgpeer
```

| Method | Parameters | Response |
|---|---|---|
| `defaults` | — | suggested setup values |
| `status` | `iface?` | server state, firewall, settings |
| `list_servers` | — | every WireGuard interface with port, subnet, peers, endpoint, settings and firewall state |
| `setup` | `iface, port, subnet, endpoint, fwd_lan, fwd_wan, tunnel, dns, keepalive, keep_configs` | `{ result: "created"\|"updated", iface, public_key, warnings[] }` |
| `set_server` | `iface, port, endpoint, fwd_lan, fwd_wan, tunnel, dns, keepalive, keep_configs` | `{ iface, public_key, warnings[] }` |
| `teardown` | `iface, confirm: true, delete_iface?` | `{ removed{iface,peers,firewall[],configs,settings}, kept[] }` |
| `list_peers` | `iface` | `{ now, iface, server{…}, peers[…] }` |
| `add_peer` | `iface, name` | `{ name, section, ip, conf, saved }` |
| `remove_peer` | `iface, name` | `{ removed, conf_deleted }` |
| `get_config` | `iface, name` | `{ conf }` |

Errors: `{ "error": "EINVAL|EEXIST|ENOENT|ENOSPC|EIO", "message": "…" }`.

`teardown` removes the interface only with `delete_iface: true`; without it the
app data (its peers, settings and firewall sections) is removed and the
interface, with the peers created by hand, is kept.

Examples:

```sh
# full setup
ubus call luci.wgpeer setup '{
  "iface": "wg0", "port": 51820, "subnet": "10.66.66.0/24",
  "endpoint": "home.example.org", "fwd_lan": true, "fwd_wan": true,
  "tunnel": "full", "dns": ["192.168.1.1"], "keepalive": 25,
  "keep_configs": false
}'

# every WireGuard interface with its state
ubus call luci.wgpeer list_servers

# change the settings of an existing server
ubus call luci.wgpeer set_server '{
  "iface": "wg0", "port": 51820, "endpoint": "home.example.org",
  "fwd_lan": true, "fwd_wan": true, "tunnel": "full",
  "dns": ["192.168.1.1"], "keepalive": 25, "keep_configs": false
}'

# new client, saving the .conf to a local file
ubus call luci.wgpeer add_peer '{"iface":"wg0","name":"tablet"}' \
  | jsonfilter -e '@.conf' > /tmp/tablet.conf

# QR code in the terminal (requires: apk add qrencode)
qrencode -t ansiutf8 < /tmp/tablet.conf && rm /tmp/tablet.conf

# client list with handshakes
ubus call luci.wgpeer list_peers '{"iface":"wg0"}'

# removal
ubus call luci.wgpeer remove_peer '{"iface":"wg0","name":"tablet"}'
```

Types matter: `port` and `keepalive` are integers, flags are JSON booleans
(`true`/`false`), `dns` is an array.

---

## 13. Troubleshooting

### 13.1 "Handshake did not complete after 5 seconds, retrying"

The client sends the handshake but gets no reply. Check in this order:

1. **Is the peer active in the kernel?**
   ```sh
   wg show wg0 peers
   ```
   The client public key must be listed. If it is in `uci show network` but
   not in `wg show`, restart the interface: `ifup wg0`.
   (This happens with peers added to UCI by hand; the app applies its own peers live.)

2. **Do the packets reach the router?**
   ```sh
   tcpdump -ni wan udp port 51820      # apk add tcpdump; replace wan with the actual WAN device
   ```
   If nothing arrives: wrong endpoint, stale DDNS, port not forwarded by an
   upstream modem, or CGNAT.

3. **Is a redirect (port forward) stealing the port?**
   An old port forward of the same UDP port to another LAN host (for example a
   previous VPN server on another router) takes precedence: packets are
   forwarded elsewhere and the router never answers.
   ```sh
   uci show firewall | grep -B2 -A8 "=redirect" | grep -E "name|src_dport|dest_ip"
   nft list ruleset | grep -n "dport 51820"
   ```
   Remove the redirect or change the port.

4. **Is the WAN rule in place?**
   ```sh
   fw4 print | grep "udp dport 51820"
   ```
   In the Server status box, "WAN rule for the port" must be *present*.

5. **Does the endpoint resolve to the right IP?**
   ```sh
   nslookup home.example.org
   ubus call network.interface.wan status | jsonfilter -e '@["ipv4-address"][0].address'
   ```
   If the WAN IP is private (10.x, 100.64–127.x, 172.16–31.x, 192.168.x) you
   are behind another NAT or CGNAT.

6. **Right keys?** The `PublicKey` in the client `.conf` must match the public
   key shown in the server's public key. After removing the server and a new setup the
   server key changes: old `.conf` files stop working.

### 13.2 Handshake works but no browsing / LAN not reachable

- Are *Allow clients to reach the Internet* / *the LAN* on? Check the status box.
- Does the VPN subnet or the LAN overlap the network the client is on
  (e.g. hotspot 192.168.1.0/24 and home LAN 192.168.1.0/24)? Change the LAN
  subnet or use split tunnel.
- DNS: try `ping 1.1.1.1` and `ping www.openwrt.org` from the client to tell a
  routing problem from a DNS problem. The router DNS must accept queries from
  the VPN zone (it does with the `input ACCEPT` zone created by the app).
- MTU: some mobile networks need a lower MTU. Add `MTU = 1380` to the client
  `[Interface]` section.

### 13.3 Menu missing / "Access denied" / method not found

```sh
ubus list luci.wgpeer || /etc/init.d/rpcd restart
rm -f /tmp/luci-indexcache.*; rm -rf /tmp/luci-modulecache/
```

Log out and back into LuCI. If `ubus list` does not show the object, check the
backend syntax:

```sh
ucode -c -o /dev/null /usr/share/rpcd/ucode/wgpeer.uc && echo OK
logread -e rpcd
```

### 13.4 "The VPN subnet overlaps …" (EEXIST)

The /24 chosen for the new server overlaps the LAN or another WireGuard
interface of the router. Pick a free network: the form suggests one.

The UI also refuses an interface name that already exists ("The interface %s
already exists, configure it from the server list"): use **Configure** on the
existing row instead of **New server**.

### 13.5 "No free address left in the VPN subnet" (ENOSPC)

Every address from `.2` to `.254` is taken by peers (manual ones and those
with `allowed_ips` wider than /32 included). Remove unused clients.

### 13.6 Useful logs

```sh
logread -e netifd
logread -e firewall
wg show
ifstatus wg0
```

---

## 14. Tests

### On the router (or in a VM)

`tests/test-ubus.sh` runs a full cycle and prints PASS/FAIL for every check:

- setup and idempotency, interface and address;
- firewall sections in UCI and the effective rules in `fw4 print`;
- two clients with IPs `.2` and `.3`, active in `wg show` with a PSK;
- **no client private key** in `uci show network` nor anywhere in `/etc/config`;
- `.conf` stored with mode 600, `get_config`;
- rejection of duplicate names, invalid names, invalid interfaces;
- removal from the kernel and from UCI, reuse of the freed IP;
- teardown that requires confirmation and removes everything.

```sh
scp -O tests/test-ubus.sh root@192.168.1.1:/tmp/
ssh root@192.168.1.1 sh /tmp/test-ubus.sh            # wg0, 51820, 10.66.66.0/24
```

The script refuses to run if the interface already exists or if the app
already manages a server: it never touches an existing configuration. On a
router without a managed server you can use other values:

```sh
sh /tmp/test-ubus.sh wgtest 51899 10.99.99
```

### In QEMU (Linux host)

`tests/qemu-run.sh` downloads the OpenWrt 25.12 x86_64 image, boots a
throwaway VM (ssh on `127.0.0.1:2222`), installs the dependencies and the
package, and runs the suite:

```sh
apt install -y qemu-system-x86 wget
tests/qemu-run.sh bin/packages/x86_64/luci/luci-app-wgpeer-*.apk
```

Variables: `OPENWRT_VERSION` (default `25.12.6`), `WORK` (working directory,
default `tests/.qemu`). With `/dev/kvm` available the VM uses acceleration.

---

## 15. Removing everything or uninstalling

### Remove (Servers page)

The **Remove** button on a server asks for confirmation and removes:

- the clients created by the app and their stored `.conf` files;
- the settings of that server (`wgpeer.srv_<iface>`);
- the firewall sections of that server created by the app
  (`wg_zone`… for the first server, `wg_<iface>_*` for the others).

The checkbox **Also delete the WireGuard interface** (pre-checked for the first
server and for interfaces created by the app) controls whether the interface is
removed too. When the interface is kept, the peers created by hand stay.

Firewall sections **not created by the app** (e.g. a hand-made `wg` zone) are
left untouched and reported in a warning.

> A new setup generates a **new server key**: every client must be recreated.

### Uninstalling the package

```sh
apk del luci-i18n-wgpeer-it luci-app-wgpeer
```

Uninstalling does **not** remove the WireGuard interface or the firewall rules:
the server keeps working and can still be managed from Network → Interfaces.
For a full cleanup run **Remove** first, then:

```sh
rm -f /etc/config/wgpeer
rm -rf /etc/wireguard/clients
```

---

## 16. FAQ

**Can I use the app with a `wg0` made by hand or with `wg-peer.sh`?**
Yes, see [§6](#6-adopting-an-existing-wireguard-server). The interface is adopted
without changing its key, addresses or existing firewall sections.

**Can I have more than one server?**
Yes. Every WireGuard interface is listed on the Servers page; each one has its
own endpoint, client defaults and firewall sections (`wg_<iface>_*`), while the
first server keeps the legacy `wg_zone` names. Client names are unique across
all servers.

**Can I change the subnet after setup?**
Not from the app: it would require renumbering every client. Use "Remove
everything" and set up again, or edit the interface and peers by hand.

**What happens to connected clients when I add one?**
Nothing: the new peer is added live with `wg set`, the interface is not
restarted. Server changes (Save & Apply) do run `network reload` and
`firewall reload`.

**Does the QR code go through the Internet?**
No. The QR is rendered in the browser by LuCI's `uqr` library; the `.conf`
only travels from the router to the browser.

**Why can't names contain dashes or spaces?**
The name becomes the UCI section name `wgpeer_<name>`, and UCI only accepts
`[A-Za-z0-9_]`.

**IPv6 inside the VPN?**
Not yet: the VPN only assigns IPv4 addresses. In full tunnel `::/0` is still
part of AllowedIPs so that IPv6 traffic does not leak outside the tunnel.
