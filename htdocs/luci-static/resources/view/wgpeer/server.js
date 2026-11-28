'use strict';
'require view';
'require dom';
'require form';
'require rpc';
'require ui';

var callDefaults = rpc.declare({
	object: 'luci.wgpeer',
	method: 'defaults'
});

var callStatus = rpc.declare({
	object: 'luci.wgpeer',
	method: 'status',
	params: [ 'iface' ]
});

var callSetup = rpc.declare({
	object: 'luci.wgpeer',
	method: 'setup',
	params: [ 'iface', 'port', 'subnet', 'endpoint', 'fwd_lan', 'fwd_wan', 'tunnel', 'dns', 'keepalive', 'keep_configs' ]
});

var callTeardown = rpc.declare({
	object: 'luci.wgpeer',
	method: 'teardown',
	params: [ 'iface', 'confirm' ]
});

function check(res) {
	if (res && res.error)
		throw new Error(res.message || res.error);

	return res;
}

function fwLabel(item) {
	if (!item || !item.present)
		return E('em', {}, _('missing'));

	return item.managed ? _('present') : _('present (not managed by this app)');
}

return view.extend({
	load: function() {
		return Promise.all([ callDefaults(), callStatus() ]);
	},

	renderStatus: function(st) {
		var fw = st.firewall || {};

		return E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('Server status')),
			E('table', { 'class': 'table' }, [
				E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td left', 'width': '33%' }, _('Interface')),
					E('td', { 'class': 'td left' }, '%s (%s)'.format(st.iface, st.up ? _('up') : _('down'))) ]),
				E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td left' }, _('Address')),
					E('td', { 'class': 'td left' }, st.address || '-') ]),
				E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td left' }, _('Listen port')),
					E('td', { 'class': 'td left' }, String(st.port || '-')) ]),
				E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td left' }, _('Public key')),
					E('td', { 'class': 'td left' }, E('code', {}, st.public_key || '-')) ]),
				E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td left' }, _('Clients')),
					E('td', { 'class': 'td left' }, String(st.peers)) ]),
				E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td left' }, _('Firewall zone')),
					E('td', { 'class': 'td left' }, [ fwLabel(fw.zone), fw.zone && fw.zone.name ? ' — %s'.format(fw.zone.name) : '' ]) ]),
				E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td left' }, _('Forwarding to LAN')),
					E('td', { 'class': 'td left' }, fwLabel(fw.to_lan)) ]),
				E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td left' }, _('Forwarding to WAN')),
					E('td', { 'class': 'td left' }, fwLabel(fw.to_wan)) ]),
				E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td left' }, _('WAN rule for the port')),
					E('td', { 'class': 'td left' }, fwLabel(fw.allow)) ])
			]),
			E('div', { 'class': 'right' }, [
				E('button', {
					'class': 'cbi-button cbi-button-negative',
					'click': ui.createHandlerFn(this, 'handleRemoveAll', st.iface)
				}, _('Remove everything'))
			])
		]);
	},

	render: function(data) {
		var def = data[0] || {},
		    st = data[1] || {},
		    configured = st.configured,
		    m, s, o;

		this.status = st;

		var values = {
			iface: configured ? st.iface : def.iface,
			port: String(configured ? st.port : def.port),
			subnet: configured ? st.subnet : def.subnet,
			endpoint: st.endpoint || def.endpoint,
			fwd_lan: configured ? (st.firewall.to_lan.present ? '1' : '0') : '1',
			fwd_wan: configured ? (st.firewall.to_wan.present ? '1' : '0') : '1',
			tunnel: st.managed ? st.tunnel : def.tunnel,
			dns: st.managed ? st.dns : def.dns,
			keepalive: String(st.managed ? st.keepalive : def.keepalive),
			keep_configs: st.keep_configs ? '1' : '0'
		};

		m = new form.JSONMap({ server: values }, _('WireGuard Road Warrior – Server'),
			configured
				? _('The WireGuard server is set up. You can change the port, the public endpoint and the defaults used for new clients.')
				: _('One-time setup of a WireGuard server for remote clients: interface, keys and firewall are created for you.'));

		s = m.section(form.NamedSection, 'server', 'server', _('Server'));

		o = s.option(form.Value, 'iface', _('Interface name'));
		o.readonly = configured;
		o.rmempty = false;
		o.validate = function(section_id, value) {
			return /^[A-Za-z][A-Za-z0-9_]{0,10}$/.test(value) ? true : _('Use 1-11 characters: letters, digits and _ (starting with a letter)');
		};

		o = s.option(form.Value, 'port', _('UDP port'));
		o.datatype = 'port';
		o.rmempty = false;

		o = s.option(form.Value, 'subnet', _('VPN subnet'), _('A /24 network; the router takes the .1 address.'));
		o.readonly = configured;
		o.rmempty = false;
		o.validate = function(section_id, value) {
			if (configured)
				return true;

			var m = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.0\/24$/.exec(value);

			return (m && +m[1] <= 255 && +m[2] <= 255 && +m[3] <= 255) ? true : _('Expecting a /24 network, e.g. 10.66.66.0/24');
		};

		o = s.option(form.Value, 'endpoint', _('Public endpoint'), _('Host name or public IP address the clients connect to. Defaults to the Dynamic DNS host name.'));
		o.datatype = 'host';
		o.rmempty = false;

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
			_('When enabled the client .conf files (including their private keys) are stored in /etc/wireguard/clients with mode 600 and can be shown again. When disabled each configuration is shown only once.'));

		this.map = m;

		return m.render().then(L.bind(function(node) {
			return E([], [ configured ? this.renderStatus(st) : '', node ]);
		}, this));
	},

	handleSaveApply: function(ev) {
		var m = this.map;

		return m.save(null, true).then(function() {
			var get = function(opt) { return m.data.get('json', 'server', opt); };
			var dns = get('dns') || [];

			return callSetup(
				get('iface'),
				parseInt(get('port'), 10),
				get('subnet'),
				get('endpoint'),
				get('fwd_lan') == '1',
				get('fwd_wan') == '1',
				get('tunnel'),
				Array.isArray(dns) ? dns : [ dns ],
				parseInt(get('keepalive'), 10),
				get('keep_configs') == '1'
			);
		}).then(check).then(L.bind(function(res) {
			return this.load().then(L.bind(this.render, this)).then(function(node) {
				dom.content(document.querySelector('#view'), node);

				ui.addNotification(null, E('p', res.result == 'created'
					? _('The WireGuard server has been created.')
					: _('The WireGuard server has been updated.')), 'info');

				(res.warnings || []).forEach(function(w) {
					ui.addNotification(null, E('p', w), 'warning');
				});
			});
		}, this)).catch(function(err) {
			ui.addNotification(null, E('p', _('Unable to save: %s').format(err.message)), 'danger');
		});
	},

	handleRemoveAll: function(iface, ev) {
		var self = this;

		return new Promise(function(resolve) {
			ui.showModal(_('Remove everything'), [
				E('p', _('This removes the interface %s, all its clients, the stored client configurations and the firewall sections created by this app. Clients will no longer be able to connect.').format(iface)),
				E('div', { 'class': 'right' }, [
					E('button', { 'class': 'cbi-button', 'click': function() { ui.hideModal(); resolve(); } }, _('Cancel')),
					' ',
					E('button', {
						'class': 'cbi-button cbi-button-negative',
						'click': ui.createHandlerFn(self, function() {
							return callTeardown(iface, true).then(check).then(function(res) {
								ui.hideModal();
								return self.load().then(L.bind(self.render, self)).then(function(node) {
									dom.content(document.querySelector('#view'), node);
									ui.addNotification(null, E('p', _('Removed %d clients and %d firewall sections.').format(res.removed.peers, res.removed.firewall.length)), 'info');

									if (res.kept && res.kept.length)
										ui.addNotification(null, E('p', _('Left untouched because not created by this app: %s').format(res.kept.join(', '))), 'warning');
								});
							}).catch(function(err) {
								ui.hideModal();
								ui.addNotification(null, E('p', _('Unable to remove: %s').format(err.message)), 'danger');
							}).finally(resolve);
						})
					}, _('Remove everything'))
				])
			]);
		});
	},

	handleSave: null,
	handleReset: null
});
