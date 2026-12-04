#!/usr/bin/ucode
// vpnroute: разбудить компьютер по сети (Wake-on-LAN).
//
//   ucode wake.uc <MAC> <интерфейс> [порт]
//
// Сигнал уходит широковещательно по UDP. Обычный пакет на MAC компьютера не
// дошёл бы через повторитель, который подменяет MAC устройств за собой.

'use strict';

import * as socket from 'socket';
import { popen } from 'fs';

let mac = lc(ARGV[0] || '');
let iface = ARGV[1] || 'br-lan';
if (!match(mac, /^[0-9a-f]{2}(:[0-9a-f]{2}){5}$/) || !match(iface, /^[a-zA-Z0-9_.@-]+$/)) {
	warn('Использование: wake.uc <MAC> <интерфейс> [порт]\n');
	exit(1);
}

let p = popen(`ip -4 -o addr show dev ${iface}`, 'r');
let brd = match(p ? p.read('all') || '' : '', /brd ([0-9.]+)/);
if (p)
	p.close();
if (!brd) {
	warn(`Нет широковещательного адреса у ${iface}\n`);
	exit(1);
}

// шесть байтов FF и 16 раз MAC
let one = join('', map(split(mac, ':'), (h) => chr(hex(h))));
let data = '';
for (let i = 0; i < 6; i++)
	data += chr(255);
for (let i = 0; i < 16; i++)
	data += one;

let s = socket.create(socket.AF_INET, socket.SOCK_DGRAM);
if (!s || !s.setopt(socket.SOL_SOCKET, socket.SO_BROADCAST, true) ||
    s.send(data, 0, { address: brd[1], port: int(ARGV[2] || '9') }) != 102) {
	warn(`Не удалось отправить сигнал: ${socket.error()}\n`);
	exit(1);
}
s.close();
