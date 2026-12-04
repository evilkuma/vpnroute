#!/bin/sh
# vpnroute: запуск Xray для удалённого доступа (вызывает служба vpnroute-remote).
# Вывод Xray читает отдельный процесс: при каждом подключении к ПК он посылает
# сигнал пробуждения. Так спящий компьютер просыпается, когда вас нет дома.

CONF=/var/etc/vpnroute/remote.json
FIFO=/var/run/vpnroute-remote.fifo
UP=/tmp/vpnroute-remote.up

rm -f "$FIFO" "$UP"
mkfifo -m 600 "$FIFO" || exit 1

(
	while IFS= read -r line; do
		case "$line" in
			*" accepted "*"[home-in"*)
				from="${line#*from }"
				from="${from%% *}"
				from="${from#tcp:}"
				echo "$(date +%s) ${from%:*}" > /tmp/vpnroute-remote.last
				/usr/bin/vpnroute remote wake >/dev/null 2>&1
				logger -t vpnroute-remote "подключение к ПК от ${from%:*}"
				;;
			# роутер открывает канал заново; сервер ответил внутри канала
			*"tunneling request to"*) rm -f "$UP" ;;
			*"received request for udp:reverse"*) : > "$UP" ;;
			*"[Info]"*|*"[Debug]"*) ;;
			*) logger -t vpnroute-remote "$line" ;;
		esac
	done < "$FIFO"
) &

# exec: procd следит за самим Xray, а читатель завершится вместе с ним
exec /usr/bin/xray run -c "$CONF" > "$FIFO" 2>&1
