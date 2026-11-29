// Copyright 2026 Marco Manenti <marco.manenti@gmail.com>
// Licensed to the public under the Apache License 2.0.
//
// luci.wgpeer - WireGuard road-warrior configurator backend.
// IT: luci.wgpeer - backend del configuratore WireGuard road-warrior.
//
// Security rules followed throughout this file:
//  - client private keys are never written to /etc/config/network;
//  - every user supplied value is validated before use;
//  - external commands are only run with fixed or validated arguments,
//    private keys are passed to `wg pubkey` through stdin, never argv.
//
// IT: Regole di sicurezza seguite in tutto il file:
//  - le chiavi private dei client non vengono mai scritte in /etc/config/network;
//  - ogni valore fornito dall'utente viene validato prima dell'uso;
//  - i comandi esterni girano solo con argomenti fissi o validati,
//    le chiavi private passano a `wg pubkey` via stdin, mai come argomento.

'use strict';

import { cursor } from 'uci';
import { popen, readfile, stat, unlink, mkdir, mkdtemp, rmdir, chmod, open, writefile } from 'fs';
import { connect } from 'ubus';

const CLIENT_DIR = '/etc/wireguard/clients';
const SETTINGS = '/etc/config/wgpeer';
const SECTION_PREFIX = 'wgpeer_';
const SERVER_PREFIX = 'srv_';

const RE_IFACE = /^[A-Za-z][A-Za-z0-9_]{0,10}$/;
const RE_NAME = /^[A-Za-z0-9_]{1,32}$/;
const RE_KEY = /^[A-Za-z0-9+\/]{42}[AEIMQUYcgkosw048]=$/;
const RE_HOST = /^[A-Za-z0-9]([A-Za-z0-9-]{0,62})(\.[A-Za-z0-9]([A-Za-z0-9-]{0,62}))*\.?$/;
const RE_IP6 = /^[0-9A-Fa-f]{0,4}(:[0-9A-Fa-f]{0,4}){2,7}$/;
const RE_SUBNET24 = /^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.0\/24$/;


/* ---------------------------------------------------------------- helpers */

function fail(code, message) {
	return { error: code, message: message };
}

function list_of(v) {
	if (v == null)
		return [];

	if (type(v) == 'array')
		return v;

	return filter(split(trim(v), /[ \t]+/), length);
}

function ip4_parse(s) {
	const m = match(s ?? '', /^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$/);

	if (!m)
		return null;

	let n = 0;

	for (let i = 1; i <= 4; i++) {
		const o = int(m[i]);

		if (o > 255)
			return null;

		n = n * 256 + o;
	}

	return n;
}

function ip4_str(n) {
	return sprintf('%d.%d.%d.%d', (n >> 24) & 255, (n >> 16) & 255, (n >> 8) & 255, n & 255);
}

function mask(prefix) {
	return prefix ? ((0xffffffff << (32 - prefix)) & 0xffffffff) : 0;
}

function mask_to_prefix(s) {
	let n = ip4_parse(s), p = 0;

	if (n == null)
		return null;

	while (n & 0x80000000) {
		p++;
		n = (n << 1) & 0xffffffff;
	}

	return n ? null : p;
}

// "a.b.c.d[/p]" -> { ip, prefix } (IPv4 only, null otherwise)
// IT: "a.b.c.d[/p]" -> { ip, prefix } (solo IPv4, altrimenti null)
function cidr_parse(s) {
	const parts = split(s ?? '', '/');
	const ip = ip4_parse(parts[0]);
	const prefix = (length(parts) > 1) ? int(parts[1]) : 32;

	if (ip == null || length(parts) > 2 || prefix < 0 || prefix > 32)
		return null;

	return { ip, prefix };
}

function valid_ip(s) {
	return ip4_parse(s) != null || match(s ?? '', RE_IP6) != null;
}

function valid_host(s) {
	return length(s) <= 253 && (valid_ip(s) || match(s, RE_HOST) != null);
}

function valid_bool(v) {
	return v === true || v === false;
}

function valid_int(v, min, max) {
	return type(v) == 'int' && v >= min && v <= max;
}


/* ------------------------------------------------------- wireguard tools */

function wg_read_key(cmd) {
	const p = popen(cmd, 'r');

	if (!p)
		return null;

	const out = trim(p.read('all') ?? '');
	p.close();

	return match(out, RE_KEY) ? out : null;
}

function wg_genkey() {
	return wg_read_key('wg genkey 2>/dev/null');
}

function wg_genpsk() {
	return wg_read_key('wg genpsk 2>/dev/null');
}

// The private key is written to the stdin of `wg pubkey`, only the
// (non secret) public key touches the filesystem, inside a mkdtemp dir.
// IT: la chiave privata viene scritta sullo stdin di `wg pubkey`; solo la
// chiave pubblica (non segreta) tocca il filesystem, in una dir mkdtemp.
function wg_pubkey(priv) {
	if (!match(priv ?? '', RE_KEY))
		return null;

	const dir = mkdtemp('/tmp/wgpeer.XXXXXX');

	if (!dir)
		return null;

	const out = dir + '/pub';
	const p = popen(`wg pubkey > ${out} 2>/dev/null`, 'w');
	let pub = null;

	if (p) {
		p.write(priv + '\n');
		p.close();
		pub = trim(readfile(out) ?? '');
	}

	unlink(out);
	rmdir(dir);

	return match(pub ?? '', RE_KEY) ? pub : null;
}

// netifd does not notice changes of wireguard_<iface> sections on reload,
// so peers are also applied to the running interface. The PSK is passed
// through stdin. iface must be validated with RE_IFACE by the caller.
// IT: netifd non rileva al reload le modifiche alle sezioni wireguard_<iface>,
// quindi i peer vengono applicati anche all'interfaccia attiva. La PSK passa
// via stdin. iface deve essere già validata con RE_IFACE dal chiamante.
function wg_add_live(iface, pub, psk, ip) {
	if (!match(pub ?? '', RE_KEY) || !match(psk ?? '', RE_KEY) || ip4_parse(ip) == null)
		return false;

	const p = popen(`wg set ${iface} peer '${pub}' preshared-key /dev/stdin allowed-ips ${ip}/32 2>/dev/null`, 'w');

	if (!p)
		return false;

	p.write(psk + '\n');

	return p.close() == 0;
}

function wg_remove_live(iface, pub) {
	if (!match(pub ?? '', RE_KEY))
		return false;

	return system([ 'wg', 'set', iface, 'peer', pub, 'remove' ]) == 0;
}

// Falls back to restarting the interface when the live update failed while
// the interface is running.
// IT: se l'aggiornamento a caldo è fallito con l'interfaccia attiva,
// ripiega sul riavvio dell'interfaccia.
function sync_iface(iface, live_ok) {
	if (live_ok || !stat(`/sys/class/net/${iface}`))
		return;

	system([ '/sbin/ifup', iface ]);
}

// iface must be validated with RE_IFACE by the caller
// IT: iface deve essere già validata con RE_IFACE dal chiamante
function wg_dump(iface) {
	const res = {};
	const p = popen(`wg show ${iface} dump 2>/dev/null`, 'r');

	if (!p)
		return res;

	let first = true;

	for (let line = p.read('line'); length(line); line = p.read('line')) {
		const r = split(rtrim(line, '\n'), '\t');

		if (first) {
			first = false;
			res['.server'] = { public_key: r[1], listen_port: int(r[2]) };
			continue;
		}

		res[r[0]] = {
			endpoint: (r[2] != '(none)') ? r[2] : null,
			latest_handshake: int(r[4]),
			rx: int(r[5]),
			tx: int(r[6])
		};
	}

	p.close();

	return res;
}


/* ------------------------------------------------------------- uci state */

function open_cursor() {
	if (!stat(SETTINGS))
		writefile(SETTINGS, "config wgpeer 'main'\n");

	const uci = cursor();

	if (uci.get('wgpeer', 'main') == null)
		uci.set('wgpeer', 'main', 'wgpeer');

	return uci;
}

function server_section(iface) {
	return SERVER_PREFIX + iface;
}

// Per-server settings live in `config server 'srv_<iface>'`. The legacy
// `config wgpeer 'main'` values are the fallback for the interface it names,
// so an existing installation keeps working without a migration.
// IT: le impostazioni per server stanno in `config server 'srv_<iface>'`. I
// valori di `config wgpeer 'main'` sono il fallback per l'interfaccia che
// nomina, così un'installazione esistente continua a funzionare senza migrazione.
function server_settings(uci, iface) {
	const section = server_section(iface);
	const configured = uci.get('wgpeer', section) == 'server';
	const legacy = (uci.get('wgpeer', 'main', 'iface') == iface);
	const get = (opt) => configured ? uci.get('wgpeer', section, opt)
		: (legacy ? uci.get('wgpeer', 'main', opt) : null);
	const keepalive = get('keepalive');

	return {
		iface: iface,
		configured: configured,
		legacy: legacy,
		endpoint: get('endpoint') ?? '',
		tunnel: (get('tunnel') == 'split') ? 'split' : 'full',
		dns: list_of(get('dns')),
		keepalive: (keepalive != null) ? int(keepalive) : 25,
		keep_configs: get('keep_configs') == '1',
		fwd_lan: get('fwd_lan') != '0',
		fwd_wan: get('fwd_wan') != '0',
		created: get('created') == '1'
	};
}

// Firewall sections of a server: the legacy fixed names belong to the server
// named by `wgpeer.main.iface`, every other server gets its own set.
// IT: sezioni firewall di un server: i nomi fissi storici appartengono al
// server indicato da `wgpeer.main.iface`, ogni altro server ha il proprio set.
function fw_sections(uci, iface) {
	if (uci.get('wgpeer', 'main', 'iface') == iface)
		return { zone: 'wg_zone', to_lan: 'wg_to_lan', to_wan: 'wg_to_wan', allow: 'wg_allow', zname: 'wg' };

	return {
		zone: `wg_${iface}_zone`,
		to_lan: `wg_${iface}_to_lan`,
		to_wan: `wg_${iface}_to_wan`,
		allow: `wg_${iface}_allow`,
		zname: `wg_${iface}`
	};
}

function lan_info(uci) {
	let ipaddr = uci.get('network', 'lan', 'ipaddr');

	if (type(ipaddr) == 'array')
		ipaddr = ipaddr[0];

	const c = cidr_parse(ipaddr);

	if (!c)
		return null;

	if (index(ipaddr, '/') < 0)
		c.prefix = mask_to_prefix(uci.get('network', 'lan', 'netmask') ?? '255.255.255.0') ?? 24;

	return {
		ip: ip4_str(c.ip),
		subnet: sprintf('%s/%d', ip4_str(c.ip & mask(c.prefix)), c.prefix),
		net: c.ip & mask(c.prefix),
		prefix: c.prefix
	};
}

// Returns the wireguard interface description, or null when iface is not a
// wireguard interface.
// IT: restituisce la descrizione dell'interfaccia wireguard, oppure null se
// iface non è un'interfaccia wireguard.
function iface_info(uci, iface) {
	if (uci.get('network', iface) != 'interface' || uci.get('network', iface, 'proto') != 'wireguard')
		return null;

	let v4 = null;

	for (let a in list_of(uci.get('network', iface, 'addresses'))) {
		v4 = cidr_parse(a);

		if (v4)
			break;
	}

	return {
		port: int(uci.get('network', iface, 'listen_port') ?? 0),
		address: v4 ? sprintf('%s/%d', ip4_str(v4.ip), v4.prefix) : null,
		router: v4?.ip,
		net: v4 ? (v4.ip & mask(v4.prefix)) : null,
		prefix: v4?.prefix,
		subnet: v4 ? sprintf('%s/%d', ip4_str(v4.ip & mask(v4.prefix)), v4.prefix) : null,
		private_key: uci.get('network', iface, 'private_key')
	};
}

function wireguard_ifaces(uci) {
	const res = [];

	uci.foreach('network', 'interface', (s) => {
		if (s.proto == 'wireguard')
			push(res, s['.name']);
	});

	return res;
}

function ddns_host() {
	const uci = cursor();
	let first = null, enabled = null;

	uci.foreach('ddns', 'service', (s) => {
		if (!length(s.lookup_host))
			return;

		first ??= s.lookup_host;

		if (s.enabled == '1')
			enabled ??= s.lookup_host;
	});

	return enabled ?? first ?? '';
}

function peers_of(uci, iface) {
	const res = [];

	uci.foreach('network', `wireguard_${iface}`, (s) => push(res, s));

	return res;
}

function managed_name(s) {
	const n = s['.name'];

	return (!s['.anonymous'] && substr(n, 0, length(SECTION_PREFIX)) == SECTION_PREFIX)
		? substr(n, length(SECTION_PREFIX)) : null;
}

function first_free_ip(uci, iface, info) {
	const used = {};

	used[info.router] = true;

	for (let s in peers_of(uci, iface)) {
		for (let a in list_of(s.allowed_ips)) {
			const c = cidr_parse(a);

			if (!c)
				continue;

			if (c.prefix >= info.prefix) {
				const base = c.ip & mask(c.prefix);

				for (let i = 0; i < (1 << (32 - c.prefix)); i++)
					used[base + i] = true;
			}
		}
	}

	const size = 1 << (32 - info.prefix);

	for (let i = 1; i < size - 1 && i < 65535; i++)
		if (!used[info.net + i])
			return info.net + i;

	return null;
}

function conf_path(name) {
	return `${CLIENT_DIR}/${name}.conf`;
}

function save_conf(name, text) {
	mkdir('/etc/wireguard', 0o700);
	mkdir(CLIENT_DIR, 0o700);
	chmod(CLIENT_DIR, 0o700);

	const path = conf_path(name);
	const f = open(path, 'w', 0o600);

	if (!f)
		return false;

	chmod(path, 0o600);
	f.write(text);
	f.close();

	return true;
}


/* -------------------------------------------------------------- firewall */

function zone_for(uci, net) {
	let res = null;

	uci.foreach('firewall', 'zone', (s) => {
		if (!res && index(list_of(s.network), net) >= 0)
			res = { section: s['.name'], name: s.name };
	});

	return res;
}

function zone_named(uci, name, except) {
	let found = false;

	uci.foreach('firewall', 'zone', (s) => {
		if (s.name == name && s['.name'] != except)
			found = true;
	});

	return found;
}

function find_forwardings(uci, src, dest) {
	const res = [];

	uci.foreach('firewall', 'forwarding', (s) => {
		if (s.src == src && s.dest == dest && s.enabled != '0')
			push(res, s['.name']);
	});

	return res;
}

function find_allow_rules(uci, wan, port) {
	const res = [];

	uci.foreach('firewall', 'rule', (s) => {
		const proto = list_of(s.proto ?? 'tcp udp');

		if (s.src == wan && !s.dest && s.target == 'ACCEPT' && s.enabled != '0' &&
		    (index(proto, 'udp') >= 0 || index(proto, 'all') >= 0) &&
		    index(list_of(s.dest_port), `${port}`) >= 0)
			push(res, s['.name']);
	});

	return res;
}

function zone_names(uci) {
	return {
		lan: zone_for(uci, 'lan')?.name ?? 'lan',
		wan: zone_for(uci, 'wan')?.name ?? 'wan'
	};
}

function fw_state(uci, iface, port) {
	const z = zone_for(uci, iface);
	const zn = zone_names(uci);
	const names = fw_sections(uci, iface);
	const zname = z?.name;
	const fwd = (key, dest) => {
		const all = zname ? find_forwardings(uci, zname, dest) : [];

		return { present: length(all) > 0, managed: index(all, names[key]) >= 0 };
	};
	const allow = port ? find_allow_rules(uci, zn.wan, port) : [];

	return {
		zone: { present: !!z, managed: z?.section == names.zone, name: zname },
		to_lan: fwd('to_lan', zn.lan),
		to_wan: fwd('to_wan', zn.wan),
		allow: { present: length(allow) > 0, managed: index(allow, names.allow) >= 0 }
	};
}

// Creates or updates the fixed named sections. Equivalent sections created
// by hand (or by wg-peer.sh) are reused and never modified.
// IT: crea o aggiorna le sezioni a nome fisso. Le sezioni equivalenti create
// a mano (o da wg-peer.sh) vengono riusate e mai modificate.
function fw_apply(uci, iface, port, old_port, fwd_lan, fwd_wan, warnings) {
	const names = fw_sections(uci, iface);
	const zn = zone_names(uci);
	const z = zone_for(uci, iface);
	let zname;

	if (z && z.section != names.zone) {
		zname = z.name;
		uci.delete('firewall', names.zone);
	}
	else {
		zname = zone_named(uci, names.zname, names.zone) ? iface : names.zname;

		if (zone_named(uci, zname, names.zone))
			return fail('EEXIST', `A firewall zone named "${zname}" already exists`);

		// Keep interfaces added to the zone by hand.
		// IT: conserva le interfacce aggiunte alla zona a mano.
		const nets = list_of(uci.get('firewall', names.zone, 'network'));

		if (index(nets, iface) < 0)
			push(nets, iface);

		uci.set('firewall', names.zone, 'zone');
		uci.set('firewall', names.zone, 'name', zname);
		uci.set('firewall', names.zone, 'network', nets);
		uci.set('firewall', names.zone, 'input', 'ACCEPT');
		uci.set('firewall', names.zone, 'output', 'ACCEPT');
		uci.set('firewall', names.zone, 'forward', 'REJECT');
	}

	for (let f in [ [ 'to_lan', zn.lan, fwd_lan ], [ 'to_wan', zn.wan, fwd_wan ] ]) {
		const sec = names[f[0]];
		const foreign = filter(find_forwardings(uci, zname, f[1]), (n) => n != sec);

		if (f[2] && !length(foreign)) {
			uci.set('firewall', sec, 'forwarding');
			uci.set('firewall', sec, 'src', zname);
			uci.set('firewall', sec, 'dest', f[1]);
		}
		else {
			uci.delete('firewall', sec);

			if (!f[2] && length(foreign))
				push(warnings, `Forwarding ${zname} → ${f[1]} is still allowed by a firewall section not managed by this app (${join(', ', foreign)})`);
		}
	}

	const foreign_allow = filter(find_allow_rules(uci, zn.wan, port), (n) => n != names.allow);

	if (length(foreign_allow)) {
		uci.delete('firewall', names.allow);
	}
	else {
		uci.set('firewall', names.allow, 'rule');
		uci.set('firewall', names.allow, 'name', 'Allow-WireGuard');
		uci.set('firewall', names.allow, 'src', zn.wan);
		uci.set('firewall', names.allow, 'proto', 'udp');
		uci.set('firewall', names.allow, 'dest_port', `${port}`);
		uci.set('firewall', names.allow, 'target', 'ACCEPT');
	}

	if (old_port && old_port != port) {
		const stale = filter(find_allow_rules(uci, zn.wan, old_port), (n) => n != names.allow);

		if (length(stale))
			push(warnings, `UDP port ${old_port} is still open on WAN by a firewall rule not managed by this app (${join(', ', stale)})`);
	}

	return null;
}


/* ----------------------------------------------------------------- apply */

function reload(what) {
	if (what.network) {
		const bus = connect();

		bus?.call('network', 'reload', {});
		bus?.disconnect();
	}

	if (what.firewall)
		system([ '/etc/init.d/firewall', 'reload' ], 30000);
}

function server_pubkey(iface, info) {
	return wg_dump(iface)['.server']?.public_key ?? wg_pubkey(info.private_key);
}

function endpoint_str(host, port) {
	return (index(host, ':') >= 0) ? `[${host}]:${port}` : `${host}:${port}`;
}

function client_allowed_ips(uci, set, info) {
	if (set.tunnel != 'split')
		return [ '0.0.0.0/0', '::/0' ];

	const res = [];
	const lan = lan_info(uci);

	if (lan)
		push(res, lan.subnet);

	if (index(res, info.subnet) < 0)
		push(res, info.subnet);

	return res;
}

function build_conf(o) {
	let s = '[Interface]\n';

	s += `PrivateKey = ${o.private_key}\n`;
	s += `Address = ${o.address}/32\n`;

	if (length(o.dns))
		s += `DNS = ${join(', ', o.dns)}\n`;

	s += '\n[Peer]\n';
	s += `PublicKey = ${o.server_key}\n`;
	s += `PresharedKey = ${o.psk}\n`;
	s += `AllowedIPs = ${join(', ', o.allowed_ips)}\n`;
	s += `Endpoint = ${o.endpoint}\n`;

	if (o.keepalive > 0)
		s += `PersistentKeepalive = ${o.keepalive}\n`;

	return s;
}

// Validates the iface argument and returns { uci, info } or an error object.
// IT: valida l'argomento iface e restituisce { uci, info } o un oggetto errore.
function open_iface(iface) {
	if (!match(iface ?? '', RE_IFACE))
		return fail('EINVAL', 'Invalid interface name');

	const uci = open_cursor();
	const info = iface_info(uci, iface);

	if (!info)
		return fail('ENOENT', `Interface "${iface}" is not a WireGuard interface`);

	return { uci, info };
}


// Writes the per-server settings and keeps the legacy `main` section in sync
// when this is the server it names.
// IT: scrive le impostazioni per server e tiene allineata la sezione storica
// `main` quando si tratta del server che nomina.
function save_server(uci, iface, a, dns, created) {
	const section = server_section(iface);

	uci.set('wgpeer', section, 'server');
	uci.set('wgpeer', section, 'endpoint', a.endpoint);
	uci.set('wgpeer', section, 'tunnel', a.tunnel);
	uci.set('wgpeer', section, 'keepalive', `${a.keepalive}`);
	uci.set('wgpeer', section, 'keep_configs', a.keep_configs ? '1' : '0');
	uci.set('wgpeer', section, 'fwd_lan', a.fwd_lan ? '1' : '0');
	uci.set('wgpeer', section, 'fwd_wan', a.fwd_wan ? '1' : '0');
	uci.set('wgpeer', section, 'created', created ? '1' : '0');

	if (length(dns))
		uci.set('wgpeer', section, 'dns', dns);
	else
		uci.delete('wgpeer', section, 'dns');

	if (uci.get('wgpeer', 'main', 'iface') == iface) {
		uci.set('wgpeer', 'main', 'endpoint', a.endpoint);
		uci.set('wgpeer', 'main', 'tunnel', a.tunnel);
		uci.set('wgpeer', 'main', 'keepalive', `${a.keepalive}`);
		uci.set('wgpeer', 'main', 'keep_configs', a.keep_configs ? '1' : '0');

		if (length(dns))
			uci.set('wgpeer', 'main', 'dns', dns);
		else
			uci.delete('wgpeer', 'main', 'dns');
	}
}


/* --------------------------------------------------------------- methods */

const methods = {
	defaults: {
		call: function() {
			const uci = open_cursor();
			const lan = lan_info(uci);

			return {
				iface: 'wg0',
				port: 51820,
				subnet: '10.66.66.0/24',
				endpoint: ddns_host(),
				lan_ip: lan?.ip,
				lan_subnet: lan?.subnet,
				dns: lan ? [ lan.ip ] : [],
				tunnel: 'full',
				keepalive: 25,
				fwd_lan: true,
				fwd_wan: true,
				keep_configs: false
			};
		}
	},

	status: {
		args: { iface: 'wg0' },
		call: function(req) {
			const uci = open_cursor();
			const main_iface = uci.get('wgpeer', 'main', 'iface');
			const iface = req.args?.iface ?? main_iface ?? 'wg0';

			if (!match(iface, RE_IFACE))
				return fail('EINVAL', 'Invalid interface name');

			const info = iface_info(uci, iface);
			const set = server_settings(uci, iface);
			const res = {
				configured: !!info,
				managed: !!info && (set.configured || set.legacy),
				iface: iface,
				main: main_iface,
				interfaces: wireguard_ifaces(uci),
				endpoint: set.endpoint,
				tunnel: set.tunnel,
				dns: set.dns,
				keepalive: set.keepalive,
				keep_configs: set.keep_configs
			};

			if (!info)
				return res;

			const bus = connect();
			const st = bus?.call(`network.interface.${iface}`, 'status', {});

			bus?.disconnect();

			res.up = !!st?.up;
			res.port = info.port;
			res.address = info.address;
			res.subnet = info.subnet;
			res.public_key = server_pubkey(iface, info);
			res.allowed_ips = client_allowed_ips(uci, set, info);
			res.peers = length(peers_of(uci, iface));
			res.firewall = fw_state(uci, iface, info.port);

			return res;
		}
	},

	setup: {
		args: {
			iface: 'wg0', port: 51820, subnet: '10.66.66.0/24', endpoint: 'host',
			fwd_lan: true, fwd_wan: true, tunnel: 'full', dns: [ '' ],
			keepalive: 25, keep_configs: false
		},
		call: function(req) {
			const a = req.args ?? {};

			if (!match(a.iface ?? '', RE_IFACE))
				return fail('EINVAL', 'Invalid interface name: use 1-11 characters, letters, digits and _');

			if (!valid_int(a.port, 1, 65535))
				return fail('EINVAL', 'Invalid port');

			if (!valid_host(a.endpoint ?? ''))
				return fail('EINVAL', 'Invalid public endpoint');

			if (!valid_bool(a.fwd_lan) || !valid_bool(a.fwd_wan) || !valid_bool(a.keep_configs))
				return fail('EINVAL', 'Invalid flag value');

			if (a.tunnel != 'full' && a.tunnel != 'split')
				return fail('EINVAL', 'Invalid tunnel mode');

			const dns = filter(a.dns ?? [], length);

			for (let d in dns)
				if (!valid_ip(d))
					return fail('EINVAL', `Invalid DNS server "${d}"`);

			if (!valid_int(a.keepalive, 0, 65535))
				return fail('EINVAL', 'Invalid keepalive');

			const uci = open_cursor();
			const main_iface = uci.get('wgpeer', 'main', 'iface');
			const set = server_settings(uci, a.iface);
			let info = iface_info(uci, a.iface);
			let result, old_port = null;

			if (!info && uci.get('network', a.iface) != null)
				return fail('EEXIST', `"${a.iface}" already exists and is not a WireGuard interface`);

			for (let other in wireguard_ifaces(uci))
				if (other != a.iface && int(uci.get('network', other, 'listen_port') ?? 0) == a.port)
					return fail('EEXIST', `UDP port ${a.port} is already used by "${other}"`);

			if (!info) {
				const m = match(a.subnet ?? '', RE_SUBNET24);

				if (!m || int(m[1]) > 255 || int(m[2]) > 255 || int(m[3]) > 255)
					return fail('EINVAL', 'Invalid subnet: a /24 network like 10.66.66.0/24 is required');

				const net = ip4_parse(`${m[1]}.${m[2]}.${m[3]}.0`);
				const lan = lan_info(uci);

				if (lan && ((net & mask(lan.prefix)) == lan.net || (lan.net & mask(24)) == net))
					return fail('EINVAL', 'The VPN subnet overlaps the LAN subnet');

				for (let other in wireguard_ifaces(uci)) {
					const oi = iface_info(uci, other);

					if (oi?.net != null && oi?.prefix != null && (net & mask(oi.prefix)) == oi.net)
						return fail('EEXIST', `The VPN subnet overlaps "${other}" (${oi.subnet})`);
				}

				const priv = wg_genkey();

				if (!priv)
					return fail('EIO', 'Unable to generate the server key (is wireguard-tools installed?)');

				uci.set('network', a.iface, 'interface');
				uci.set('network', a.iface, 'proto', 'wireguard');
				uci.set('network', a.iface, 'private_key', priv);
				uci.set('network', a.iface, 'listen_port', `${a.port}`);
				uci.set('network', a.iface, 'addresses', [ `${ip4_str(net + 1)}/24` ]);
				result = 'created';
			}
			else {
				old_port = info.port;

				if (!info.address)
					return fail('EINVAL', `"${a.iface}" has no IPv4 address`);

				uci.set('network', a.iface, 'listen_port', `${a.port}`);
				result = 'updated';
			}

			// The first server takes the legacy firewall section names.
			// IT: il primo server usa i nomi storici delle sezioni firewall.
			if (!main_iface)
				uci.set('wgpeer', 'main', 'iface', a.iface);

			const warnings = [];
			const err = fw_apply(uci, a.iface, a.port, old_port, a.fwd_lan, a.fwd_wan, warnings);

			if (err) {
				uci.revert('network');
				uci.revert('firewall');
				uci.revert('wgpeer');
				return err;
			}

			save_server(uci, a.iface, a, dns, result == 'created' || set.created);

			uci.commit('network');
			uci.commit('firewall');
			uci.commit('wgpeer');
			reload({ network: true, firewall: true });

			info = iface_info(cursor(), a.iface);

			return {
				result: result,
				iface: a.iface,
				public_key: wg_pubkey(info?.private_key),
				warnings: warnings
			};
		}
	},

	// Configures an existing WireGuard interface (settings and firewall) without
	// recreating it. setup() remains the method that creates a new interface.
	// IT: configura un'interfaccia WireGuard esistente (impostazioni e firewall)
	// senza ricrearla. setup() resta il metodo che crea una nuova interfaccia.
	set_server: {
		args: {
			iface: 'wg0', port: 51820, endpoint: 'host', fwd_lan: true, fwd_wan: true,
			tunnel: 'full', dns: [ '' ], keepalive: 25, keep_configs: false
		},
		call: function(req) {
			const a = req.args ?? {};

			if (!match(a.iface ?? '', RE_IFACE))
				return fail('EINVAL', 'Invalid interface name');

			if (!valid_int(a.port, 1, 65535))
				return fail('EINVAL', 'Invalid port');

			// IT: un server esistente può non avere un endpoint pubblico (es.
			// site-to-site): i suoi client non si potranno creare finché non lo si imposta.
			if (length(a.endpoint ?? '') && !valid_host(a.endpoint))
				return fail('EINVAL', 'Invalid public endpoint');

			if (!valid_bool(a.fwd_lan) || !valid_bool(a.fwd_wan) || !valid_bool(a.keep_configs))
				return fail('EINVAL', 'Invalid flag value');

			if (a.tunnel != 'full' && a.tunnel != 'split')
				return fail('EINVAL', 'Invalid tunnel mode');

			const dns = filter(a.dns ?? [], length);

			for (let d in dns)
				if (!valid_ip(d))
					return fail('EINVAL', `Invalid DNS server "${d}"`);

			if (!valid_int(a.keepalive, 0, 65535))
				return fail('EINVAL', 'Invalid keepalive');

			const ctx = open_iface(a.iface);

			if (ctx.error)
				return ctx;

			const uci = ctx.uci, info = ctx.info;

			for (let other in wireguard_ifaces(uci))
				if (other != a.iface && int(uci.get('network', other, 'listen_port') ?? 0) == a.port)
					return fail('EEXIST', `UDP port ${a.port} is already used by "${other}"`);

			const set = server_settings(uci, a.iface);
			const warnings = [];
			const err = fw_apply(uci, a.iface, a.port, info.port, a.fwd_lan, a.fwd_wan, warnings);

			if (err) {
				uci.revert('firewall');
				return err;
			}

			if (a.port != info.port)
				uci.set('network', a.iface, 'listen_port', `${a.port}`);

			save_server(uci, a.iface, a, dns, set.created);

			uci.commit('network');
			uci.commit('firewall');
			uci.commit('wgpeer');
			reload({ network: true, firewall: true });

			return { iface: a.iface, public_key: server_pubkey(a.iface, info), warnings: warnings };
		}
	},

	teardown: {
		args: { iface: 'wg0', confirm: false, delete_iface: false },
		call: function(req) {
			if (req.args?.confirm !== true)
				return fail('EINVAL', 'Confirmation required');

			const ctx = open_iface(req.args?.iface);

			if (ctx.error)
				return ctx;

			const uci = ctx.uci, info = ctx.info;

			const iface = req.args.iface;
			const names = fw_sections(uci, iface);
			const delete_iface = req.args?.delete_iface === true;
			const fw = fw_state(uci, iface, info.port);
			const removed = { iface: false, peers: 0, firewall: [], configs: 0, settings: false };
			const kept = [];

			for (let s in peers_of(uci, iface)) {
				const name = managed_name(s);

				// Peers created by hand stay when the interface is not removed.
				// IT: i peer creati a mano restano se l'interfaccia non viene rimossa.
				if (!name && !delete_iface)
					continue;

				if (name && unlink(conf_path(name)))
					removed.configs++;

				uci.delete('network', s['.name']);
				removed.peers++;
			}

			if (delete_iface) {
				uci.delete('network', iface);
				removed.iface = true;
			}
			else {
				push(kept, `interface "${iface}"`);
			}

			// The zone may also contain interfaces added by hand: in that case keep
			// it and only drop this one, so their firewall keeps working.
			// IT: la zona può contenere anche interfacce aggiunte a mano: in quel
			// caso la si conserva togliendo solo questa, per non romperne il firewall.
			if (uci.get('firewall', names.zone) != null) {
				const nets = filter(list_of(uci.get('firewall', names.zone, 'network')), (n) => n != iface);

				if (length(nets)) {
					uci.set('firewall', names.zone, 'network', nets);
					push(kept, `zone "${fw.zone.name}" (used by other interfaces)`);
				}
				else {
					uci.delete('firewall', names.zone);
					push(removed.firewall, names.zone);
				}
			}

			for (let sec in [ names.to_lan, names.to_wan, names.allow ]) {
				if (uci.get('firewall', sec) != null) {
					uci.delete('firewall', sec);
					push(removed.firewall, sec);
				}
			}

			if (fw.zone.present && !fw.zone.managed)
				push(kept, `zone "${fw.zone.name}"`);

			if (fw.to_lan.present && !fw.to_lan.managed)
				push(kept, 'forwarding to LAN');

			if (fw.to_wan.present && !fw.to_wan.managed)
				push(kept, 'forwarding to WAN');

			if (fw.allow.present && !fw.allow.managed)
				push(kept, `WAN rule for UDP ${info.port}`);

			if (uci.get('wgpeer', server_section(iface)) != null) {
				uci.delete('wgpeer', server_section(iface));
				removed.settings = true;
			}

			if (uci.get('wgpeer', 'main', 'iface') == iface)
				uci.delete('wgpeer', 'main', 'iface');

			uci.commit('network');
			uci.commit('firewall');
			uci.commit('wgpeer');
			reload({ network: true, firewall: true });

			return { removed: removed, kept: kept };
		}
	},

	list_servers: {
		call: function() {
			const uci = open_cursor();
			const main_iface = uci.get('wgpeer', 'main', 'iface');
			const bus = connect();
			const servers = [];

			for (let iface in wireguard_ifaces(uci)) {
				const info = iface_info(uci, iface);
				const set = server_settings(uci, iface);
				const st = bus?.call(`network.interface.${iface}`, 'status', {});
				const peers = peers_of(uci, iface);
				const fw = fw_state(uci, iface, info.port);
				// IT: per un server mai configurato dall'app i flag partono da ciò
				// che il firewall fa davvero, così salvare non apre la LAN da solo.
				const known = set.configured || set.legacy;

				push(servers, {
					iface: iface,
					main: main_iface == iface,
					up: !!st?.up,
					port: info.port,
					address: info.address,
					subnet: info.subnet,
					public_key: server_pubkey(iface, info),
					peers: length(peers),
					managed_peers: length(filter(peers, (p) => managed_name(p) != null)),
					configured: set.configured || set.legacy,
					endpoint: set.endpoint,
					tunnel: set.tunnel,
					dns: set.dns,
					keepalive: set.keepalive,
					keep_configs: set.keep_configs,
					fwd_lan: known ? set.fwd_lan : fw.to_lan.present,
					fwd_wan: known ? set.fwd_wan : fw.to_wan.present,
					created: set.created,
					firewall: fw
				});
			}

			bus?.disconnect();

			return { main: main_iface, servers: servers };
		}
	},

	list_peers: {
		args: { iface: 'wg0' },
		call: function(req) {
			const ctx = open_iface(req.args?.iface);

			if (ctx.error)
				return ctx;

			const uci = ctx.uci;
			const set = server_settings(uci, req.args.iface);
			const dump = wg_dump(req.args.iface);
			const peers = [];

			for (let s in peers_of(uci, req.args.iface)) {
				const name = managed_name(s);
				const live = dump[s.public_key] ?? {};
				const ips = list_of(s.allowed_ips);

				push(peers, {
					section: s['.name'],
					name: name ?? s.description ?? s['.name'],
					description: s.description ?? '',
					ip: length(ips) ? replace(ips[0], /\/32$/, '') : null,
					public_key: s.public_key,
					disabled: s.disabled == '1',
					endpoint: live.endpoint,
					latest_handshake: live.latest_handshake ?? 0,
					rx: live.rx ?? 0,
					tx: live.tx ?? 0,
					managed: name != null,
					has_conf: name != null && stat(conf_path(name))?.type == 'file'
				});
			}

			return {
				now: time(),
				iface: req.args.iface,
				server: {
					endpoint: set.endpoint,
					tunnel: set.tunnel,
					dns: set.dns,
					keepalive: set.keepalive,
					keep_configs: set.keep_configs
				},
				peers: peers
			};
		}
	},

	add_peer: {
		args: { iface: 'wg0', name: 'name' },
		call: function(req) {
			const name = req.args?.name;

			if (!match(name ?? '', RE_NAME))
				return fail('EINVAL', 'Invalid name: use 1-32 characters among A-Z, a-z, 0-9 and _');

			const ctx = open_iface(req.args?.iface);

			if (ctx.error)
				return ctx;

			const uci = ctx.uci, info = ctx.info;

			const iface = req.args.iface;
			const set = server_settings(uci, iface);
			const section = SECTION_PREFIX + name;

			if (!info.address)
				return fail('EINVAL', `"${iface}" has no IPv4 address`);

			if (!length(set.endpoint))
				return fail('EINVAL', `No public endpoint configured for "${iface}", set it in the Servers page`);

			if (uci.get('network', section) != null)
				return fail('EEXIST', `A client named "${name}" already exists`);

			for (let s in peers_of(uci, iface))
				if (s.description == name)
					return fail('EEXIST', `A client named "${name}" already exists`);

			const ip = first_free_ip(uci, iface, info);

			if (ip == null)
				return fail('ENOSPC', 'No free address left in the VPN subnet');

			const server_key = server_pubkey(iface, info);
			const priv = wg_genkey();
			const pub = wg_pubkey(priv);
			const psk = wg_genpsk();

			if (!server_key || !priv || !pub || !psk)
				return fail('EIO', 'Unable to generate the keys');

			// Only public material goes to UCI, the private key stays in memory.
			// IT: in UCI va solo materiale pubblico, la chiave privata resta in memoria.
			uci.set('network', section, `wireguard_${iface}`);
			uci.set('network', section, 'description', name);
			uci.set('network', section, 'public_key', pub);
			uci.set('network', section, 'preshared_key', psk);
			uci.set('network', section, 'allowed_ips', [ `${ip4_str(ip)}/32` ]);
			uci.commit('network');

			const conf = build_conf({
				private_key: priv,
				address: ip4_str(ip),
				dns: set.dns,
				server_key: server_key,
				psk: psk,
				allowed_ips: client_allowed_ips(uci, set, info),
				endpoint: endpoint_str(set.endpoint, info.port),
				keepalive: set.keepalive
			});

			const saved = set.keep_configs ? save_conf(name, conf) : false;

			sync_iface(iface, wg_add_live(iface, pub, psk, ip4_str(ip)));

			return { name: name, section: section, ip: ip4_str(ip), conf: conf, saved: saved };
		}
	},

	remove_peer: {
		args: { iface: 'wg0', name: 'name' },
		call: function(req) {
			const name = req.args?.name;

			if (!match(name ?? '', RE_NAME))
				return fail('EINVAL', 'Invalid name');

			const ctx = open_iface(req.args?.iface);

			if (ctx.error)
				return ctx;

			const uci = ctx.uci, info = ctx.info;

			const section = SECTION_PREFIX + name;

			if (uci.get('network', section) != `wireguard_${req.args.iface}`)
				return fail('ENOENT', `No client named "${name}"`);

			const pub = uci.get('network', section, 'public_key');

			uci.delete('network', section);
			uci.commit('network');

			const conf_deleted = !!unlink(conf_path(name));

			sync_iface(req.args.iface, wg_remove_live(req.args.iface, pub));

			return { removed: true, conf_deleted: conf_deleted };
		}
	},

	get_config: {
		args: { iface: 'wg0', name: 'name' },
		call: function(req) {
			const name = req.args?.name;

			if (!match(name ?? '', RE_NAME))
				return fail('EINVAL', 'Invalid name');

			const ctx = open_iface(req.args?.iface);

			if (ctx.error)
				return ctx;

			const uci = ctx.uci, info = ctx.info;

			if (uci.get('network', SECTION_PREFIX + name) != `wireguard_${req.args.iface}`)
				return fail('ENOENT', `No client named "${name}"`);

			const conf = readfile(conf_path(name));

			if (conf == null)
				return fail('ENOENT', 'The configuration of this client was not kept on the router');

			return { conf: conf };
		}
	}
};

return { 'luci.wgpeer': methods };
