#!/bin/sh
# SPDX-License-Identifier: GPL-3.0
# Manage fw4 WAN inbound rules for the decoupled bettbox-home listener without
# calling `fw4 reload` (which would flush main bettbox's inet fw4 forward rules).

. /usr/libexec/bettbox/common.sh

HOME_RUN=/var/run/bettbox-home

wan_input_chain() {
	nft list chain inet fw4 input_wan >/dev/null 2>&1
}

read_meta() {
	local key="$1"
	[ -f "$HOME_RUN/meta.json" ] || return 1
	ucode -e 'import { readfile } from "fs"; let m=null; try { m=json(readfile(ARGV[0])); } catch(e) {} if (m != null && m[ARGV[1]] != null) print(m[ARGV[1]]);' "$HOME_RUN/meta.json" "$key" 2>/dev/null
}

remove_rules() {
	wan_input_chain || return 0
	local handles handle
	handles=$(nft -a list chain inet fw4 input_wan 2>/dev/null |
		awk '(/comment "bettbox:home"/ || /comment "!fw4: bettbox-home"/ || /comment "!fw4: ubus:bettbox-home\[/) && $(NF-1) == "handle" { print $NF }')
	for handle in $handles; do
		case "$handle" in ''|*[!0-9]*) continue ;; esac
		nft delete rule inet fw4 input_wan handle "$handle" 2>/dev/null || return 1
	done
	return 0
}

start_rules() {
	local port udp fw4_auto
	port=$(read_meta port)
	[ -n "$port" ] || port=$(uci_get bettbox.home.listen_port)
	case "$port" in ''|*[!0-9]*) die "invalid home listen port" ;; esac
	[ "$port" -gt 0 ] && [ "$port" -le 65535 ] || die "invalid home listen port"

	fw4_auto=$(read_meta fw4_auto)
	[ -n "$fw4_auto" ] || fw4_auto=$(uci_get bettbox.home.fw4_auto)
	[ -n "$fw4_auto" ] || fw4_auto=1

	udp=$(read_meta udp)
	if [ -z "$udp" ]; then
		if [ "$(uci_get bettbox.home.protocol)" = "shadowsocks" ] && [ "$(uci_get bettbox.home.ss_udp)" = "1" ]; then
			udp=1
		else
			udp=0
		fi
	fi

	remove_rules || return 1
	case "$fw4_auto" in
	1|true) ;;
	*) return 0 ;;
	esac

	if ! wan_input_chain; then
		log "fw4 input_wan chain not present; skipped homebound WAN rule"
		return 0
	fi

	nft insert rule inet fw4 input_wan tcp dport "$port" accept comment '"bettbox:home"' || return 1
	if [ "$udp" = "1" ] || [ "$udp" = "true" ]; then
		nft insert rule inet fw4 input_wan udp dport "$port" accept comment '"bettbox:home"' || {
			remove_rules
			return 1
		}
	fi
	return 0
}

status_rules() {
	if ! wan_input_chain; then
		printf 'inactive\n'
		return 0
	fi
	if nft -a list chain inet fw4 input_wan 2>/dev/null | grep -Eq 'comment "(bettbox:home|!fw4: bettbox-home|!fw4: ubus:bettbox-home\[[^"]*)"'; then
		printf 'active\n'
	else
		printf 'inactive\n'
	fi
}

case "$1" in
start)
	start_rules
	;;
stop)
	remove_rules
	;;
status)
	status_rules
	;;
*)
	die "usage: home-firewall.sh start|stop|status"
	;;
esac
