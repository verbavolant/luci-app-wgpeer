'use strict';
'require view';
'require form';
'require rpc';
'require ui';

var callDefaults = rpc.declare({
	object: 'luci.wgpeer',
	method: 'defaults'
});

var callListServers = rpc.declare({
	object: 'luci.wgpeer',
	method: 'list_servers'
});

var callSetup = rpc.declare({
	object: 'luci.wgpeer',
	method: 'setup',
	params: [ 'iface', 'port', 'subnet', 'endpoint', 'fwd_lan', 'fwd_wan', 'tunnel', 'dns', 'keepalive', 'keep_configs' ]
});

var callSetServer = rpc.declare({
	object: 'luci.wgpeer',
	method: 'set_server',
	params: [ 'iface', 'port', 'endpoint', 'fwd_lan', 'fwd_wan', 'tunnel', 'dns', 'keepalive', 'keep_configs' ]
});

var callTeardown = rpc.declare({
	object: 'luci.wgpeer',
	method: 'teardown',
	params: [ 'iface', 'confirm', 'delete_iface' ]
});

function check(res) {
	if (res && res.error)
		throw new Error(res.message || res.error);

	return res;
}

function pageUrl(path, params) {
	var q = [];

	for (var k in params)
		q.push(encodeURIComponent(k) + '=' + encodeURIComponent(params[k]));

	return L.url(path) + (q.length ? '?' + q.join('&') : '');
}

function queryParam(name) {
	var m = new RegExp('[?&]' + name + '=([^&]*)').exec(window.location.search);

	return m ? decodeURIComponent(m[1].replace(/\+/g, ' ')) : null;
}

function fwLabel(item) {
	if (!item || !item.present)
		return _('missing');

	return item.managed ? _('present') : _('present (not managed by this app)');
}

function fwSummary(s) {
	var fw = s.firewall || {}, out = [];

	out.push(fw.zone && fw.zone.present
		? (fw.zone.managed ? _('zone %s').format(fw.zone.name) : _('zone %s (not managed)').format(fw.zone.name))
		: _('no zone'));
	out.push(fw.to_lan && fw.to_lan.present ? _('LAN ok') : _('LAN no'));
	out.push(fw.to_wan && fw.to_wan.present ? _('WAN ok') : _('WAN no'));
	out.push(fw.allow && fw.allow.present ? _('UDP ok') : _('UDP no'));

	return out.join(' · ');
}

function freeIface(servers) {
	for (var i = 0; i < 100; i++) {
		var name = 'wg' + i, used = false;

		for (var j = 0; j < servers.length; j++)
			if (servers[j].iface == name)
				used = true;

		if (!used)
			return name;
	}

	return 'wg0';
}

function freeSubnet(servers) {
	var used = [];

	servers.forEach(function(s) {
		var m = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.0\/24$/.exec(s.subnet || '');

		if (m)
			used.push(m[1] + '.' + m[2] + '.' + m[3]);
	});

	for (var i = 1; i < 250; i++) {
		var net = '10.66.' + i;

		if (used.indexOf(net) < 0)
			return net + '.0/24';
	}

	return '10.66.66.0/24';
}

return view.extend({
	load: function() {
		return Promise.all([ callListServers(), callDefaults() ]);
	},

	render: function(data) {
		var res = data[0] || {},
		    def = data[1] || {},
		    servers = res.servers || [],
		    want = queryParam('iface'),
		    isNew = queryParam('new') == '1',
		    sel = null,
		    view = [];

		if (!isNew) {
			for (var i = 0; i < servers.length; i++)
				if (servers[i].iface == want)
					sel = servers[i];

			if (!sel) {
				for (var j = 0; j < servers.length; j++)
					if (!sel && servers[j].main)
						sel = servers[j];

				sel = sel || servers[0] || null;
			}
		}

		this.mode = isNew ? 'new' : (sel ? 'edit' : 'empty');
		this.sel = sel;
		this.servers = servers;

		view.push(E('h2', {}, _('WireGuard – Servers')));
		view.push(E('p', { 'class': 'cbi-section-descr' },
			_('Every WireGuard interface on this router is listed here. A server needs a public endpoint to create new clients.')));

		if (servers.length)
			view.push(this.renderTable(servers));

		if (this.mode == 'empty') {
			view.push(E('p', {}, [
				_('No WireGuard interface found.'), ' ',
				E('a', { 'href': pageUrl('admin/vpn/wgpeer/servers', { new: 1 }) }, _('Create a server'))
			]));

			return E([], view);
		}

		if (this.mode == 'edit')
			view.push(this.renderFirewall(sel));

		return this.renderForm(def, sel).then(function(node) {
			view.push(node);

			return E([], view);
		});
	},

	renderTable: function(servers) {
		var self = this;
		var rows = servers.map(function(s) {
			return E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td left' }, [ E('strong', {}, s.iface), s.main ? ' ' + _('(main)') : '' ]),
				E('td', { 'class': 'td left' }, String(s.port || '-')),
				E('td', { 'class': 'td left' }, s.address || '-'),
				E('td', { 'class': 'td left' }, String(s.peers)),
				E('td', { 'class': 'td left' }, s.up ? _('up') : _('down')),
				E('td', { 'class': 'td left' }, s.endpoint || E('em', {}, _('not set'))),
				E('td', { 'class': 'td left' }, fwSummary(s)),
				E('td', { 'class': 'td right' }, [
					E('a', { 'class': 'cbi-button cbi-button-action', 'href': pageUrl('admin/vpn/wgpeer/servers', { iface: s.iface }) }, _('Configure')),
					' ',
					E('a', { 'class': 'cbi-button', 'href': pageUrl('admin/vpn/wgpeer/clients', { iface: s.iface }) }, _('Clients')),
					' ',
					E('button', { 'class': 'cbi-button cbi-button-negative', 'click': ui.createHandlerFn(self, 'handleRemove', s) }, _('Remove'))
				])
			]);
		});

		return E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('Servers')),
			E('table', { 'class': 'table' }, [
				E('tr', { 'class': 'tr table-titles' }, [
					E('th', { 'class': 'th' }, _('Interface')),
					E('th', { 'class': 'th' }, _('Port')),
					E('th', { 'class': 'th' }, _('Address')),
					E('th', { 'class': 'th' }, _('Clients')),
					E('th', { 'class': 'th' }, _('State')),
					E('th', { 'class': 'th' }, _('Endpoint')),
					E('th', { 'class': 'th' }, _('Firewall')),
					E('th', { 'class': 'th cbi-section-actions' }, '')
				])
			].concat(rows)),
			E('div', { 'class': 'right' }, [
				E('a', { 'class': 'cbi-button cbi-button-add', 'href': pageUrl('admin/vpn/wgpeer/servers', { new: 1 }) }, _('New server'))
			])
		]);
	},

	renderFirewall: function(sel) {
		var fw = sel.firewall || {};

		return E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('Firewall status')),
			E('table', { 'class': 'table' }, [
				E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td left', 'width': '33%' }, _('Zone')),
					E('td', { 'class': 'td left' }, [ fwLabel(fw.zone), fw.zone && fw.zone.name ? ' — %s'.format(fw.zone.name) : '' ]) ]),
				E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td left' }, _('Forwarding to LAN')),
					E('td', { 'class': 'td left' }, fwLabel(fw.to_lan)) ]),
				E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td left' }, _('Forwarding to WAN')),
					E('td', { 'class': 'td left' }, fwLabel(fw.to_wan)) ]),
				E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td left' }, _('WAN rule for the port')),
					E('td', { 'class': 'td left' }, fwLabel(fw.allow)) ])
			])
		]);
	},

	renderForm: function(def, sel) {
		var isNew = !sel,
		    values = {
			iface: sel ? sel.iface : freeIface(this.servers),
			port: String(sel ? sel.port : def.port),
			subnet: sel ? (sel.subnet || '') : freeSubnet(this.servers),
			endpoint: sel ? (sel.endpoint || '') : (def.endpoint || ''),
			fwd_lan: (sel ? sel.fwd_lan : def.fwd_lan) ? '1' : '0',
			fwd_wan: (sel ? sel.fwd_wan : def.fwd_wan) ? '1' : '0',
			tunnel: sel ? sel.tunnel : def.tunnel,
			dns: sel ? sel.dns : def.dns,
			keepalive: String(sel ? sel.keepalive : def.keepalive),
			keep_configs: (sel ? sel.keep_configs : def.keep_configs) ? '1' : '0'
		};

		var m = new form.JSONMap({ server: values },
			isNew ? _('New WireGuard server') : _('WireGuard server %s').format(sel.iface),
			isNew
				? _('Creates the WireGuard interface, its keys, a firewall zone and the forwarding rules.')
				: (sel.created
					? _('This server was created by this app. Changes apply to the interface and its firewall sections.')
					: _('This interface already exists and was not created by this app: only its settings and the firewall sections created by this app are changed.')));

		var s = m.section(form.NamedSection, 'server', 'server', _('Server'));
		var o;

		o = s.option(form.Value, 'iface', _('Interface name'));
		o.readonly = !isNew;
		o.rmempty = false;
		o.validate = function(section_id, value) {
			return /^[A-Za-z][A-Za-z0-9_]{0,10}$/.test(value) ? true : _('Use 1-11 characters: letters, digits and _ (starting with a letter)');
		};

		o = s.option(form.Value, 'port', _('UDP port'));
		o.datatype = 'port';
		o.rmempty = false;

		o = s.option(form.Value, 'subnet', _('VPN subnet'), _('A /24 network; the router takes the .1 address.'));
		o.readonly = !isNew;
		o.rmempty = !isNew;
		o.validate = function(section_id, value) {
			if (!isNew)
				return true;

			var mm = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.0\/24$/.exec(value);

			return (mm && +mm[1] <= 255 && +mm[2] <= 255 && +mm[3] <= 255) ? true : _('Expecting a /24 network, e.g. 10.66.66.0/24');
		};

		o = s.option(form.Value, 'endpoint', _('Public endpoint'), _('Host name or public IP address the clients connect to.'));
		o.datatype = 'host';
		o.rmempty = !isNew;

		s = m.section(form.NamedSection, 'server', 'server', _('Firewall'));

		o = s.option(form.Flag, 'fwd_lan', _('Allow clients to reach the LAN'));
		o = s.option(form.Flag, 'fwd_wan', _('Allow clients to reach the Internet'));

		s = m.section(form.NamedSection, 'server', 'server', _('Client defaults'));

		o = s.option(form.ListValue, 'tunnel', _('Routing'));
		o.value('full', _('Full tunnel – all traffic through the VPN (0.0.0.0/0, ::/0)'));
		o.value('split', _('Split tunnel – only LAN and VPN subnets'));

		o = s.option(form.DynamicList, 'dns', _('DNS servers'));
		o.datatype = 'ipaddr';

		o = s.option(form.Value, 'keepalive', _('Persistent keepalive'), _('Seconds, 0 disables it.'));
		o.datatype = 'range(0,65535)';
		o.rmempty = false;

		o = s.option(form.Flag, 'keep_configs', _('Keep client configurations on the router'),
			_('When enabled the client .conf files (including their private keys) are stored in /etc/wireguard/clients with mode 600 and can be shown again.'));

		this.map = m;

		return m.render();
	},

	handleSaveApply: function(ev) {
		var m = this.map,
		    self = this;

		if (!m)
			return Promise.resolve();

		return m.save(null, true).then(function() {
			var get = function(opt) { return m.data.get('json', 'server', opt); };
			var dns = get('dns') || [];

			dns = Array.isArray(dns) ? dns : [ dns ];

			if (self.mode == 'new') {
				for (var i = 0; i < self.servers.length; i++)
					if (self.servers[i].iface == get('iface'))
						throw new Error(_('The interface %s already exists, configure it from the server list.').format(get('iface')));

				return callSetup(get('iface'), parseInt(get('port'), 10), get('subnet'), get('endpoint'),
					get('fwd_lan') == '1', get('fwd_wan') == '1', get('tunnel'), dns,
					parseInt(get('keepalive'), 10), get('keep_configs') == '1');
			}

			return callSetServer(self.sel.iface, parseInt(get('port'), 10), get('endpoint'),
				get('fwd_lan') == '1', get('fwd_wan') == '1', get('tunnel'), dns,
				parseInt(get('keepalive'), 10), get('keep_configs') == '1');
		}).then(check).then(function(res) {
			window.location.href = pageUrl('admin/vpn/wgpeer/servers', { iface: res.iface });
		}).catch(function(err) {
			ui.addNotification(null, E('p', _('Unable to save: %s').format(err.message)), 'danger');
		});
	},

	handleRemove: function(s, ev) {
		var self = this,
		    cb = E('input', { 'type': 'checkbox' });

		cb.checked = !!(s.created || s.main);

		return new Promise(function(resolve) {
			ui.showModal(_('Remove server %s').format(s.iface), [
				E('p', _('This removes the clients created by this app, their stored configurations, the firewall sections created by this app and the settings of this server.')),
				E('label', { 'style': 'display:block;margin:.5em 0' }, [
					cb, ' ', _('Also delete the WireGuard interface %s').format(s.iface)
				]),
				E('div', { 'class': 'right' }, [
					E('button', { 'class': 'cbi-button', 'click': function() { ui.hideModal(); resolve(); } }, _('Cancel')),
					' ',
					E('button', {
						'class': 'cbi-button cbi-button-negative',
						'click': ui.createHandlerFn(self, function() {
							return callTeardown(s.iface, true, cb.checked).then(check).then(function(res) {
								ui.hideModal();
								ui.addNotification(null, E('p', _('Removed %d clients and %d firewall sections.').format(res.removed.peers, res.removed.firewall.length)), 'info');

								if (res.kept && res.kept.length)
									ui.addNotification(null, E('p', _('Left untouched: %s').format(res.kept.join(', '))), 'warning');

								window.location.href = pageUrl('admin/vpn/wgpeer/servers');
							}).catch(function(err) {
								ui.hideModal();
								ui.addNotification(null, E('p', _('Unable to remove: %s').format(err.message)), 'danger');
							}).finally(resolve);
						})
					}, _('Remove'))
				])
			]);
		});
	},

	handleSave: null,
	handleReset: null
});
