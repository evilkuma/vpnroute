'use strict';
'require baseclass';
'require uci';
'require dom';
'require poll';
'require vpnroute.core as core';

// Удалённый доступ: рабочий стол домашнего ПК (RDP) через свой VPN-сервер.
// Роутер держит подключение к серверу, сервер пускает в него разрешённых.

function normMac(m) {
	return String(m || '').trim().toUpperCase().replace(/-/g, ':');
}

function parseKey(link) {
	const m = String(link || '').trim().match(/^vless:\/\/[^@]+@(\[[^\]]+\]|[^:\/?#]+):(\d+)[^?#]*(?:\?([^#]*))?/);
	if (!m)
		return null;
	const q = {};
	(m[3] || '').split('&').forEach(function(kv) {
		const i = kv.indexOf('=');
		if (i > 0)
			try { q[kv.substring(0, i)] = decodeURIComponent(kv.substring(i + 1)); } catch (e) {}
	});
	return { server: m[1] + ':' + m[2], home: !!q.home, address: q.rdp || '' };
}

return baseclass.extend({
	render: function(ctx) {
		this.ctx = ctx;
		this.box = E('div');
		this.state = E('div', { 'aria-live': 'polite' }, E('p', { 'class': 'muted' }, _('Узнаю состояние…')));
		return core.runJson([ 'trace', 'devices' ]).catch(function() { return []; }).then(L.bind(function(list) {
			this.devices = list;
			this.draw();
			return this.box;
		}, this));
	},

	mounted: function() {
		this.refresh();
		if (!this.pollFn) {
			this.pollFn = L.bind(this.refresh, this);
			poll.add(this.pollFn, 5);
		}
	},

	leave: function() {
		if (this.pollFn) {
			poll.remove(this.pollFn);
			this.pollFn = null;
		}
	},

	conf: function(k) {
		return uci.get('vpnroute', 'remote', k) || '';
	},

	save: function(values) {
		if (!uci.get('vpnroute', 'remote'))
			uci.add('vpnroute', 'remote', 'remote');
		Object.keys(values).forEach(function(k) { uci.set('vpnroute', 'remote', k, values[k]); });
		return core.apply().then(L.bind(this.refresh, this));
	},

	// Компьютеры из выданных адресов DHCP: там настоящий MAC. В подсказках LuCI
	// повторитель подставляет свой, и один ПК виден дважды.
	computers: function() {
		const cur = normMac(this.conf('mac')), names = {};
		uci.sections('vpnroute', 'device').forEach(function(d) { names[normMac(d.mac)] = d.name; });
		const res = this.devices.map(function(d) {
			const mac = normMac(d.mac);
			return { mac: mac, ip: d.ip, name: names[mac] || d.name || '' };
		});
		if (cur && !res.some(function(c) { return c.mac === cur; }))
			res.push({ mac: cur, ip: this.conf('ip'), name: names[cur] || _('Выбранный ПК') });
		return res.sort(function(a, b) { return (!!b.name - !!a.name) || a.name.localeCompare(b.name); });
	},

	draw: function() {
		const self = this;
		const link = this.conf('link'), key = parseKey(link), mac = normMac(this.conf('mac'));
		const ready = !!(key && mac);
		const on = this.conf('enabled') === '1';

		const list = this.computers();
		const pc = E('select', { 'class': 'vr-select', 'aria-label': _('Компьютер') },
			[ E('option', { 'value': '' }, _('Выберите компьютер')) ].concat(list.map(function(c) {
				return E('option', { 'value': c.mac }, (c.name || _('Без имени')) + (c.ip ? ', ' + c.ip : ''));
			})));
		pc.value = mac;
		pc.addEventListener('change', function() {
			const c = list.filter(function(x) { return x.mac === pc.value; })[0];
			// без компьютера доступ включённым не оставляем
			const v = { mac: pc.value, ip: (c && c.ip) || '' };
			if (!pc.value)
				v.enabled = '0';
			self.save(v);
			self.draw();
		});

		dom.content(this.box, [
			E('section', { 'class': 'vr-section' }, [
				E('div', { 'class': 'vr-sh' }, [
					E('h2', {}, _('Рабочий стол домашнего ПК')),
					E('div', { 'class': 'vr-actions' }, E('label', { 'class': 'vr-master' }, [ on ? _('Включён') : _('Выключен'), this.toggle(on, ready) ])),
					E('p', {}, _('Подключайтесь к своему компьютеру откуда угодно с включённым VPN. Роутер открывает только рабочий стол выбранного ПК, другие устройства дома остаются недоступны.'))
				]),
				ready ? this.state : E('p', { 'class': 'vr-note' }, _('Чтобы включить доступ, выберите компьютер и вставьте ключ с сервера.'))
			]),
			E('section', { 'class': 'vr-section' }, [
				E('div', { 'class': 'vr-setting' }, [
					E('div', { 'class': 'text' }, [ E('div', { 'class': 't' }, _('Компьютер')),
						E('div', { 'class': 's' }, _('Если он спит, роутер разбудит его при подключении. Для этого ПК должен быть подключён кабелем, а пробуждение по сети — разрешено в BIOS и Windows.')) ]),
					E('div', { 'class': 'ctl' }, pc)
				]),
				E('div', { 'class': 'vr-setting' }, [
					E('div', { 'class': 'text' }, [ E('div', { 'class': 't' }, _('Ключ с сервера')),
						E('div', { 'class': 's' }, key ? _('Сервер %s').format(key.server) : _('Возьмите в панели сервера: Настройки, раздел «Удалённый доступ к ПК», кнопка «Ключ для роутера».')) ]),
					E('div', { 'class': 'ctl sw' }, core.button(key ? _('Заменить ключ') : _('Вставить ключ'), function() { self.editKey(); }, key ? '' : 'primary'))
				])
			]),
			E('details', { 'class': 'vr-details vr-section', 'open': on ? null : '' }, [
				E('summary', {}, _('Как подключиться')),
				E('ol', {}, [
					E('li', {}, _('На домашнем ПК включите удалённый рабочий стол: Параметры Windows, Система, Удалённый рабочий стол. Вход идёт по паролю учётной записи, ПИН-код не подойдёт.')),
					E('li', {}, _('На ноутбуке или телефоне включите VPN своим обычным ключом. На компьютере нужен режим TUN.')),
					E('li', {}, key && key.address
						? [ _('В программе удалённого рабочего стола введите адрес '), E('b', {}, key.address), '.' ]
						: _('В программе удалённого рабочего стола введите адрес, указанный в панели сервера.'))
				])
			])
		]);
	},

	toggle: function(on, ready) {
		const self = this;
		const sw = core.switch(on, function(v) {
			self.save({ enabled: v ? '1' : '0' }).then(function() {
				core.toast(v ? _('Удалённый доступ включён') : _('Удалённый доступ выключен'));
			});
			self.draw();
		}, _('Удалённый доступ'), true);
		sw.querySelector('input').disabled = !ready && !on;
		return sw;
	},

	editKey: function() {
		const self = this;
		const input = E('textarea', { 'class': 'vr-textarea', 'rows': '4', 'spellcheck': 'false', 'placeholder': 'vless://…' });
		const err = E('p', { 'class': 'small', 'style': 'color:var(--alert)' });
		core.modal(_('Ключ с сервера'), [ core.field(_('Ключ для роутера'), input, _('Не ключ пользователя VPN, а отдельный: кнопка «Ключ для роутера» в панели сервера.')), err ], [
			{ label: _('Отмена'), cls: 'quiet' },
			{ label: _('Сохранить'), cls: 'primary', fn: function() {
				const v = input.value.trim(), k = parseKey(v);
				if (!k)
					err.textContent = _('Ключ не распознан. Скопируйте его целиком, он начинается с vless://');
				else if (!k.home)
					err.textContent = _('Это ключ обычного пользователя VPN. Нужен «Ключ для роутера» из раздела «Удалённый доступ к ПК».');
				else {
					const p = self.save({ link: v });
					self.draw();
					return p;
				}
				input.classList.add('bad');
				input.focus();
				return false;
			} }
		]);
	},

	// ---------- состояние ----------

	refresh: function() {
		return core.runJson([ 'remote', 'status' ]).then(L.bind(this.drawState, this)).catch(L.bind(function(e) {
			dom.content(this.state, E('p', { 'class': 'vr-note alert' }, _('Не удалось узнать состояние: %s').format(e.message)));
		}, this));
	},

	drawState: function(s) {
		const row = function(tone, name, text) {
			return E('li', { 'class': 'vr-row' }, [
				E('div', { 'class': 'main' }, [ E('span', { 'class': 'vr-st ' + tone }, name), E('div', { 'class': 's' }, text) ])
			]);
		};
		const rows = [];
		if (!s.enabled)
			rows.push(row('', _('Связь с сервером'), _('Доступ выключен, подключиться снаружи нельзя.')));
		else if (!s.running)
			rows.push(row('bad', _('Связь с сервером'), _('Служба не запустилась. Причина — в журнале на вкладке «Диагностика».')));
		else if (!s.connected)
			rows.push(row('warn', _('Связь с сервером'), _('Подключаюсь к %s. Если это длится больше минуты, проверьте, что доступ включён в панели сервера и ключ не менялся.').format(s.server)));
		else
			rows.push(row('ok', _('Связь с сервером'), _('Роутер подключён к %s.').format(s.server)));

		const pc = s.pc || {};
		if (pc.rdp)
			rows.push(row('ok', _('Компьютер'), _('%s, удалённый рабочий стол отвечает.').format(pc.ip)));
		else if (pc.online)
			rows.push(row('bad', _('Компьютер'), _('%s в сети, но удалённый рабочий стол выключен или закрыт брандмауэром Windows.').format(pc.ip)));
		else
			rows.push(row('warn', _('Компьютер'), s.wake
				? _('Выключен или спит. При подключении роутер попробует его разбудить, это займёт до минуты.')
				: _('Выключен или спит. Роутер не может его разбудить: не установлен пакет ucode-mod-socket.')));

		if (s.last)
			rows.push(row('', _('Последнее подключение'), _('%s с адреса %s').format(new Date(s.last.time * 1000).toLocaleString('ru-RU', { dateStyle: 'medium', timeStyle: 'short' }), s.last.from)));

		dom.content(this.state, [
			E('ul', { 'class': 'vr-rows' }, rows),
			s.wake && !pc.rdp && !pc.online ? E('div', { 'style': 'margin-top:12px' }, core.button(_('Разбудить сейчас'), function() {
				return core.run([ 'remote', 'wake' ]).then(function(t) { core.toast(t); }).catch(function(e) { core.toast(e.message, 'err'); });
			})) : ''
		]);
	}
});
