'use strict';
'require view';
'require dom';
'require poll';
'require rpc';
'require ui';
'require uqr';

var callStatus = rpc.declare({
	object: 'luci.wgpeer',
	method: 'status'
});

var callListPeers = rpc.declare({
	object: 'luci.wgpeer',
	method: 'list_peers',
	params: [ 'iface' ]
});

var callAddPeer = rpc.declare({
	object: 'luci.wgpeer',
	method: 'add_peer',
	params: [ 'iface', 'name' ]
});

var callRemovePeer = rpc.declare({
	object: 'luci.wgpeer',
	method: 'remove_peer',
	params: [ 'iface', 'name' ]
});

var callGetConfig = rpc.declare({
	object: 'luci.wgpeer',
	method: 'get_config',
	params: [ 'iface', 'name' ]
});

function check(res) {
	if (res && res.error)
		throw new Error(res.message || res.error);

	return res;
}

function copyText(text) {
	/* navigator.clipboard is only available in secure contexts (https) */
	/* IT: navigator.clipboard è disponibile solo in contesti sicuri (https) */
	if (navigator.clipboard && window.isSecureContext)
		return navigator.clipboard.writeText(text);

	var ta = E('textarea', { 'style': 'position:fixed;top:0;left:0;opacity:0' }, text);
	document.body.appendChild(ta);
	ta.select();

	try {
		if (!document.execCommand('copy'))
			throw new Error();
	}
	finally {
		document.body.removeChild(ta);
	}

	return Promise.resolve();
}

function downloadText(filename, text) {
	var url = URL.createObjectURL(new Blob([ text ], { type: 'text/plain' })),
	    a = E('a', { 'href': url, 'download': filename, 'style': 'display:none' });

	document.body.appendChild(a);
	a.click();
	document.body.removeChild(a);
	window.setTimeout(function() { URL.revokeObjectURL(url) }, 1000);
}

return view.extend({
	load: function() {
		return callStatus().then(function(st) {
			if (!st || !st.configured)
				return [ st, null ];

			return callListPeers(st.iface).then(function(peers) {
				return [ st, peers ];
			});
		});
	},

	showConfig: function(name, conf, saved) {
		var svg = uqr.renderSVG(conf, { pixelSize: 4, whiteColor: 'white', blackColor: 'black' });

		ui.showModal(_('Client configuration: %s').format(name), [
			saved === false
				? E('div', { 'class': 'alert-message warning' }, _('This configuration is shown only once: the private key of the client is not stored on the router. Save it now.'))
				: '',
			E('div', { 'style': 'max-width:320px;margin:0 auto' },
				Object.assign(E(svg), { style: 'width:100%;height:auto' })),
			E('pre', { 'style': 'white-space:pre-wrap;word-break:break-all' }, conf),
			E('div', { 'class': 'right' }, [
				E('button', {
					'class': 'cbi-button',
					'click': function() { downloadText(name + '.conf', conf) }
				}, _('Download .conf')),
				' ',
				E('button', {
					'class': 'cbi-button',
					'click': function(ev) {
						copyText(conf).then(function() {
							ev.target.textContent = _('Copied!');
						}).catch(function() {
							ev.target.textContent = _('Copy failed');
						});
					}
				}, _('Copy')),
				' ',
				E('button', { 'class': 'cbi-button cbi-button-neutral', 'click': ui.hideModal }, _('Close'))
			])
		]);
	},

	renderRows: function(data) {
		var self = this;

		return (data && data.peers || []).map(function(p) {
			var hs = p.latest_handshake
				? _('%s ago').format('%t'.format(Math.max(0, data.now - p.latest_handshake)))
				: E('em', {}, _('never'));

			var actions = [];

			if (p.managed && p.has_conf)
				actions.push(E('button', {
					'class': 'cbi-button cbi-button-action',
					'click': ui.createHandlerFn(self, 'handleShow', p.name)
				}, _('Show again')), ' ');

			if (p.managed)
				actions.push(E('button', {
					'class': 'cbi-button cbi-button-negative',
					'click': ui.createHandlerFn(self, 'handleRemove', p.name)
				}, _('Remove')));
			else
				actions.push(E('em', { 'title': _('Created by hand or by another tool, manage it from Network → Interfaces') }, _('manual')));

			return [
				p.name,
				p.ip || '-',
				hs,
				'%1024.2mB / %1024.2mB'.format(p.rx, p.tx),
				E('div', {}, actions)
			];
		});
	},

	updateTable: function(data) {
		cbi_update_table(this.table, this.renderRows(data), E('em', _('No clients yet')));
	},

	refresh: function() {
		return callListPeers(this.iface).then(L.bind(this.updateTable, this));
	},

	render: function(data) {
		var st = data[0] || {},
		    peers = data[1];

		if (!st.configured)
			return E([], [
				E('h2', {}, _('WireGuard Road Warrior – Clients')),
				E('p', {}, [
					_('The WireGuard server is not set up yet.'), ' ',
					E('a', { 'href': L.url('admin/vpn/wgpeer/server') }, _('Go to the Server page'))
				])
			]);

		this.iface = st.iface;
		this.table = E('table', { 'class': 'table cbi-section-table' }, [
			E('tr', { 'class': 'tr table-titles' }, [
				E('th', { 'class': 'th' }, _('Name')),
				E('th', { 'class': 'th' }, _('IP address')),
				E('th', { 'class': 'th' }, _('Latest handshake')),
				E('th', { 'class': 'th' }, _('Received / Sent')),
				E('th', { 'class': 'th cbi-section-actions' }, '')
			])
		]);

		this.updateTable(peers);
		poll.add(L.bind(this.refresh, this), 5);

		var nameInput = E('input', {
			'type': 'text',
			'class': 'cbi-input-text',
			'placeholder': _('client name, e.g. phone_marco'),
			'maxlength': 32,
			'keydown': L.bind(function(ev) {
				if (ev.keyCode == 13)
					this.handleAdd(nameInput);
			}, this)
		});

		return E([], [
			E('h2', {}, _('WireGuard Road Warrior – Clients')),
			E('p', { 'class': 'cbi-section-descr' },
				_('Interface %s, endpoint %s, %s.').format(st.iface, st.endpoint || '?',
					st.keep_configs ? _('client configurations are kept on the router') : _('client configurations are shown only once'))),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('New client')),
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, _('Name')),
					E('div', { 'class': 'cbi-value-field' }, [
						nameInput, ' ',
						E('button', {
							'class': 'cbi-button cbi-button-add',
							'click': ui.createHandlerFn(this, 'handleAdd', nameInput)
						}, _('Create')),
						E('div', { 'class': 'cbi-value-description' }, _('Letters, digits and _ only. The first free address of the VPN subnet is assigned automatically.'))
					])
				])
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('Clients')),
				this.table
			])
		]);
	},

	handleAdd: function(input, ev) {
		var name = input.value.trim();

		if (!/^[A-Za-z0-9_]{1,32}$/.test(name)) {
			ui.addNotification(null, E('p', _('Invalid name: use 1-32 characters among A-Z, a-z, 0-9 and _')), 'danger');
			return Promise.resolve();
		}

		return callAddPeer(this.iface, name).then(check).then(L.bind(function(res) {
			input.value = '';
			this.showConfig(res.name, res.conf, res.saved);
			return this.refresh();
		}, this)).catch(function(err) {
			ui.addNotification(null, E('p', _('Unable to create the client: %s').format(err.message)), 'danger');
		});
	},

	handleShow: function(name, ev) {
		return callGetConfig(this.iface, name).then(check).then(L.bind(function(res) {
			this.showConfig(name, res.conf, true);
		}, this)).catch(function(err) {
			ui.addNotification(null, E('p', err.message), 'danger');
		});
	},

	handleRemove: function(name, ev) {
		var self = this;

		ui.showModal(_('Remove client'), [
			E('p', _('Remove the client %s? It will no longer be able to connect.').format(name)),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'cbi-button', 'click': ui.hideModal }, _('Cancel')),
				' ',
				E('button', {
					'class': 'cbi-button cbi-button-negative',
					'click': ui.createHandlerFn(self, function() {
						return callRemovePeer(self.iface, name).then(check).then(function() {
							ui.hideModal();
							return self.refresh();
						}).catch(function(err) {
							ui.hideModal();
							ui.addNotification(null, E('p', _('Unable to remove the client: %s').format(err.message)), 'danger');
						});
					})
				}, _('Remove'))
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
