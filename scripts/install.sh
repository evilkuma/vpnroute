#!/bin/sh
# vpnroute: установка на роутер OpenWrt (24.10 с opkg или 25.12+ с apk).
# Запускается на роутере из распакованной копии репозитория:
#   sh /tmp/vpnroute/scripts/install.sh [--no-deps]

set -e
# Обновление из LuCI запускает установку в фоне со строгой маской (077):
# без этого файлы интерфейса получат права 600 и веб-сервер ответит 403
umask 022

SRC="$(cd "$(dirname "$0")/.." && pwd)"
FILES="$SRC/files"
DEPS="xray-core kmod-nft-tproxy ip-full ucode ucode-mod-uci ucode-mod-fs curl"
SERVERS_FILE=/etc/vpnroute/dnsmasq.servers
NO_DEPS=0

for a in "$@"; do
	case "$a" in
		--no-deps) NO_DEPS=1 ;;
	esac
done

log() { echo "[vpnroute] $*"; }
die() { echo "[vpnroute] ОШИБКА: $*" >&2; exit 1; }

[ -d "$FILES" ] || die "не найден каталог $FILES"
[ "$(id -u)" = 0 ] || die "нужны права root"

# ---------- зависимости ----------
if [ "$NO_DEPS" = 0 ]; then
	if command -v apk >/dev/null 2>&1; then
		log "менеджер пакетов: apk"
		missing=""
		for p in $DEPS; do apk info -e "$p" >/dev/null 2>&1 || missing="$missing $p"; done
		if [ -n "$missing" ]; then
			log "устанавливаю:$missing"
			apk update
			# shellcheck disable=SC2086
			apk add $missing
		fi
	elif command -v opkg >/dev/null 2>&1; then
		log "менеджер пакетов: opkg"
		missing=""
		for p in $DEPS; do opkg list-installed | grep -q "^$p " || missing="$missing $p"; done
		if [ -n "$missing" ]; then
			log "устанавливаю:$missing"
			opkg update
			# shellcheck disable=SC2086
			opkg install $missing
		fi
	else
		die "не найден ни apk, ни opkg"
	fi
fi

# будит ПК при удалённом подключении; без него всё остальное работает
if [ "$NO_DEPS" = 0 ] && [ ! -f /usr/lib/ucode/socket.so ]; then
	{ apk add ucode-mod-socket || opkg install ucode-mod-socket; } >/dev/null 2>&1 || log "ucode-mod-socket не установлен: роутер не сможет будить ПК"
fi

command -v xray >/dev/null 2>&1 || die "xray не установлен"
log "версия Xray: $(xray version 2>/dev/null | head -n1)"

# Штатная служба пакета xray-core нам не нужна: Xray запускает vpnroute
if [ -x /etc/init.d/xray ]; then
	/etc/init.d/xray stop 2>/dev/null || true
	/etc/init.d/xray disable 2>/dev/null || true
fi

# ---------- файлы ----------
log "проверяю скрипты"
# Синтаксическая ошибка в ucode ломает генерацию правил и админку. Проверяем
# до копирования, чтобы роутер остался на рабочей версии.
for f in "$FILES"/usr/share/vpnroute/*.uc; do
	# модули (без #!) проверяются через импортирующие их скрипты:
	# отдельно они не компилируются
	head -n1 "$f" | grep -q '^#!' || continue
	# модуль socket необязателен, без него wake.uc не проверить
	[ "${f##*/}" = wake.uc ] && [ ! -f /usr/lib/ucode/socket.so ] && continue
	out="$(ucode -c -o /tmp/vpnroute-check.bin "$f" 2>&1)" || {
		rm -f /tmp/vpnroute-check.bin
		die "ошибка в ${f#$FILES}, установка отменена, файлы не изменены:
$out"
	}
done
rm -f /tmp/vpnroute-check.bin

log "копирую файлы"
# встроенные списки заменяются целиком: удалённые из новой версии не должны остаться
rm -rf /usr/share/vpnroute/lists
# интерфейс тоже: страницы прежних версий не должны остаться
rm -rf /www/luci-static/resources/view/vpnroute /www/luci-static/resources/vpnroute
( cd "$FILES" && find . -type f ) | while read -r f; do
	f="${f#./}"
	if [ "$f" = "etc/config/vpnroute" ] && [ -f /etc/config/vpnroute ]; then
		log "сохраняю существующие настройки /etc/config/vpnroute"
		continue
	fi
	mkdir -p "/$(dirname "$f")"
	# убрать возможные переводы строк Windows
	tr -d '\r' < "$FILES/$f" > "/$f"
done

chmod -R a+rX /www/luci-static/resources/vpnroute /www/luci-static/resources/view/vpnroute 	/usr/share/vpnroute /usr/share/luci/menu.d/luci-app-vpnroute.json /usr/share/rpcd/acl.d/luci-app-vpnroute.json
chmod 755 /etc/init.d/vpnroute /etc/init.d/vpnroute-trace /etc/init.d/vpnroute-remote /usr/bin/vpnroute \
	/usr/share/vpnroute/gen.uc /usr/share/vpnroute/status.uc /usr/share/vpnroute/trace.uc \
	/usr/share/vpnroute/update.uc /usr/share/vpnroute/discover.uc /usr/share/vpnroute/probe.uc \
	/usr/share/vpnroute/remote.uc /usr/share/vpnroute/remote-run.sh /usr/share/vpnroute/wake.uc
# служба диагностики запускается только по запросу, не при загрузке
/etc/init.d/vpnroute-trace disable 2>/dev/null || true

# ---------- проверка обновлений раз в сутки ----------
# минута и час случайные, чтобы роутеры не обращались к GitHub одновременно
CRON=/etc/crontabs/root
if ! grep -q 'vpnroute update check' "$CRON" 2>/dev/null; then
	log "включаю ежедневную проверку обновлений"
	mkdir -p /etc/crontabs
	awk 'BEGIN { srand(); printf "%d %d * * * /usr/bin/vpnroute update check >/dev/null 2>&1\n", int(rand() * 60), 3 + int(rand() * 3) }' >> "$CRON"
	/etc/init.d/cron enable 2>/dev/null || true
	/etc/init.d/cron restart 2>/dev/null || true
fi
log "версия vpnroute: $(cat /usr/share/vpnroute/VERSION 2>/dev/null || echo неизвестна)"

# ---------- dnsmasq ----------
mkdir -p /etc/vpnroute
[ -f "$SERVERS_FILE" ] || : > "$SERVERS_FILE"

current="$(uci -q get dhcp.@dnsmasq[0].serversfile || true)"
if [ -n "$current" ] && [ "$current" != "$SERVERS_FILE" ]; then
	die "в dnsmasq уже задан serversfile=$current; уберите его или перенесите записи вручную"
fi
if [ "$current" != "$SERVERS_FILE" ]; then
	log "подключаю $SERVERS_FILE к dnsmasq"
	uci set dhcp.@dnsmasq[0].serversfile="$SERVERS_FILE"
	uci commit dhcp
	/etc/init.d/dnsmasq restart
fi

# ---------- LuCI ----------
rm -f /tmp/luci-indexcache* 2>/dev/null || true
rm -rf /tmp/luci-modulecache 2>/dev/null || true
/etc/init.d/rpcd restart

# ---------- перенос настроек ----------
# 1.2.1: список Meta разделён на Facebook, Instagram и Meta Quest.
# Кто выключал Meta, у того новые списки тоже выключены.
if [ -n "$(uci -q get vpnroute.main.builtin_meta)" ]; then
	if [ "$(uci -q get vpnroute.main.builtin_meta)" = 0 ]; then
		for l in facebook instagram metaquest; do
			[ -n "$(uci -q get vpnroute.main.builtin_$l)" ] || uci set vpnroute.main.builtin_$l=0
		done
	fi
	uci delete vpnroute.main.builtin_meta
	uci commit vpnroute
	log "список Meta разделён на Facebook, Instagram и Meta Quest"
fi

# ---------- служба ----------
/etc/init.d/vpnroute enable
# без включённого удалённого доступа служба ничего не запускает
/etc/init.d/vpnroute-remote enable
/etc/init.d/vpnroute-remote restart 2>/dev/null || true
if [ "$(uci -q get vpnroute.main.enabled)" = 1 ]; then
	log "перезапускаю службу"
	/etc/init.d/vpnroute restart
else
	log "маршрутизация выключена: добавьте сервер и включите её в LuCI (Службы → VPN-маршрутизация) или командой «vpnroute enable»"
fi

# Предупреждение про программное ускорение (flow offloading)
if [ "$(uci -q get firewall.@defaults[0].flow_offloading)" = 1 ]; then
	log "внимание: включено flow offloading; если трафик из списков пойдёт мимо туннеля, отключите его"
fi

log "готово"
