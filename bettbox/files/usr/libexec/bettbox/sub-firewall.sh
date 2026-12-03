#!/bin/sh
# SPDX-License-Identifier: GPL-3.0
# Manage optional fw4 WAN inbound rule for bettbox-sub without `fw4 reload`.

. /usr/libexec/bettbox/common.sh

SUB_RUN=/var/run/bettbox-sub

wan_input_chain() {
	nft list chain inet fw4 input_wan >/dev/null 2>&1
}

read_meta() {
	local key="$1"
	[ -f "$SUB_RUN/serve.json" ] || return 1
	ucode -e 'import { readfile } from "fs"; let m=null; try { m=json(readfile(ARGV[0])); } catch(e) {} if (m != null && m[ARGV[1]] != null) print(m[ARGV[1]]);' "$SUB_RUN/serve.json" "$key" 2>/dev/null
}

remove_rules() {
	wan_input_chain || return 0
	local handles handle
	handles=$(nft -a list chain inet fw4 input_wan 2>/dev/null |
		awk '(/comment "bettbox:sub"/ || /comment "!fw4: bettbox-sub"/ || /comment "!fw4: ubus:bettbox-sub\[/) && $(NF-1) == "handle" { print $NF }')
	for handle in $handles; do
		case "$handle" in ''|*[!0-9]*) continue ;; esac
		nft delete rule inet fw4 input_wan handle "$handle" 2>/dev/null || return 1
	done
	return 0
}

start_rules() {
	local port bind_mode
	port=$(read_meta port)
	[ -n "$port" ] || port=$(uci_get bettbox.sub.listen_port)
	case "$port" in ''|*[!0-9]*) die "invalid sub listen port" ;; esac
	[ "$port" -gt 0 ] && [ "$port" -le 65535 ] || die "invalid sub listen port"

	bind_mode=$(read_meta bind_mode)
	[ -n "$bind_mode" ] || bind_mode=$(uci_get bettbox.sub.bind_mode)
	[ -n "$bind_mode" ] || bind_mode=lan

	remove_rules || return 1
	[ "$bind_mode" = "wan" ] || return 0

	if ! wan_input_chain; then
		log "fw4 input_wan chain not present; skipped sub WAN rule"
		return 0
	fi

	nft insert rule inet fw4 input_wan tcp dport "$port" accept comment '"bettbox:sub"' || return 1
	return 0
}

status_rules() {
	if ! wan_input_chain; then
		printf 'inactive\n'
		return 0
	fi
	if nft -a list chain inet fw4 input_wan 2>/dev/null | grep -Eq 'comment "(bettbox:sub|!fw4: bettbox-sub|!fw4: ubus:bettbox-sub\[[^"]*)"'; then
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
	die "usage: sub-firewall.sh start|stop|status"
	;;
esac
