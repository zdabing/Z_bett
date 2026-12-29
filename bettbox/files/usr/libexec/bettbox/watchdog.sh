#!/bin/sh
# SPDX-License-Identifier: GPL-3.0
# procd watchdog instance: controller health check, fail-open direct fallback,
# and bounded self-healing restarts.

. /usr/libexec/bettbox/common.sh

seconds_value() {
	local value=$1 fallback=$2
	case "$value" in ''|*[!0-9]*) value=$fallback ;; esac
	# Shell arithmetic treats a leading zero as octal. UCI values are decimal.
	while [ "${value#0}" != "$value" ]; do value=${value#0}; done
	[ -n "$value" ] || value=0
	[ "${#value}" -le 6 ] || value=$fallback
	printf '%s' "$value"
}

interval() {
	local i
	i=$(seconds_value "$(uci_get bettbox.config.watchdog_interval)" 30)
	[ "$i" -gt 0 ] || i=30
	echo "$i"
}

fail_open_enabled() {
	local v
	v=$(uci_get bettbox.config.watchdog_fail_open)
	[ "$v" != "0" ]
}

max_restarts() {
	local m
	m=$(seconds_value "$(uci_get bettbox.config.watchdog_max_restarts)" 3)
	[ "$m" -ge 1 ] || m=1
	[ "$m" -le 10 ] || m=10
	printf '%s' "$m"
}

can_check() {
	[ "$(uci_get bettbox.config.watchdog)" = 1 ] &&
	[ "$(uci_get bettbox.config.enabled)" = 1 ] &&
	[ -f "$BETTBOX_RUN/ready" ] && [ ! -d /var/run/bettbox-service.lock ]
}

healthy() {
	local endpoint secret data
	[ -f "$BETTBOX_RUN/config.yaml" ] || return 1
	# Saved UCI settings may not yet be applied. Probe the running snapshot.
	endpoint=$(yq -r '."external-controller" // ""' "$BETTBOX_RUN/config.yaml" 2>/dev/null)
	secret=$(yq -r '.secret // ""' "$BETTBOX_RUN/config.yaml" 2>/dev/null)
	case "$endpoint" in 0.0.0.0:*) endpoint="127.0.0.1:${endpoint##*:}" ;; '[::]':*) endpoint="[::1]:${endpoint##*:}" ;; esac
	[ -n "$endpoint" ] || return 1
	data=$(curl -fsS --noproxy '*' --connect-timeout 1 --max-time 2 -H "Authorization: Bearer $secret" "http://$endpoint/version" 2>/dev/null) || return 1
	printf '%s' "$data" | yq -e '.version != null' >/dev/null 2>&1
}

write_watchdog_state() {
	local state=$1 reason=$2 attempts=$3 limit=$4 fo=0 now_epoch tmp
	fail_open_enabled && fo=1
	now_epoch=$(date +%s 2>/dev/null || printf '0')
	case "$now_epoch" in ''|*[!0-9]*) now_epoch=0 ;; esac
	mkdir -p "$BETTBOX_RUN"
	tmp="$BETTBOX_RUN/.watchdog-state.$$"
	reason=$(printf '%s' "$reason" | tr '\r\n' '  ' | sed 's/\\/\\\\/g; s/"/\\"/g')
	printf '{"state":"%s","reason":"%s","attempts":%s,"max_attempts":%s,"fail_open":%s,"since":%s}\n' \
		"$state" "$reason" "$attempts" "$limit" "$fo" "$now_epoch" > "$tmp" &&
		chmod 600 "$tmp" && mv -f "$tmp" "$BETTBOX_RUN/watchdog-state.json"
}

release_to_direct() {
	fail_open_enabled || return 0
	log "watchdog: releasing transparent proxy and DNS takeover (fail-open direct)"
	rm -f "$BETTBOX_RUN/ready"
	/usr/libexec/bettbox/dnsmasq.sh restore >/dev/null 2>&1 || log "watchdog: dnsmasq restore failed during fail-open"
	/usr/libexec/bettbox/firewall.sh stop >/dev/null 2>&1 || log "watchdog: firewall stop failed during fail-open"
}

prune_and_count_restarts() {
	local now=$1 file="$BETTBOX_RUN/watchdog-restarts" tmp="$BETTBOX_RUN/.watchdog-restarts.$$" count=0 ts
	mkdir -p "$BETTBOX_RUN"
	: > "$tmp"
	if [ -f "$file" ]; then
		while read -r ts; do
			case "$ts" in ''|*[!0-9]*) continue ;; esac
			if [ "$now" -ge "$ts" ] && [ $((now - ts)) -lt 300 ]; then
				printf '%s\n' "$ts" >> "$tmp"
				count=$((count + 1))
			fi
		done < "$file"
	fi
	chmod 600 "$tmp" 2>/dev/null || true
	mv -f "$tmp" "$file"
	printf '%s' "$count"
}

fails=0
elapsed=0
deep_elapsed=3600
last_issue=''
uptime_seconds() { local seconds rest; read -r seconds rest < /proc/uptime; printf '%s' "${seconds%.*}"; }
while :; do
	wait=$(interval)
	if [ -f "$BETTBOX_RUN/device-tun" ]; then
		[ "$wait" -le 15 ] || wait=15
	fi
	sleep "$wait"
	if [ -f "$BETTBOX_RUN/device-tun" ] && [ -f "$BETTBOX_RUN/ready" ]; then
		/usr/libexec/bettbox/firewall.sh repair || log "device route recovery failed; will retry"
	fi
	# Route repair is also needed when health-based restarts are disabled.
	if ! can_check; then fails=0; elapsed=0; continue; fi
	elapsed=$((elapsed + wait))
	[ "$elapsed" -ge "$(interval)" ] || continue
	cycle_elapsed=$elapsed
	elapsed=0
	if healthy; then
		fails=0
		[ ! -f "$BETTBOX_RUN/watchdog-state.json" ] || rm -f "$BETTBOX_RUN/watchdog-state.json"
		deep_elapsed=$((deep_elapsed + cycle_elapsed))
		deep_interval=$(seconds_value "$(uci_get bettbox.config.health_interval)" 300)
		if [ "$deep_interval" -gt 0 ]; then
			[ "$deep_interval" -ge 60 ] || deep_interval=60
			if [ "$deep_elapsed" -ge "$deep_interval" ]; then
				deep_elapsed=0
				if timeout 20 sh /usr/libexec/bettbox/health-check.sh www.baidu.com --record >/dev/null 2>&1; then
					issue=$(yq -r '.summary.issue // "unknown"' "$BETTBOX_RUN/health.json" 2>/dev/null)
					if [ -n "$issue" ] && [ "$issue" != "$last_issue" ]; then
						[ "$issue" = none ] || log "health: $issue (diagnostic only; no network changes)"
						last_issue=$issue
					fi
				fi
			fi
		fi
	else
		fails=$((fails + 1))
		log "watchdog: core unhealthy ($fails/2)"
		if [ "$fails" -ge 2 ]; then
			fails=0
			# A user stop/apply may have begun during the controller timeout.
			can_check || continue
			now=$(uptime_seconds)
			limit=$(max_restarts)
			recent=$(prune_and_count_restarts "$now")
			# Immediately restore direct LAN connectivity before attempting recovery.
			release_to_direct
			if [ "$recent" -ge "$limit" ]; then
				write_watchdog_state "degraded_direct" "5 分钟内自动恢复已达上限，已保持局域网直连" "$recent" "$limit"
				log "watchdog: max restarts ($recent/$limit) reached in 5m; staying in fail-open direct mode"
				continue
			fi
			next_attempt=$((recent + 1))
			printf '%s\n' "$now" >> "$BETTBOX_RUN/watchdog-restarts"
			printf '%s' "$now" > "$BETTBOX_RUN/watchdog-last-restart"
			write_watchdog_state "recovering" "核心健康检查连续失败，正在自动恢复" "$next_attempt" "$limit"
			log "watchdog: restarting bettbox ($next_attempt/$limit)"
			# Detach and ignore SIGTERM so procd stopping the watchdog instance during
			# restart cannot interrupt the recovery sequence mid-flight.
			(
				trap '' TERM HUP
				if ! BETTBOX_WATCHDOG_RESTART=1 /etc/init.d/bettbox restart </dev/null >/dev/null 2>&1; then
					if [ "$next_attempt" -ge "$limit" ]; then
						write_watchdog_state "degraded_direct" "自动恢复失败且已达上限，已保持局域网直连" "$next_attempt" "$limit"
					else
						write_watchdog_state "degraded_direct" "自动重启核心失败，已保持局域网直连以防断网" "$next_attempt" "$limit"
					fi
					log "watchdog: restart attempt $next_attempt/$limit failed; staying in fail-open direct mode"
				fi
			) &
			exit 0
		fi
	fi
done
