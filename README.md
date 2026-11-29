# luci-app-wgpeer

🇬🇧 **English** · 🇮🇹 [Italiano](README.it.md)

WireGuard peer configurator for LuCI (OpenWrt 25.12): creates road-warrior
servers with their firewall rules, and manages the peers of every WireGuard
interface on the router, with QR codes in a few clicks.

- Frontend: LuCI JavaScript views (`htdocs/luci-static/resources/view/wgpeer/`)
- Backend: rpcd ucode module (`/usr/share/rpcd/ucode/wgpeer.uc`), ubus object `luci.wgpeer`
- QR code rendered in the browser with `luci-lib-uqr`, no dependency on `qrencode`
- Menu: **VPN → WireGuard** (*Servers* and *Clients* pages)

📖 **Full guide:** 🇬🇧 [English](docs/HOWTO.md) · 🇮🇹 [Italiano](docs/HOWTO.it.md)
– installation, building, setup, clients and importing on devices, security,
ubus API, troubleshooting.

## Installation

### 1. Manual installation (recommended, no build needed)

The app is made only of text files (ucode, JavaScript, JSON): copy them from a
clone of the repository. From Linux/macOS or Git Bash on Windows:

```sh
git clone https://github.com/verbavolant/luci-app-wgpeer.git
cd luci-app-wgpeer
R=root@192.168.1.1

ssh $R 'apk update && apk add luci-proto-wireguard wireguard-tools kmod-wireguard rpcd-mod-ucode luci-lib-uqr'
tar -C root --owner=0 --group=0 -cf - usr | ssh $R 'tar -C / -xf -'
tar -C htdocs --owner=0 --group=0 -cf - luci-static | ssh $R 'tar -C /www -xf -'
ssh $R 'rm -f /tmp/luci-indexcache.*; rm -rf /tmp/luci-modulecache/; /etc/init.d/rpcd restart'
ssh $R 'ubus -v list luci.wgpeer'
```

Log back into LuCI and open **VPN → WireGuard**.
With the manual copy the UI is in English only (the Italian translation needs
the apk) and the files are not tracked by `apk`: see the
[guide](docs/HOWTO.md#31-manual-installation-recommended-no-build-needed) for updating and removing them.

### 2. apk package

The package is architecture independent (`PKGARCH:=all`).

```sh
# on the router
apk add --allow-untrusted ./luci-app-wgpeer-*.apk
apk add --allow-untrusted ./luci-i18n-wgpeer-it-*.apk   # Italian translation (optional)
```

`--allow-untrusted` is only needed for self-built packages not signed with the
key of your build. The dependencies (`luci-base`, `luci-proto-wireguard`,
`wireguard-tools`, `kmod-wireguard`, `rpcd-mod-ucode`, `luci-lib-uqr`) are
installed by `apk` when missing.

#### Building with the 25.12 SDK

```sh
# SDK of any 25.12 target (the package is arch "all")
tar xf openwrt-sdk-25.12.*-x86-64_gcc-*_musl.Linux-x86_64.tar.zst
cd openwrt-sdk-25.12.*
./scripts/feeds update base luci
./scripts/feeds install luci-base
git clone https://github.com/verbavolant/luci-app-wgpeer.git feeds/luci/applications/luci-app-wgpeer
./scripts/feeds update -i luci
./scripts/feeds install luci-app-wgpeer
make defconfig
make package/luci-app-wgpeer/compile V=s
ls bin/packages/*/luci/luci-app-wgpeer-*.apk bin/packages/*/luci/luci-i18n-wgpeer-it-*.apk
```

Step by step instructions (build machine, SDK download): [guide §4](docs/HOWTO.md#4-building-the-apk-package).

## Workflow

```
VPN → WireGuard → Servers
┌──────────────────────────────────────────────────────────────┐
│ Servers                                                      │
│ Interface  Port   Address       Clients  Endpoint    Firewall│
│ wg0        51820  10.66.66.1/24  2       home…       zone wg0│
│ wg1        51822  10.50.0.2/24   1       not set     zone wg │
│                                        [ New server ]        │
│ Selected server: wg0                                         │
│   UDP port         [51820        ]                           │
│   Public endpoint  [home.example.org]  ← from /etc/config/ddns│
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

VPN → WireGuard → Clients
┌──────────────────────────────────────────────────────────────┐
│ Server  [wg0 — 10.66.66.0/24 (2) ▾]                          │
│ New client   Name [phone_alice      ] [ Create ]             │
│                                                              │
│ Name         IP           Latest handshake  Received / Sent  │
│ phone_alice  10.66.66.2   12s ago           1.20 MB / 340 KB │ [Remove]
│ laptop       10.66.66.3   never             0 B / 0 B        │ [Show again] [Remove]
│ macbook      10.66.66.9   3m 2s ago         …                │ manual
└──────────────────────────────────────────────────────────────┘
          │ Create
          ▼
┌─────────── Client configuration: phone_alice ────────────────┐
│ ⚠ This configuration is shown only once …                    │
│                 ██████████████                               │
│                 ██  QR code ██                               │
│                 ██████████████                               │
│ [Interface]                                                  │
│ PrivateKey = …                                               │
│ Address = 10.66.66.2/32                                      │
│ DNS = 192.168.1.1                                            │
│ [Peer] …                                                     │
│              [ Download .conf ] [ Copy ] [ Close ]           │
└──────────────────────────────────────────────────────────────┘
```

## What is written to the configuration

| Where | Section | Content |
|---|---|---|
| `network` | `<iface>` (`interface`, `proto wireguard`) | **server** private key, `listen_port`, `addresses <subnet>.1/24` |
| `network` | `wgpeer_<name>` (`wireguard_<iface>`) | `description`, `public_key`, `preshared_key`, `allowed_ips <ip>/32` (names are unique across servers) |
| `firewall` | `wg_zone` | first server: zone `wg` (input ACCEPT, output ACCEPT, forward REJECT) |
| `firewall` | `wg_to_lan`, `wg_to_wan` | first server: forwarding from the VPN zone to `lan` / `wan` |
| `firewall` | `wg_allow` | first server: rule `Allow-WireGuard` (WAN, UDP, port) |
| `firewall` | `wg_<iface>_zone`, `wg_<iface>_to_lan`, `wg_<iface>_to_wan`, `wg_<iface>_allow` | same sections for every other server (zone named `wg_<iface>`) |
| `wgpeer` | `main` | first server, legacy: endpoint, full/split tunnel, DNS, keepalive, `keep_configs` (kept in sync) |
| `wgpeer` | `srv_<iface>` (`server`) | per-server endpoint, tunnel, DNS, keepalive, `keep_configs`, firewall flags, `created` |
| file | `/etc/wireguard/clients/<name>.conf` | only when "Keep client configurations" is on, mode 600 |

Server changes are applied with `uci commit` + `ubus call network reload` and
`/etc/init.d/firewall reload` (no full network restart).
Adding or removing a client updates UCI and applies the peer to the running
interface with `wg set`, without restarting it: the other clients stay connected.

## Security

- The client private key is **never written** to `/etc/config/network`:
  it stays in the backend memory and only ends up in the `.conf` returned to the browser.
- Private key and PSK reach `wg pubkey` / `wg set` through stdin, never as arguments.
- Every parameter is validated (names `[A-Za-z0-9_]`, interface max 11 characters,
  port, /24 subnet, host, DNS IPs, keys) before any use; external commands
  (`wg genkey|genpsk|pubkey|set|show <iface> dump`, `/etc/init.d/firewall reload`,
  `ifup <iface>`) only get fixed or validated arguments.
- Minimal ACL: read access to `network` and `firewall`, calls to `luci.wgpeer`.
  `get_config` (which returns a private key) requires the write permission.

## Compatibility with peers created by hand or with wg-peer.sh

- Every WireGuard interface is listed on the Servers page. If an interface
  already exists (e.g. a hand-made `wg0`) it is not recreated: "Save & Apply"
  **adopts** it, updating its settings, its client defaults and the firewall
  sections created by the app. The server key does not change.
- The first server configured by the app keeps the legacy firewall section names
  (`wg_zone`, `wg_to_lan`, `wg_to_wan`, `wg_allow`); every other server gets
  `wg_<iface>_*`. Existing installations need no migration: `wgpeer.main` stays
  the fallback for its interface until the settings are saved once.
- Equivalent firewall sections already present (a zone containing the interface,
  `→ lan/wan` forwardings, a WAN rule accepting the UDP port) are reused and
  **never modified**; the fixed-name sections are created only for what is missing.
  Disabling a forwarding that lives in an unmanaged section shows a warning.
- `wireguard_<iface>` peers not created by the app (anonymous or named
  differently) show up in the table as *manual*, with handshake and traffic;
  their addresses count as taken when the next free IP is assigned. The app does
  not remove them one by one (manage them from Network → Interfaces); removing
  the app data keeps them, deleting the interface removes them too.
- Client names are unique across all servers: the same name cannot be used on
  two interfaces. A new client can only be created on a server with a public
  endpoint configured.

## ubus methods

| Method | Parameters | Response |
|---|---|---|
| `defaults` | — | suggested values (iface, port, subnet, endpoint from ddns, lan_ip, dns, …) |
| `status` | `iface?` | `configured`, `managed`, `main`, `up`, `port`, `address`, `public_key`, `peers`, `firewall{zone,to_lan,to_wan,allow}`, settings |
| `list_servers` | — | `{ main, servers[{ iface, main, up, port, address, subnet, public_key, peers, managed_peers, endpoint, tunnel, dns, keepalive, keep_configs, fwd_lan, fwd_wan, created, firewall{…} }] }` |
| `setup` | `iface, port, subnet, endpoint, fwd_lan, fwd_wan, tunnel, dns, keepalive, keep_configs` | `{ result: created\|updated, iface, public_key, warnings[] }` |
| `set_server` | `iface, port, endpoint, fwd_lan, fwd_wan, tunnel, dns, keepalive, keep_configs` | `{ iface, public_key, warnings[] }` |
| `teardown` | `iface, confirm: true, delete_iface?` | `{ removed{iface,peers,firewall[],configs,settings}, kept[] }` |
| `list_peers` | `iface` | `{ now, iface, server{endpoint,tunnel,dns,keepalive,keep_configs}, peers[{ section, name, description, ip, public_key, endpoint, latest_handshake, rx, tx, managed, has_conf }] }` |
| `add_peer` | `iface, name` | `{ name, section, ip, conf, saved }` |
| `remove_peer` | `iface, name` | `{ removed, conf_deleted }` |
| `get_config` | `iface, name` | `{ conf }` or error `ENOENT` |

Errors are returned as `{ "error": "EINVAL|EEXIST|ENOENT|ENOSPC|EIO", "message": "…" }`.

Example:

```sh
ubus call luci.wgpeer add_peer '{"iface":"wg0","name":"phone_alice"}'
```

## Tests

`tests/test-ubus.sh` runs on the router and checks: setup (including
idempotency), firewall sections and the `fw4 print` ruleset, two clients with
IPs `.2` and `.3` active in `wg show`, no client private key in
`uci show network` nor anywhere in `/etc/config`, mode 600 for the `.conf`
files, name validation, removal and IP reuse, `list_servers`/`set_server`, a
second server with its own firewall sections and unique client names, and the
two teardown modes (keep or delete the interface).

```sh
# in a clean VM
sh test-ubus.sh                       # wg0, 51820, 10.66.66.0/24
# on a router without a server managed by the app
sh test-ubus.sh wgtest 51899 10.99.99
```

`tests/qemu-run.sh` (Linux host with QEMU) downloads OpenWrt 25.12 x86_64,
boots the VM, installs the dependencies and the package and runs the suite:

```sh
tests/qemu-run.sh bin/packages/*/luci/luci-app-wgpeer-*.apk
```

## License

Apache-2.0
