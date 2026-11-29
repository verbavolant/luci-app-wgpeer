# HOWTO – luci-app-wgpeer

🇬🇧 [English](HOWTO.md) · 🇮🇹 **Italiano**

Guida completa a **luci-app-wgpeer**, il configuratore WireGuard "road warrior"
per LuCI su OpenWrt 25.12: dalla compilazione del pacchetto al primo client
collegato dal telefono, fino alla risoluzione dei problemi.

---

## Indice

1. [Cos'è e cosa fa](#1-cosè-e-cosa-fa)
2. [Requisiti](#2-requisiti)
3. [Installare sul router](#3-installare-sul-router)
4. [Compilare il pacchetto apk](#4-compilare-il-pacchetto-apk)
5. [Prima configurazione del server](#5-prima-configurazione-del-server)
6. [Adottare un server WireGuard già esistente](#6-adottare-un-server-wireguard-già-esistente)
7. [Gestire i client](#7-gestire-i-client)
8. [Importare la configurazione sui dispositivi](#8-importare-la-configurazione-sui-dispositivi)
9. [Full tunnel o split tunnel](#9-full-tunnel-o-split-tunnel)
10. [Cosa viene scritto nel sistema](#10-cosa-viene-scritto-nel-sistema)
11. [Sicurezza](#11-sicurezza)
12. [Usare l'API ubus da riga di comando](#12-usare-lapi-ubus-da-riga-di-comando)
13. [Risoluzione dei problemi](#13-risoluzione-dei-problemi)
14. [Test](#14-test)
15. [Rimuovere tutto o disinstallare](#15-rimuovere-tutto-o-disinstallare)
16. [FAQ](#16-faq)

---

## 1. Cos'è e cosa fa

Un server WireGuard "road warrior" permette a telefoni e portatili fuori casa di
entrare nella rete di casa (o di navigare passando da casa) in modo cifrato.
Configurarlo a mano su OpenWrt richiede di: creare l'interfaccia, generare le
chiavi, creare una zona firewall, i forwarding, aprire la porta UDP sulla WAN,
creare un peer per ogni client con il suo IP, scrivere a mano il `.conf` del
client e trasformarlo in QR code.

luci-app-wgpeer fa tutto questo da due pagine in **VPN → WireGuard**:

| Pagina | Cosa fa |
|---|---|
| **Servers** | Tutte le interfacce WireGuard del router: stato, endpoint, default dei client, stato del firewall; creazione di un nuovo server, adozione di uno esistente, rimozione dei dati dell'app |
| **Clients** | Selettore del server; elenco client con IP, ultimo handshake e traffico (aggiornato ogni 5 s); creazione di un client con il solo nome → QR code e `.conf` pronti |

Architettura:

```
Browser (LuCI JS)                       Router
┌────────────────────────┐   ubus/rpc   ┌─────────────────────────────────────┐
│ view/wgpeer/servers.js │ ───────────► │ rpcd + rpcd-mod-ucode                │
│ view/wgpeer/clients.js │              │   /usr/share/rpcd/ucode/wgpeer.uc    │
│   QR: luci-lib-uqr     │ ◄─────────── │   oggetto luci.wgpeer                │
└────────────────────────┘     JSON     │     ├─ uci: network, firewall, wgpeer│
                                        │     ├─ wg genkey/genpsk/pubkey/set   │
                                        │     └─ network reload / fw reload    │
                                        └─────────────────────────────────────┘
```

Il QR code viene generato **nel browser**: la configurazione del client viaggia
una sola volta dal router al browser nella risposta di `add_peer`.

---

## 2. Requisiti

**Router**

- OpenWrt **25.12.x** (gestore pacchetti `apk`, firewall4/nftables, LuCI JavaScript)
- Pacchetti (installati automaticamente come dipendenze):
  `luci-base`, `luci-proto-wireguard`, `wireguard-tools`, `kmod-wireguard`,
  `rpcd-mod-ucode`, `luci-lib-uqr`
- Un indirizzo pubblico raggiungibile: IP pubblico statico, oppure un nome
  DNS dinamico (consigliato `luci-app-ddns`; l'app propone in automatico il
  `lookup_host` della prima sezione DDNS abilitata)

**Rete**

- La porta UDP scelta (default **51820**) deve arrivare al router dalla WAN.
  Se il router è dietro un altro router/modem, serve un port forwarding UDP verso
  di lui. Se il provider usa **CGNAT** (nessun IP pubblico) un server road
  warrior non è raggiungibile: serve un IP pubblico o un VPS di appoggio.

**Per compilare un apk (facoltativo, vedi [§4](#4-compilare-il-pacchetto-apk))**

- Una macchina Linux x86_64 (anche un container LXC o WSL2) con l'SDK OpenWrt 25.12.

---

## 3. Installare sul router

### 3.1 Installazione manuale (consigliata, senza compilare)

L'app è fatta solo di file di testo (ucode, JavaScript, JSON), quindi si può
copiare direttamente da un clone del repository: niente SDK e niente
compilazione. È il modo più rapido per installarla. Da una
macchina Linux/macOS o da Git Bash su Windows:

```sh
git clone https://github.com/verbavolant/luci-app-wgpeer.git
cd luci-app-wgpeer
R=root@192.168.1.1

# dipendenze
ssh $R 'apk update && apk add luci-proto-wireguard wireguard-tools kmod-wireguard rpcd-mod-ucode luci-lib-uqr'

# backend, ACL, menu (etc/config/wgpeer è escluso per non sovrascrivere le
# impostazioni esistenti; il backend lo crea se manca)
tar -C root --owner=0 --group=0 -cf - usr | ssh $R 'tar -C / -xf -'
# viste web
tar -C htdocs --owner=0 --group=0 -cf - luci-static | ssh $R 'tar -C /www -xf -'

ssh $R 'rm -f /tmp/luci-indexcache.*; rm -rf /tmp/luci-modulecache/; /etc/init.d/rpcd restart'

# verifica
ssh $R 'ubus -v list luci.wgpeer'
```

Poi rientra in LuCI: l'app è in **VPN → WireGuard**.

Differenze rispetto all'apk:

| | apk | copia manuale |
|---|---|---|
| dipendenze | risolte automaticamente | installate a mano (primo comando) |
| traduzione italiana | pacchetto `luci-i18n-wgpeer-it` | non disponibile: il `.po` va compilato in `.lmo` con `po2lmo` (SDK); l'interfaccia resta in inglese |
| aggiornamenti | `apk add` della nuova versione | ripetere la copia |
| disinstallazione | `apk del` | rimuovere i file a mano (sotto) |
| visibile in `apk info` | sì | no |

Rimozione manuale:

```sh
rm -f /usr/share/rpcd/ucode/wgpeer.uc \
      /usr/share/rpcd/acl.d/luci-app-wgpeer.json \
      /usr/share/luci/menu.d/luci-app-wgpeer.json
rm -rf /www/luci-static/resources/view/wgpeer
rm -f /tmp/luci-indexcache.*; rm -rf /tmp/luci-modulecache/; /etc/init.d/rpcd restart
```

### 3.2 Installare un pacchetto apk

Se hai compilato il pacchetto (vedi [§4](#4-compilare-il-pacchetto-apk)) o lo hai scaricato:

```sh
scp -O luci-app-wgpeer-*.apk luci-i18n-wgpeer-it-*.apk root@192.168.1.1:/tmp/
ssh root@192.168.1.1

apk update                                   # per risolvere le dipendenze
apk add --allow-untrusted /tmp/luci-app-wgpeer-*.apk
apk add --allow-untrusted /tmp/luci-i18n-wgpeer-it-*.apk   # italiano, opzionale
```

- `--allow-untrusted` è necessario perché il pacchetto non è firmato con la
  chiave dei repository ufficiali.
- `scp -O` usa il vecchio protocollo scp, compatibile con dropbear senza sftp-server.
- Lo script di post-installazione svuota la cache di LuCI e ricarica rpcd.
  Se il menu non compare, esci e rientra in LuCI oppure esegui
  `/etc/init.d/rpcd restart` (chiude le sessioni LuCI aperte).

Verifica:

```sh
ubus -v list luci.wgpeer
ubus call luci.wgpeer defaults
```

---

## 4. Compilare il pacchetto apk

Il pacchetto non contiene codice compilato (`LUCI_PKGARCH:=all`): va bene l'SDK
di **qualunque** target 25.12, l'`.apk` risultante si installa su qualsiasi router.

### 4.1 Preparare la macchina di build (Debian 12 / Ubuntu 24.04)

```sh
apt update
apt install -y build-essential clang flex bison g++ gawk gcc-multilib g++-multilib \
  gettext git libncurses-dev libssl-dev python3-setuptools rsync swig unzip \
  zlib1g-dev file wget zstd
```

> In un container LXC su Proxmox bastano 2 core, 2 GB di RAM e 10 GB di disco.
> Non compilare come root se puoi evitarlo; se lo fai, esporta `FORCE_UNSAFE_CONFIGURE=1`.

### 4.2 Scaricare l'SDK

```sh
VER=25.12.6
BASE=https://downloads.openwrt.org/releases/$VER/targets/x86/64
SDK=$(wget -qO- $BASE/ | grep -o 'openwrt-sdk-[^"]*\.tar\.zst' | head -1)
wget $BASE/$SDK
tar xf $SDK
cd ${SDK%.tar.zst}
```

### 4.3 Aggiungere il pacchetto al feed luci e compilare

```sh
./scripts/feeds update base luci
./scripts/feeds install luci-base

git clone https://github.com/verbavolant/luci-app-wgpeer.git feeds/luci/applications/luci-app-wgpeer
./scripts/feeds update -i luci
./scripts/feeds install luci-app-wgpeer

make defconfig
make package/luci-app-wgpeer/compile V=s -j$(nproc)
```

La prima compilazione richiede 10–20 minuti (vengono costruiti gli strumenti host
come `po2lmo`); le successive pochi secondi.

Risultato:

```sh
find bin/ -name 'luci-*wgpeer*.apk'
# bin/packages/x86_64/luci/luci-app-wgpeer-<ver>.apk
# bin/packages/x86_64/luci/luci-i18n-wgpeer-it-<ver>.apk
```

Il Makefile include `../../luci.mk`, per questo il pacchetto deve stare
dentro `feeds/luci/applications/`: non funziona se copiato in `package/`.

### 4.4 Ricompilare dopo una modifica

```sh
cd feeds/luci/applications/luci-app-wgpeer && git pull && cd -
make package/luci-app-wgpeer/{clean,compile} V=s
```

---

## 5. Prima configurazione del server

Apri **VPN → WireGuard → Servers** e premi **New server** (se il router non
ha ancora un'interfaccia WireGuard lo stesso form è linkato dall'elenco vuoto).

```
┌──────────────────────────────────────────────────────────────┐
│ Nuovo server WireGuard                                       │
│   Interface name   [wg0          ]                           │
│   UDP port         [51820        ]                           │
│   VPN subnet       [10.66.66.0/24]  router = 10.66.66.1      │
│   Public endpoint  [casa.example.org]                        │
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

| Campo | Significato | Consiglio |
|---|---|---|
| Interface name | Nome dell'interfaccia OpenWrt (max 11 caratteri, lettere/cifre/_) | `wg0` |
| UDP port | Porta in ascolto sulla WAN | `51820`, oppure una porta alta qualsiasi |
| VPN subnet | Rete /24 interna alla VPN, il router prende `.1`, i client `.2`, `.3`, … | una rete privata non usata altrove, **diversa dalla LAN** e dalle reti tipiche degli hotspot (evita 192.168.0.0/24 e 192.168.1.0/24) |
| Public endpoint | Nome DNS o IP pubblico che i client useranno | il nome DDNS |
| Allow clients to reach the LAN | forwarding `wg → lan` | attivo per accedere a NAS, stampanti, ecc. |
| Allow clients to reach the Internet | forwarding `wg → wan` | attivo per il full tunnel |
| Routing | full tunnel o split tunnel, vedi [§9](#9-full-tunnel-o-split-tunnel) | full tunnel |
| DNS servers | DNS scritti nel `.conf` del client | l'IP LAN del router (proposto in automatico) |
| Persistent keepalive | secondi tra i pacchetti di keepalive del client | `25`, tiene aperto il NAT del telefono |
| Keep client configurations | salva i `.conf` sul router per poterli rivedere | spento, vedi [§11](#11-sicurezza) |

Premi **Save & Apply**. Il backend:

1. genera la chiave privata del server sul router (`wg genkey`);
2. crea `network.wg0` (`proto wireguard`, `listen_port`, `addresses 10.66.66.1/24`);
3. crea le sezioni firewall `wg_zone`, `wg_to_lan`, `wg_to_wan`, `wg_allow`
   (il **primo** server usa questi nomi storici; ogni altro server usa
   `wg_<iface>_zone`, `wg_<iface>_to_lan`, `wg_<iface>_to_wan`, `wg_<iface>_allow`);
4. salva le impostazioni in `/etc/config/wgpeer` (`srv_wg0`, più la sezione storica `main`);
5. esegue `uci commit`, `ubus call network reload`, `/etc/init.d/firewall reload`.

Ricaricata la pagina, la tabella **Servers** mostra stato dell'interfaccia, chiave
pubblica, numero di client, endpoint e riepilogo del firewall. Il form sotto
modifica il server selezionato.

La pagina è **idempotente**: premendo di nuovo Save & Apply non viene rigenerata
la chiave né ricreata l'interfaccia; vengono aggiornati solo porta, endpoint,
checkbox del firewall e default dei client. Nome interfaccia e subnet diventano
in sola lettura.

> **Cambiare porta o endpoint** non aggiorna i `.conf` dei client già creati:
> sui dispositivi va modificato a mano il campo `Endpoint`, oppure i client vanno ricreati.

---

## 6. Adottare un server WireGuard già esistente

Se sul router esiste già un'interfaccia WireGuard (creata a mano, da LuCI o da
uno script come `wg-peer.sh`), la pagina Servers la elenca come qualsiasi altro
server, con il suo pulsante **Configure**.

Premendo Save & Apply l'interfaccia viene **adottata**:

- chiave privata, indirizzi e subnet **non vengono toccati**;
- viene aggiornata solo `listen_port` e vengono salvati endpoint e default dei client;
- per il firewall l'app cerca sezioni **equivalenti** già presenti e le riusa
  senza modificarle:

| Cosa serve | Considerato già presente se esiste… |
|---|---|
| zona | una zona qualsiasi che contiene l'interfaccia in `network` |
| forwarding verso LAN/WAN | una sezione `forwarding` con `src=<zona>` e `dest=lan`/`wan` |
| apertura porta | una `rule` con `src=wan`, `target=ACCEPT`, protocollo UDP e `dest_port` uguale alla porta |

Le sezioni a nome fisso vengono create **solo per ciò che manca**: il primo
server mantiene i nomi storici (`wg_zone`, …), ogni altro server ha il proprio
set `wg_<iface>_*`. Nel riquadro di stato le sezioni non create dall'app
appaiono come *present (not managed by this app)*.

Casi particolari:

- se togli la spunta a un forwarding che esiste in una sezione non gestita,
  l'app non la cancella e mostra un avviso;
- se cambi porta e la vecchia porta era aperta da una regola non gestita,
  l'app crea `wg_allow` per la nuova porta e avvisa che la vecchia resta aperta;
- i peer esistenti compaiono nella pagina Clients come **manual** (vedi [§7.5](#75-peer-creati-a-mano)).

---

## 7. Gestire i client

Apri **VPN → WireGuard → Clients** e scegli il server dal selettore **Server**
in alto.

```
┌──────────────────────────────────────────────────────────────┐
│ Server  [wg0 — 10.66.66.0/24 (2) ▾]                          │
│ New client   Name [phone_marco      ] [ Create ]             │
│                                                              │
│ Name         IP           Latest handshake  Received / Sent  │
│ phone_marco  10.66.66.2   12s ago           1.20 MB / 340 KB │ [Remove]
│ laptop       10.66.66.3   never             0 B / 0 B        │ [Show again] [Remove]
│ macbook      10.66.66.9   3m 2s ago         …                │ manual
└──────────────────────────────────────────────────────────────┘
```

L'elenco, gli handshake e il traffico sono letti dall'interfaccia selezionata;
la pagina si aggiorna ogni 5 secondi. Se il server non ha un endpoint pubblico
non si possono creare nuovi client (l'app mostra un avviso e un link alle sue
impostazioni); i peer esistenti restano elencati e rimovibili.

### 7.1 Creare un client

1. Scrivi un nome: solo lettere, cifre e `_`, max 32 caratteri
   (es. `phone_marco`, `laptop_ufficio`). Niente spazi, trattini o punti: il
   nome diventa la sezione UCI `network.wgpeer_<nome>`. I nomi sono unici tra
   tutti i server: lo stesso nome non può essere usato su due interfacce.
2. Premi **Create** (o Invio).

Il backend:

- sceglie il **primo IP libero** della subnet del server selezionato (saltando il
  router e gli IP di tutti i peer esistenti, anche quelli manuali);
- genera chiave privata, chiave pubblica e preshared key;
- scrive in UCI **solo** `description`, `public_key`, `preshared_key`, `allowed_ips`;
- applica il peer all'interfaccia attiva con `wg set` (senza riavviarla: gli
  altri client restano collegati);
- restituisce il `.conf` al browser.

### 7.2 La finestra della configurazione

Si apre una finestra con:

- il **QR code** da inquadrare con l'app WireGuard;
- il testo del `.conf`;
- **Download .conf** – scarica `<nome>.conf`;
- **Copy** – copia il testo negli appunti (funziona anche su LuCI in http).

Esempio di `.conf` generato:

```ini
[Interface]
PrivateKey = <chiave privata del client>
Address = 10.66.66.2/32
DNS = 192.168.1.1

[Peer]
PublicKey = <chiave pubblica del server>
PresharedKey = <psk>
AllowedIPs = 0.0.0.0/0, ::/0
Endpoint = casa.example.org:51820
PersistentKeepalive = 25
```

> Con **Keep client configurations** spento (default) la finestra avvisa che
> la configurazione è mostrata **una sola volta**: la chiave privata del client
> non esiste da nessun'altra parte. Se chiudi senza salvarla, rimuovi il client
> e creane uno nuovo.

### 7.3 Mostrare di nuovo una configurazione

Il pulsante **Show again** compare solo per i client il cui `.conf` è salvato
in `/etc/wireguard/clients/<nome>.conf`, cioè creati mentre l'opzione *Keep
client configurations on the router* era attiva. Attivare l'opzione dopo non
recupera i client già creati.

### 7.4 Rimuovere un client

**Remove** → conferma. Vengono rimossi la sezione UCI, il peer dall'interfaccia
attiva (`wg set … remove`) e l'eventuale `.conf` salvato. L'IP torna libero e
verrà riassegnato al prossimo client.

### 7.5 Peer creati a mano

I peer dell'interfaccia non creati dall'app (sezioni anonime o con nome diverso
da `wgpeer_*`) compaiono con l'etichetta **manual**: si vedono IP, handshake e
traffico, ma non si rimuovono dalla pagina Clients. Gestiscili da
**Network → Interfaces → wg0 → Peers**.

### 7.6 Leggere la tabella

- **Latest handshake**: WireGuard rinnova l'handshake ogni ~2 minuti mentre c'è
  traffico. "never" significa che il client non si è mai collegato da quando
  l'interfaccia è attiva. Un handshake recente è la prova che il tunnel funziona.
- **Received / Sent**: byte dal punto di vista del router, azzerati quando
  l'interfaccia si riavvia.
- La tabella si aggiorna da sola ogni 5 secondi.

---

## 8. Importare la configurazione sui dispositivi

| Dispositivo | App | Come |
|---|---|---|
| iPhone / iPad | WireGuard (App Store) | **+** → *Create from QR code* → inquadra |
| Android | WireGuard (Play Store / F-Droid) | **+** → *Scan from QR code* |
| macOS | WireGuard (Mac App Store) | *Import tunnel(s) from file* → `.conf` scaricato |
| Windows | WireGuard per Windows | *Import tunnel(s) from file* |
| Linux | `wireguard-tools` | copia in `/etc/wireguard/wg0.conf` (`chmod 600`), poi `wg-quick up wg0`; il campo `DNS` richiede `resolvconf`/`systemd-resolved` |

Per provare il collegamento dal telefono **disattiva il Wi-Fi** e usa la rete
mobile: dall'interno della LAN il test non è significativo (e con alcuni router
non funziona affatto senza NAT loopback).

Sul router, mentre il telefono si collega:

```sh
wg show wg0 latest-handshakes
wg show wg0 transfer
wg show wg0 endpoints
```

---

## 9. Full tunnel o split tunnel

| Modalità | `AllowedIPs` nel client | Effetto |
|---|---|---|
| **Full tunnel** | `0.0.0.0/0, ::/0` | tutto il traffico del dispositivo passa da casa: protegge sulle Wi-Fi pubbliche, si esce su Internet con l'IP di casa. Richiede *Allow clients to reach the Internet*. |
| **Split tunnel** | subnet LAN + subnet VPN (es. `192.168.1.0/24, 10.66.66.0/24`) | solo il traffico verso casa entra nel tunnel, la navigazione resta diretta. Consuma meno banda di casa. |

Note:

- la modalità vale per i client creati **dopo** averla impostata;
- in split tunnel, se nel `.conf` c'è come DNS l'IP LAN del router, le query DNS
  passano comunque dal tunnel (l'IP LAN è dentro gli AllowedIPs): è voluto;
- la rete VPN viene sempre servita via IPv4. `::/0` nel full tunnel serve a non
  far uscire traffico IPv6 fuori dal tunnel.

---

## 10. Cosa viene scritto nel sistema

### `/etc/config/network`

```
config interface 'wg0'
	option proto 'wireguard'
	option private_key '<chiave privata del SERVER>'
	option listen_port '51820'
	list addresses '10.66.66.1/24'

config wireguard_wg0 'wgpeer_phone_marco'
	option description 'phone_marco'
	option public_key '<chiave pubblica del client>'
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

Il nome della zona è `wg`; se esiste già una zona `wg` che non contiene
l'interfaccia, viene usato il nome dell'interfaccia. Questi nomi appartengono al
**primo** server (l'interfaccia in `wgpeer.main.iface`). Ogni altro server ha il
proprio set:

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

Se l'interfaccia è già in una zona, quella zona viene riusata e non viene creato
nulla; lo stesso vale per forwarding e regole WAN esistenti.

### `/etc/config/wgpeer`

```
config wgpeer 'main'
	option iface 'wg0'
	option endpoint 'casa.example.org'
	option tunnel 'full'
	list dns '192.168.1.1'
	option keepalive '25'
	option keep_configs '0'

config server 'srv_wg0'
	option endpoint 'casa.example.org'
	option tunnel 'full'
	list dns '192.168.1.1'
	option keepalive '25'
	option keep_configs '0'
	option fwd_lan '1'
	option fwd_wan '1'
	option created '1'
```

`main` è la sezione storica del primo server (tenuta allineata per compatibilità);
`srv_<iface>` contiene le impostazioni di ogni server, `created` dice se
l'interfaccia è stata creata dall'app. Le installazioni provenienti da una
versione precedente non hanno sezioni `srv_`: `main` viene usata come fallback
finché il server non viene salvato una volta.

### `/etc/wireguard/clients/` (solo con *Keep client configurations*)

Directory `0700`, un file `<nome>.conf` con permessi `0600` per client.

### Come vengono applicate le modifiche

| Operazione | Applicazione |
|---|---|
| setup / modifica server / rimuovi tutto | `uci commit` + `ubus call network reload` + `/etc/init.d/firewall reload` |
| nuovo / rimuovi client | `uci commit network` + `wg set <iface> peer …` sull'interfaccia attiva, **senza riavvio**. Solo se `wg set` fallisce con l'interfaccia attiva viene eseguito `ifup <iface>`. |

Il motivo del `wg set`: `network reload` non si accorge dei cambiamenti alle
sole sezioni `wireguard_<iface>`, quindi un peer aggiunto in UCI non diventerebbe
attivo fino al successivo riavvio dell'interfaccia.

---

## 11. Sicurezza

- **La chiave privata del client non viene mai scritta in `/etc/config/network`.**
  Viene generata in memoria, inserita nel `.conf` e restituita al browser.
  In UCI vanno solo chiave pubblica, PSK, IP e descrizione.
- **Keep client configurations** (default spento): se attivo, il `.conf`
  completo di chiave privata viene salvato in `/etc/wireguard/clients` con
  permessi 600. Comodo per rivedere il QR, ma chi ottiene root sul router (o un
  backup della configurazione che includa quella directory) può impersonare i
  client. Se lo attivi, tieni conto di questo nei backup (`sysupgrade -b`
  include solo i file elencati in `/etc/sysupgrade.conf` e i conffile).
- **Nessuna shell con input utente non validato.** Tutti i parametri vengono
  validati prima dell'uso (nomi `^[A-Za-z0-9_]{1,32}$`, interfaccia
  `^[A-Za-z][A-Za-z0-9_]{0,10}$`, porta 1–65535, subnet /24, host, IP DNS,
  chiavi base64). I comandi esterni sono solo `wg genkey`, `wg genpsk`,
  `wg pubkey`, `wg show <iface> dump`, `wg set …`, `/etc/init.d/firewall reload`
  e `ifup <iface>`, con argomenti fissi o validati.
- **Le chiavi non passano mai sulla riga di comando** (visibile con `ps`):
  la chiave privata va a `wg pubkey` e la PSK a `wg set` tramite stdin.
- **ACL minime** (`/usr/share/rpcd/acl.d/luci-app-wgpeer.json`): lettura di
  `network` e `firewall`, metodi di lettura di `luci.wgpeer` per il permesso
  *read*, metodi che modificano il sistema per il permesso *write*.
  `get_config` restituisce una chiave privata ed è quindi nel gruppo *write*.
- La preshared key aggiunge uno strato di cifratura simmetrica (resistenza
  post-quantistica) a ogni client.
- **Revoca**: se un dispositivo viene perso, rimuovi il client: il peer viene
  tolto subito dall'interfaccia attiva.

---

## 12. Usare l'API ubus da riga di comando

Tutte le funzioni sono disponibili anche via `ubus` sul router, utile per script
e automazioni.

```sh
ubus -v list luci.wgpeer
```

| Metodo | Parametri | Risposta |
|---|---|---|
| `defaults` | — | valori proposti per il setup |
| `status` | `iface?` | stato del server, firewall, impostazioni |
| `list_servers` | — | tutte le interfacce WireGuard con porta, subnet, peer, endpoint, impostazioni e stato firewall |
| `setup` | `iface, port, subnet, endpoint, fwd_lan, fwd_wan, tunnel, dns, keepalive, keep_configs` | `{ result: "created"\|"updated", iface, public_key, warnings[] }` |
| `set_server` | `iface, port, endpoint, fwd_lan, fwd_wan, tunnel, dns, keepalive, keep_configs` | `{ iface, public_key, warnings[] }` |
| `teardown` | `iface, confirm: true, delete_iface?` | `{ removed{iface,peers,firewall[],configs,settings}, kept[] }` |
| `list_peers` | `iface` | `{ now, iface, server{…}, peers[…] }` |
| `add_peer` | `iface, name` | `{ name, section, ip, conf, saved }` |
| `remove_peer` | `iface, name` | `{ removed, conf_deleted }` |
| `get_config` | `iface, name` | `{ conf }` |

Errori: `{ "error": "EINVAL|EEXIST|ENOENT|ENOSPC|EIO", "message": "…" }`.

`teardown` rimuove l'interfaccia solo con `delete_iface: true`; senza, vengono
rimossi i dati dell'app (peer, impostazioni e sezioni firewall) e l'interfaccia,
con i peer creati a mano, resta.

Esempi:

```sh
# setup completo
ubus call luci.wgpeer setup '{
  "iface": "wg0", "port": 51820, "subnet": "10.66.66.0/24",
  "endpoint": "casa.example.org", "fwd_lan": true, "fwd_wan": true,
  "tunnel": "full", "dns": ["192.168.1.1"], "keepalive": 25,
  "keep_configs": false
}'

# tutte le interfacce WireGuard con il loro stato
ubus call luci.wgpeer list_servers

# modifica delle impostazioni di un server esistente
ubus call luci.wgpeer set_server '{
  "iface": "wg0", "port": 51820, "endpoint": "casa.example.org",
  "fwd_lan": true, "fwd_wan": true, "tunnel": "full",
  "dns": ["192.168.1.1"], "keepalive": 25, "keep_configs": false
}'

# nuovo client, salvando il .conf in un file locale
ubus call luci.wgpeer add_peer '{"iface":"wg0","name":"tablet"}' \
  | jsonfilter -e '@.conf' > /tmp/tablet.conf

# QR code nel terminale (richiede: apk add qrencode)
qrencode -t ansiutf8 < /tmp/tablet.conf && rm /tmp/tablet.conf

# elenco client con handshake
ubus call luci.wgpeer list_peers '{"iface":"wg0"}'

# rimozione
ubus call luci.wgpeer remove_peer '{"iface":"wg0","name":"tablet"}'
```

I tipi contano: `port` e `keepalive` sono interi, i flag booleani JSON
(`true`/`false`), `dns` un array.

---

## 13. Risoluzione dei problemi

### 13.1 "Handshake did not complete after 5 seconds, retrying"

Il client invia l'handshake ma non riceve risposta. Controlla in quest'ordine:

1. **Il peer è attivo nel kernel?**
   ```sh
   wg show wg0 peers
   ```
   La chiave pubblica del client deve comparire. Se c'è in `uci show network`
   ma non in `wg show`, riavvia l'interfaccia: `ifup wg0`.
   (Succede con peer aggiunti a mano in UCI; l'app applica i propri peer a caldo.)

2. **I pacchetti arrivano al router?**
   ```sh
   tcpdump -ni wan udp port 51820      # apk add tcpdump; sostituisci wan con il device WAN reale
   ```
   Se non arriva niente: endpoint sbagliato, DDNS non aggiornato, porta non
   inoltrata da un modem a monte, oppure CGNAT.

3. **Un redirect (port forwarding) ruba la porta?**
   Un vecchio port forwarding della stessa porta UDP verso un altro host della LAN
   (ad esempio un precedente server VPN su un altro router) ha la precedenza:
   i pacchetti vengono inoltrati altrove e il router non risponde mai.
   ```sh
   uci show firewall | grep -B2 -A8 "=redirect" | grep -E "name|src_dport|dest_ip"
   nft list ruleset | grep -n "dport 51820"
   ```
   Rimuovi il redirect o cambia porta.

4. **La regola WAN è presente?**
   ```sh
   fw4 print | grep "udp dport 51820"
   ```
   Nel riquadro di stato della pagina Server, "WAN rule for the port" deve
   essere *present*.

5. **L'endpoint risolve all'IP giusto?**
   ```sh
   nslookup casa.example.org
   ubus call network.interface.wan status | jsonfilter -e '@["ipv4-address"][0].address'
   ```
   Se l'IP WAN è privato (10.x, 100.64–127.x, 172.16–31.x, 192.168.x) sei dietro
   un altro NAT o in CGNAT.

6. **Chiavi giuste?** La `PublicKey` nel `.conf` del client deve essere uguale
   alla chiave pubblica mostrata in *Server status*. Dopo un "Rimuovi tutto" e
   un nuovo setup la chiave del server cambia: i vecchi `.conf` non funzionano più.

### 13.2 Handshake ok ma non si naviga / non si raggiunge la LAN

- *Allow clients to reach the Internet* / *the LAN* attivi? Controlla il riquadro di stato.
- La subnet VPN o la LAN coincidono con la rete a cui è collegato il client
  (es. hotspot 192.168.1.0/24 e LAN di casa 192.168.1.0/24)? Cambia subnet LAN o
  usa split tunnel.
- DNS: prova `ping 1.1.1.1` e `ping www.openwrt.org` dal client per distinguere
  un problema di routing da un problema DNS. Il DNS del router deve accettare
  query dalla zona VPN (con la zona `input ACCEPT` creata dall'app è così).
- MTU: su alcune reti mobili serve abbassarla. Aggiungi `MTU = 1380` nella
  sezione `[Interface]` del client.

### 13.3 Il menu non compare / errore "Access denied" / metodo non trovato

```sh
ubus list luci.wgpeer || /etc/init.d/rpcd restart
rm -f /tmp/luci-indexcache.*; rm -rf /tmp/luci-modulecache/
```

Esci e rientra in LuCI. Se `ubus list` non mostra l'oggetto, verifica la sintassi
del backend:

```sh
ucode -c -o /dev/null /usr/share/rpcd/ucode/wgpeer.uc && echo OK
logread -e rpcd
```

### 13.4 "The VPN subnet overlaps …" (EEXIST)

La /24 scelta per il nuovo server si sovrappone alla LAN o a un'altra interfaccia
WireGuard del router. Scegli una rete libera: il form ne propone una.

L'interfaccia rifiuta anche un nome già esistente ("The interface %s already
exists, configure it from the server list"): usa **Configure** sulla riga
esistente invece di **New server**.

### 13.5 "No free address left in the VPN subnet" (ENOSPC)

Tutti gli indirizzi da `.2` a `.254` sono occupati da peer (inclusi i manuali
e quelli con `allowed_ips` più ampi di /32). Rimuovi client inutilizzati.

### 13.6 Log utili

```sh
logread -e netifd
logread -e firewall
wg show
ifstatus wg0
```

---

## 14. Test

### Sul router (o in una VM)

`tests/test-ubus.sh` esegue un ciclo completo e stampa PASS/FAIL per ogni controllo:

- setup e idempotenza, interfaccia e indirizzo;
- sezioni firewall in UCI e regole effettive in `fw4 print`;
- due client con IP `.2` e `.3`, attivi in `wg show` con PSK;
- **nessuna chiave privata di client** in `uci show network` né in `/etc/config`;
- `.conf` salvato con permessi 600, `get_config`;
- rifiuto di nomi duplicati, nomi non validi, interfacce non valide;
- rimozione dal kernel e da UCI, riuso dell'IP liberato;
- teardown che richiede conferma e rimuove tutto.

```sh
scp -O tests/test-ubus.sh root@192.168.1.1:/tmp/
ssh root@192.168.1.1 sh /tmp/test-ubus.sh            # wg0, 51820, 10.66.66.0/24
```

Lo script si rifiuta di partire se l'interfaccia esiste già o se l'app gestisce
già un server: non tocca mai una configurazione esistente. Su un router senza
server gestito puoi usare valori alternativi:

```sh
sh /tmp/test-ubus.sh wgtest 51899 10.99.99
```

### In QEMU (host Linux)

`tests/qemu-run.sh` scarica l'immagine OpenWrt 25.12 x86_64, avvia una VM usa e
getta (ssh su `127.0.0.1:2222`), installa le dipendenze e il pacchetto ed esegue
la suite:

```sh
apt install -y qemu-system-x86 wget
tests/qemu-run.sh bin/packages/x86_64/luci/luci-app-wgpeer-*.apk
```

Variabili: `OPENWRT_VERSION` (default `25.12.6`), `WORK` (directory di lavoro,
default `tests/.qemu`). Con `/dev/kvm` disponibile la VM usa l'accelerazione.

---

## 15. Rimuovere tutto o disinstallare

### Remove (pagina Servers)

Il pulsante **Remove** di un server chiede conferma e rimuove:

- i client creati dall'app e i loro `.conf` salvati;
- le impostazioni di quel server (`wgpeer.srv_<iface>`);
- le sezioni firewall di quel server create dall'app (`wg_zone`… per il primo
  server, `wg_<iface>_*` per gli altri).

La casella **Also delete the WireGuard interface** (pre-selezionata per il primo
server e per le interfacce create dall'app) decide se eliminare anche
l'interfaccia. Se l'interfaccia resta, restano anche i peer creati a mano.

Le sezioni firewall **non create dall'app** (es. una zona `wg` fatta a mano)
vengono lasciate intatte e segnalate in un avviso.

> Un nuovo setup genera una **nuova chiave del server**: tutti i client vanno ricreati.

### Disinstallare il pacchetto

```sh
apk del luci-i18n-wgpeer-it luci-app-wgpeer
```

La disinstallazione **non** rimuove l'interfaccia WireGuard né le regole firewall:
il server continua a funzionare e resta gestibile da Network → Interfaces.
Per una pulizia completa esegui prima **Remove**, poi:

```sh
rm -f /etc/config/wgpeer
rm -rf /etc/wireguard/clients
```

---

## 16. FAQ

**Posso usare l'app con un `wg0` creato a mano o con `wg-peer.sh`?**
Sì, vedi [§6](#6-adottare-un-server-wireguard-già-esistente). L'interfaccia viene adottata senza
cambiare chiave, indirizzi o sezioni firewall esistenti.

**Posso avere più server?**
Sì. Tutte le interfacce WireGuard sono elencate nella pagina Servers; ognuna ha
endpoint, default dei client e sezioni firewall propri (`wg_<iface>_*`), mentre
il primo server mantiene i nomi storici `wg_zone`. I nomi dei client sono unici
tra tutti i server.

**Posso cambiare la subnet dopo il setup?**
Non dall'app: richiederebbe di rinumerare tutti i client. Rimuovi il server e riconfiguralo
e rifai il setup, oppure modifica a mano interfaccia e peer.

**Cosa succede ai client collegati quando ne aggiungo uno?**
Niente: il nuovo peer viene aggiunto a caldo con `wg set`, l'interfaccia non si riavvia.
Le modifiche al server (Save & Apply) eseguono invece `network reload` e
`firewall reload`.

**Il QR code passa da Internet?**
No. Il QR è generato nel browser con la libreria `uqr` di LuCI; il `.conf` va
solo dal router al browser.

**Perché i nomi non possono contenere trattini o spazi?**
Il nome diventa il nome della sezione UCI `wgpeer_<nome>`, e UCI accetta solo
`[A-Za-z0-9_]`.

**IPv6 dentro la VPN?**
Non ancora: la VPN assegna solo indirizzi IPv4. Nel full tunnel `::/0` è
comunque incluso negli AllowedIPs per evitare che il traffico IPv6 esca fuori
dal tunnel.
