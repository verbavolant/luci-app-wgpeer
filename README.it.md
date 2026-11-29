# luci-app-wgpeer

🇬🇧 [English](README.md) · 🇮🇹 **Italiano**

Configuratore dei peer WireGuard per LuCI (OpenWrt 25.12): crea server road-warrior
con le loro regole firewall e gestisce i peer di tutte le interfacce WireGuard del
router, con QR code in pochi clic.

- Frontend: viste JavaScript LuCI (`htdocs/luci-static/resources/view/wgpeer/`)
- Backend: modulo rpcd in ucode (`/usr/share/rpcd/ucode/wgpeer.uc`), oggetto ubus `luci.wgpeer`
- QR code generato nel browser con `luci-lib-uqr`, nessuna dipendenza da `qrencode`
- Menu: **VPN → WireGuard** (pagine *Servers* e *Clients*)

📖 **Guida completa:** 🇬🇧 [English](docs/HOWTO.md) · 🇮🇹 [Italiano](docs/HOWTO.it.md)
– installazione, compilazione, setup, client e import sui dispositivi, sicurezza,
API ubus, risoluzione dei problemi.

## Installazione

### 1. Installazione manuale (consigliata, senza compilare)

L'app è fatta solo di file di testo (ucode, JavaScript, JSON): basta copiarli da
un clone del repository. Da Linux/macOS o da Git Bash su Windows:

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

Rientra in LuCI e apri **VPN → WireGuard**.
Con la copia manuale l'interfaccia è solo in inglese (la traduzione italiana
richiede l'apk) e i file non sono tracciati da `apk`: per aggiornarli e
rimuoverli vedi la [guida](docs/HOWTO.it.md#31-installazione-manuale-consigliata-senza-compilare).

### 2. Pacchetto apk

Il pacchetto è indipendente dall'architettura (`PKGARCH:=all`).

```sh
# sul router
apk add --allow-untrusted ./luci-app-wgpeer-*.apk
apk add --allow-untrusted ./luci-i18n-wgpeer-it-*.apk   # traduzione italiana (opzionale)
```

`--allow-untrusted` serve solo per pacchetti compilati in proprio e non firmati
con la chiave della propria build. Le dipendenze (`luci-base`, `luci-proto-wireguard`,
`wireguard-tools`, `kmod-wireguard`, `rpcd-mod-ucode`, `luci-lib-uqr`) vengono
installate da `apk` se mancano.

#### Compilazione con l'SDK 25.12

```sh
# SDK di qualsiasi target 25.12 (il pacchetto è arch "all")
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

Istruzioni passo passo (macchina di build, download dell'SDK): [guida §4](docs/HOWTO.it.md#4-compilare-il-pacchetto-apk).

## Flusso d'uso

```
VPN → WireGuard → Servers
┌──────────────────────────────────────────────────────────────┐
│ Servers                                                      │
│ Interface  Port   Address       Clients  Endpoint    Firewall│
│ wg0        51820  10.66.66.1/24  2       casa…       zone wg0│
│ wg1        51822  10.50.0.2/24   1       not set     zone wg │
│                                        [ New server ]        │
│ Selected server: wg0                                         │
│   UDP port         [51820        ]                           │
│   Public endpoint  [casa.example.org]  ← da /etc/config/ddns │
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
│ New client   Name [phone_marco      ] [ Create ]             │
│                                                              │
│ Name         IP           Latest handshake  Received / Sent  │
│ phone_marco  10.66.66.2   12s ago           1.20 MB / 340 KB │ [Remove]
│ laptop       10.66.66.3   never             0 B / 0 B        │ [Show again] [Remove]
│ macbook      10.66.66.9   3m 2s ago         …                │ manual
└──────────────────────────────────────────────────────────────┘
          │ Create
          ▼
┌─────────── Client configuration: phone_marco ────────────────┐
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

Con il pacchetto `luci-i18n-wgpeer-it` installato e LuCI in italiano, le
etichette compaiono tradotte.

## Cosa viene scritto nella configurazione

| Dove | Sezione | Contenuto |
|---|---|---|
| `network` | `<iface>` (`interface`, `proto wireguard`) | chiave privata del **server**, `listen_port`, `addresses <subnet>.1/24` |
| `network` | `wgpeer_<nome>` (`wireguard_<iface>`) | `description`, `public_key`, `preshared_key`, `allowed_ips <ip>/32` (nomi unici tra i server) |
| `firewall` | `wg_zone` | primo server: zona `wg` (input ACCEPT, output ACCEPT, forward REJECT) |
| `firewall` | `wg_to_lan`, `wg_to_wan` | primo server: forwarding dalla zona VPN a `lan` / `wan` |
| `firewall` | `wg_allow` | primo server: regola `Allow-WireGuard` (WAN, UDP, porta) |
| `firewall` | `wg_<iface>_zone`, `wg_<iface>_to_lan`, `wg_<iface>_to_wan`, `wg_<iface>_allow` | stesse sezioni per ogni altro server (zona `wg_<iface>`) |
| `wgpeer` | `main` | primo server, storico: endpoint, tunnel full/split, DNS, keepalive, `keep_configs` (tenuto allineato) |
| `wgpeer` | `srv_<iface>` (`server`) | endpoint, tunnel, DNS, keepalive, `keep_configs`, flag firewall e `created` del singolo server |
| file | `/etc/wireguard/clients/<nome>.conf` | solo se "Keep client configurations" è attivo, permessi 600 |

Le modifiche al server vengono applicate con `uci commit` + `ubus call network reload`
e `/etc/init.d/firewall reload` (niente riavvio completo della rete).
Aggiungere o rimuovere un client aggiorna UCI e applica il peer all'interfaccia
attiva con `wg set`, senza riavviarla: gli altri client restano collegati.

## Sicurezza

- La chiave privata del client **non viene mai scritta** in `/etc/config/network`:
  resta in memoria nel backend e finisce solo nel `.conf` restituito al browser.
- Chiave privata e PSK arrivano a `wg pubkey` / `wg set` su stdin, mai come argomento.
- Tutti i parametri sono validati (nomi `[A-Za-z0-9_]`, interfaccia max 11 caratteri,
  porta, subnet /24, host, IP DNS, chiavi) prima di qualsiasi uso; i comandi esterni
  (`wg genkey|genpsk|pubkey|set|show <iface> dump`, `/etc/init.d/firewall reload`,
  `ifup <iface>`) hanno solo argomenti fissi o validati.
- ACL minime: lettura di `network` e `firewall`, chiamate a `luci.wgpeer`.
  `get_config` (che restituisce una chiave privata) richiede il permesso di scrittura.

## Compatibilità con peer creati a mano o con wg-peer.sh

- Tutte le interfacce WireGuard sono elencate nella pagina Servers. Se l'interfaccia
  esiste già (es. un `wg0` creato a mano) non viene ricreata: "Save & Apply" la
  **adotta**, aggiornando impostazioni, default dei client e le sezioni firewall
  create dall'app. La chiave del server non cambia.
- Il primo server configurato dall'app mantiene i nomi storici delle sezioni firewall
  (`wg_zone`, `wg_to_lan`, `wg_to_wan`, `wg_allow`); ogni altro server usa
  `wg_<iface>_*`. Le installazioni esistenti non richiedono migrazioni: `wgpeer.main`
  resta il fallback per la sua interfaccia finché non si salva una volta dalle impostazioni.
- Le sezioni firewall equivalenti già presenti (una zona che contiene l'interfaccia,
  forwarding `→ lan/wan`, una regola WAN che accetta la porta UDP) vengono riusate
  e **mai modificate**; le sezioni a nome fisso vengono create solo per ciò che manca.
  Se si disattiva un forwarding che esiste in una sezione non gestita, viene mostrato un avviso.
- I peer `wireguard_<iface>` non creati dall'app (anonimi o con altro nome) compaiono
  nella tabella come *manual*, con handshake e traffico; i loro indirizzi vengono
  considerati occupati quando si assegna il prossimo IP libero. Non vengono rimossi
  singolarmente dall'app (si gestiscono da Rete → Interfacce); rimuovendo i dati
  dell'app restano, eliminando l'interfaccia vengono rimossi anche loro.
- I nomi dei client sono unici tra tutti i server: lo stesso nome non può essere usato
  su due interfacce. Un nuovo client si può creare solo su un server con endpoint pubblico.

## Metodi ubus

| Metodo | Parametri | Risposta |
|---|---|---|
| `defaults` | — | valori proposti (iface, port, subnet, endpoint da ddns, lan_ip, dns, …) |
| `status` | `iface?` | `configured`, `managed`, `main`, `up`, `port`, `address`, `public_key`, `peers`, `firewall{zone,to_lan,to_wan,allow}`, impostazioni |
| `list_servers` | — | `{ main, servers[{ iface, main, up, port, address, subnet, public_key, peers, managed_peers, endpoint, tunnel, dns, keepalive, keep_configs, fwd_lan, fwd_wan, created, firewall{…} }] }` |
| `setup` | `iface, port, subnet, endpoint, fwd_lan, fwd_wan, tunnel, dns, keepalive, keep_configs` | `{ result: created\|updated, iface, public_key, warnings[] }` |
| `set_server` | `iface, port, endpoint, fwd_lan, fwd_wan, tunnel, dns, keepalive, keep_configs` | `{ iface, public_key, warnings[] }` |
| `teardown` | `iface, confirm: true, delete_iface?` | `{ removed{iface,peers,firewall[],configs,settings}, kept[] }` |
| `list_peers` | `iface` | `{ now, iface, server{endpoint,tunnel,dns,keepalive,keep_configs}, peers[{ section, name, description, ip, public_key, endpoint, latest_handshake, rx, tx, managed, has_conf }] }` |
| `add_peer` | `iface, name` | `{ name, section, ip, conf, saved }` |
| `remove_peer` | `iface, name` | `{ removed, conf_deleted }` |
| `get_config` | `iface, name` | `{ conf }` oppure errore `ENOENT` |

Gli errori sono restituiti come `{ "error": "EINVAL|EEXIST|ENOENT|ENOSPC|EIO", "message": "…" }`.

Esempio:

```sh
ubus call luci.wgpeer add_peer '{"iface":"wg0","name":"phone_marco"}'
```

## Test

`tests/test-ubus.sh` gira sul router e verifica: setup (anche idempotenza), sezioni
firewall e ruleset `fw4 print`, due client con IP `.2` e `.3` attivi in `wg show`,
assenza di chiavi private dei client in `uci show network` e in tutto `/etc/config`,
permessi 600 dei `.conf`, validazione dei nomi, rimozione e riuso dell'IP,
`list_servers`/`set_server`, un secondo server con sezioni firewall proprie e nomi
unici, e i due modi di teardown (interfaccia conservata o eliminata).

```sh
# in una VM pulita
sh test-ubus.sh                       # wg0, 51820, 10.66.66.0/24
# su un router senza un server gestito dall'app
sh test-ubus.sh wgtest 51899 10.99.99
```

`tests/qemu-run.sh` (host Linux con QEMU) scarica OpenWrt 25.12 x86_64, avvia la VM,
installa le dipendenze e il pacchetto ed esegue la suite:

```sh
tests/qemu-run.sh bin/packages/*/luci/luci-app-wgpeer-*.apk
```

## Licenza

Apache-2.0
