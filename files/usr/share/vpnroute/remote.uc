#!/usr/bin/ucode
// vpnroute: удалённый доступ к домашнему ПК (RDP).
//
//   ucode remote.uc gen      записать конфигурацию Xray для службы vpnroute-remote
//   ucode remote.uc status   состояние в JSON для LuCI
//
// Роутер сам подключается к серверу (обратный канал VLESS), поэтому «белый» IP
// не нужен. Сервер передаёт в канал подключения разрешённых пользователей.
// Что бы ни пришло из канала, роутер открывает только порт 3389 выбранного ПК.

'use strict';

import { cursor } from 'uci';
import { readfile, writefile, rename, mkdir, popen, lsdir, readlink, access } from 'fs';
import { parse_vless, build_outbound, is_ipv4 } from './link.uc';

const RUN_DIR = '/var/etc/vpnroute';
const CONF = RUN_DIR + '/remote.json';
const LAST = '/tmp/vpnroute-remote.last';
const UP = '/tmp/vpnroute-remote.up';
const RDP = 3389;

let uci = cursor();
uci.load('vpnroute');
uci.load('dhcp');

function opt(name) {
	return trim(uci.get('vpnroute', 'remote', name) || '');
}

function sh(cmd) {
	let p = popen(cmd, 'r');
	if (!p)
		return '';
	let out = p.read('all') || '';
	p.close();
	return trim(out);
}

let mac = lc(opt('mac'));
if (!match(mac, /^[0-9a-f]{2}(:[0-9a-f]{2}){5}$/))
	mac = '';

// Адрес ПК сейчас: закреплённый в DHCP, выданный по DHCP или видимый в сети
function pc_ip() {
	let ip = null;
	uci.foreach('dhcp', 'host', (s) => {
		let macs = type(s.mac) == 'array' ? s.mac : split(s.mac || '', ' ');
		for (let m in macs)
			if (lc(m) == mac && is_ipv4(s.ip || ''))
				ip = s.ip;
	});
	if (ip)
		return ip;
	for (let line in split(readfile('/tmp/dhcp.leases') || '', '\n')) {
		let f = split(line, ' ');
		if (length(f) >= 3 && lc(f[1]) == mac && is_ipv4(f[2]))
			return f[2];
	}
	for (let line in split(readfile('/proc/net/arp') || '', '\n')) {
		let m = match(line, /^([0-9.]+)[[:space:]]+[^[:space:]]+[[:space:]]+0x2[[:space:]]+([0-9a-fA-F:]+)/);
		if (m && lc(m[2]) == mac)
			return m[1];
	}
	return is_ipv4(opt('ip')) ? opt('ip') : null;
}

function fail(msg) {
	warn(msg + '
');
	exit(1);
}

function gen() {
	if (!mac)
		die('не выбран компьютер\n');
	let link = parse_vless(opt('link'));
	if (!link)
		die('не вставлен ключ с сервера или он повреждён\n');
	let ip = pc_ip();
	if (!ip)
		die('роутер не знает адрес компьютера: включите его и подключите к сети\n');

	let o = build_outbound('home-link', { '.name': 'remote', link: opt('link') });
	let user = o.settings.vnext[0].users[0];
	// reverse указывается только в короткой форме настроек VLESS
	o.settings = { address: link.host, port: link.port, id: user.id, encryption: user.encryption, reverse: { tag: 'home-in' } };
	if (user.flow)
		o.settings.flow = user.flow;
	delete o._host;

	let conf = {
		// info: по этим сообщениям remote-run.sh узнаёт, что сервер принял ключ
		log: { loglevel: 'info' },
		outbounds: [
			// первый outbound — для всего, что не подошло под правило
			{ tag: 'block', protocol: 'blackhole' },
			o,
			{ tag: 'pc', protocol: 'freedom', settings: {
				redirect: `${ip}:${RDP}`,
				finalRules: [ { action: 'allow', network: 'tcp', ip: [ ip ], port: `${RDP}` } ]
			} }
		],
		routing: { rules: [
			{ type: 'field', inboundTag: [ 'home-in' ], network: 'tcp', port: `${RDP}`, outboundTag: 'pc' }
		] }
	};
	mkdir(RUN_DIR);
	let text = sprintf('%.J', conf) + '\n';
	if (readfile(CONF) != text) {
		writefile(CONF + '.tmp', text);
		rename(CONF + '.tmp', CONF);
	}
}

// Есть ли у процесса установленное соединение с портом сервера
function linked(pid, port) {
	let inodes = {};
	for (let fd in lsdir(`/proc/${pid}/fd`) || []) {
		let m = match(readlink(`/proc/${pid}/fd/${fd}`) || '', /^socket:\[([0-9]+)\]$/);
		if (m)
			inodes[m[1]] = true;
	}
	let suffix = sprintf(':%04X', port);
	for (let f in [ '/proc/net/tcp', '/proc/net/tcp6' ])
		for (let line in split(readfile(f) || '', '\n')) {
			let c = split(trim(line), /[[:space:]]+/);
			// 01 — ESTABLISHED
			if (length(c) > 9 && c[3] == '01' && inodes[c[9]] && substr(c[2], -5) == suffix)
				return true;
		}
	return false;
}

function status() {
	let link = parse_vless(opt('link'));
	let res = {
		enabled: opt('enabled') == '1',
		running: false, connected: false,
		server: link ? `${link.host}:${link.port}` : '',
		// параметры добавляет панель сервера; у обычных ключей их нет
		address: link ? (link.q.rdp || '') : '',
		home_key: !!(link && link.q.home),
		pc: { mac: mac, ip: null, online: false, rdp: false },
		wake: !!access('/usr/lib/ucode/socket.so')
	};
	let pid = split(sh(`pgrep -f '[r]un -c ${CONF}'`), '\n')[0];
	if (pid) {
		res.running = true;
		// соединение сервер держит и с неверным ключом, поэтому нужен ещё его отклик
		res.connected = link && access(UP) ? linked(pid, link.port) : false;
	}
	if (mac)
		res.pc.ip = pc_ip();
	if (res.pc.ip) {
		res.pc.rdp = +sh(`curl -s -m 2 --noproxy '*' -o /dev/null -w '%{time_connect}' 'http://${res.pc.ip}:${RDP}/'`) > 0;
		res.pc.online = res.pc.rdp || match(sh(`ip neigh show ${res.pc.ip}`), /REACHABLE|DELAY|PROBE/) != null;
	}
	let l = split(trim(readfile(LAST) || ''), ' ');
	if (length(l) == 2)
		res.last = { time: int(l[0]), from: l[1] };
	print(sprintf('%J', res), '\n');
}

if (ARGV[0] == 'gen')
	gen();
else if (ARGV[0] == 'status')
	status();
else {
	warn('Использование: remote.uc gen|status\n');
	exit(1);
}
