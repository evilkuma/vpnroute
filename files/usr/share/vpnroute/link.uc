// vpnroute: разбор ключей vless:// и сборка outbound для Xray.
// Общий модуль основного VPN (gen.uc) и удалённого доступа (remote.uc).

'use strict';

function urldecode(s) {
	if (s == null)
		return '';
	return replace(s, /%([0-9A-Fa-f]{2})/g, (m, h) => chr(hex(h)));
};

export function is_ipv4(s) {
	return match(s, /^[0-9]{1,3}(\.[0-9]{1,3}){3}$/) != null;
};

// ---------- разбор ссылки vless:// ----------

export function parse_vless(link) {
	let m = match(trim(link || ''),
		/^vless:\/\/([^@]+)@(\[[^\]]+\]|[^:\/?#]+):([0-9]+)\/?(\?[^#]*)?(#.*)?$/);
	if (!m)
		return null;

	let q = {};
	if (m[4] != null && m[4] != '') {
		for (let kv in split(substr(m[4], 1), '&')) {
			if (kv == '')
				continue;
			let i = index(kv, '=');
			let k = (i < 0) ? kv : substr(kv, 0, i);
			let v = (i < 0) ? '' : substr(kv, i + 1);
			q[urldecode(k)] = urldecode(v);
		}
	}

	return {
		uuid: urldecode(m[1]),
		host: replace(m[2], /^\[|\]$/g, ''),
		port: int(m[3]),
		q: q
	};
};

export function build_outbound(tag, s) {
	if (s.outbound_json != null && trim(s.outbound_json) != '') {
		let o;
		try {
			o = json(s.outbound_json);
		}
		catch (e) {
			warn(`vpnroute: сервер ${s['.name']}: некорректный JSON outbound\n`);
			return null;
		}
		o.tag = tag;
		return o;
	}

	let p = parse_vless(s.link);
	if (!p) {
		warn(`vpnroute: сервер ${s['.name']}: не удалось разобрать ссылку vless://\n`);
		return null;
	}

	let q = p.q;
	let net = q.type || 'tcp';
	let sec = q.security || 'none';
	let sni = q.sni || q.host || (is_ipv4(p.host) ? null : p.host);

	let user = { id: p.uuid, encryption: q.encryption || 'none' };
	if (q.flow)
		user.flow = q.flow;

	let ss = { network: net, security: sec };

	if (sec == 'tls') {
		let tls = { fingerprint: q.fp || 'chrome' };
		if (sni)
			tls.serverName = sni;
		if (q.alpn)
			tls.alpn = split(q.alpn, ',');
		if (q.allowInsecure == '1' || q.allowInsecure == 'true' || q.insecure == '1')
			tls.allowInsecure = true;
		ss.tlsSettings = tls;
	}
	else if (sec == 'reality') {
		let r = {
			fingerprint: q.fp || 'chrome',
			publicKey: q.pbk || '',
			shortId: q.sid || '',
			spiderX: q.spx || ''
		};
		if (sni)
			r.serverName = sni;
		ss.realitySettings = r;
	}

	if (net == 'ws') {
		ss.wsSettings = { path: q.path || '/' };
		if (q.host)
			ss.wsSettings.host = q.host;
	}
	else if (net == 'grpc') {
		ss.grpcSettings = { serviceName: q.serviceName || '', multiMode: q.mode == 'multi' };
	}
	else if (net == 'httpupgrade') {
		ss.httpupgradeSettings = { path: q.path || '/' };
		if (q.host)
			ss.httpupgradeSettings.host = q.host;
	}
	else if (net == 'xhttp' || net == 'splithttp') {
		let x = { path: q.path || '/', mode: q.mode || 'auto' };
		if (q.host)
			x.host = q.host;
		if (q.extra) {
			try {
				x.extra = json(q.extra);
			}
			catch (e) {
				warn(`vpnroute: сервер ${s['.name']}: параметр extra не является JSON, пропущен\n`);
			}
		}
		ss.network = 'xhttp';
		ss.xhttpSettings = x;
	}
	else if ((net == 'tcp' || net == 'raw') && q.headerType == 'http') {
		ss.tcpSettings = {
			header: {
				type: 'http',
				request: {
					path: [ q.path || '/' ],
					headers: { Host: q.host ? split(q.host, ',') : [] }
				}
			}
		};
	}

	return {
		tag: tag,
		protocol: 'vless',
		settings: { vnext: [ { address: p.host, port: p.port, users: [ user ] } ] },
		streamSettings: ss,
		_host: p.host
	};
};
