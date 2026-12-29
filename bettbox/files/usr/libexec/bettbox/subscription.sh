#!/bin/sh
# SPDX-License-Identifier: GPL-3.0
# Subscription management: fetch/validate/store profiles, auto-update cron.

. /usr/libexec/bettbox/common.sh
umask 077

DEFAULT_UA="ClashMetaForAndroid/2.12.33 Bettbox/v1.20.6"
NOW=$(date +%s)

count_profile_nodes() {
	local n
	n=$(timeout 5 yq -r '(.proxies // []) | length' "$1" 2>/dev/null)
	case "$n" in ''|*[!0-9]*) n=0 ;; esac
	printf '%s\n' "$n"
}

# parse "upload=1; download=2; total=3; expire=4" (int, float, or scientific notation)
# and detect metered subscriptions using the HTTP Date header (30s tolerance).
set_userinfo() {
	# $1 sid, $2 header value, $3 optional Date header value
	local parsed upload download total expire metered
	parsed=$(ucode -e '
		function parse_num(v) {
			let s = trim(v ?? "");
			if (!match(s, /^[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?$/)) return 0;
			let n = match(s, /^[0-9]+$/) ? int(s) : int(+s);
			return (type(n) == "int" && n > 0) ? n : 0;
		}
		function parse_http_date(raw) {
			let s = trim(raw ?? "");
			let m = match(s, /^[A-Za-z]+,?[ \t]+([0-9]+)[ \t]+([A-Za-z]+)[ \t]+([0-9]+)[ \t]+([0-9]+):([0-9]+):([0-9]+)[ \t]+GMT$/);
			if (!m) return time();
			let months = { Jan:1, Feb:2, Mar:3, Apr:4, May:5, Jun:6, Jul:7, Aug:8, Sep:9, Oct:10, Nov:11, Dec:12 };
			let day = int(m[1]), mon = months[m[2]], year = int(m[3]), hh = int(m[4]), mm = int(m[5]), ss = int(m[6]);
			if (!mon || year < 1970) return time();
			let y = year - (mon <= 2 ? 1 : 0);
			let era = int(y / 400);
			let yoe = y - era * 400;
			let mp = mon + (mon > 2 ? -3 : 9);
			let doy = int((153 * mp + 2) / 5) + day - 1;
			let doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy;
			let days = era * 146097 + doe - 719468;
			return days * 86400 + hh * 3600 + mm * 60 + ss;
		}
		let map = {};
		for (let part in split(ARGV[0] ?? "", ";")) {
			let kv = split(part, "=");
			if (length(kv) < 2) continue;
			map[lc(trim(kv[0]))] = parse_num(kv[1]);
		}
		let upload = map.upload ?? 0, download = map.download ?? 0, total = map.total ?? 0, expire = map.expire ?? 0;
		let metered = 0;
		if (expire > 0) {
			let fetched = parse_http_date(ARGV[1]);
			let diff = expire - fetched;
			if (diff < 0) diff = -diff;
			if (diff <= 30) {
				metered = 1;
				total = 0;
				expire = 0;
			}
		}
		print(sprintf("%d %d %d %d %d", upload, download, total, expire, metered));
	' "$2" "$3" 2>/dev/null) || parsed='0 0 0 0 0'
	read -r upload download total expire metered <<EOF
$parsed
EOF
	uci -q set "bettbox.$sid.sub_upload=${upload:-0}"
	uci -q set "bettbox.$sid.sub_download=${download:-0}"
	uci -q set "bettbox.$sid.sub_total=${total:-0}"
	uci -q set "bettbox.$sid.sub_expire=${expire:-0}"
	uci -q set "bettbox.$sid.sub_metered=${metered:-0}"
}

mixed_proxy_port() {
	local mp
	[ -f "$BETTBOX_RUN/config.yaml" ] || return 1
	mp=$(timeout 3 yq -r '."mixed-port" // 0' "$BETTBOX_RUN/config.yaml" 2>/dev/null)
	case "$mp" in ''|*[!0-9]*) return 1 ;; esac
	[ "$mp" -ge 1 ] && [ "$mp" -le 65535 ] || return 1
	api_call GET /version >/dev/null 2>&1 || return 1
	printf '%s\n' "$mp"
}

update_one() (
	# $1 = uci section id
	sid="$1"
	local url ua tmp hdr n normalized work mode skip_verify insecure_flag mp rc
	case "$sid" in ''|*[!A-Za-z0-9_-]*) die 'invalid subscription id' ;; esac
	url=$(uci_get "bettbox.$sid.url")
	[ -n "$url" ] || {
		log "subscription $sid has no url"
		echo '该订阅未设置订阅链接，请先在「编辑 → 基本信息」中填写' >&2
		return 1
	}

	ua=$(uci_get "bettbox.$sid.user_agent")
	[ -n "$ua" ] || ua="$DEFAULT_UA"
	mode=$(uci_get "bettbox.$sid.download_mode")
	case "$mode" in auto|direct|proxy) ;; *) mode='auto' ;; esac
	skip_verify=$(uci_get "bettbox.$sid.skip_cert_verify")
	insecure_flag=''
	[ "$skip_verify" = 1 ] && insecure_flag='-k'

	mkdir -p "$BETTBOX_STATE"
	work=$(mktemp -d "$BETTBOX_STATE/subscription.XXXXXX") || return 1
	trap 'rm -rf "$work"' EXIT
	tmp="$work/download"
	hdr="$work/headers"

	# file:// profiles are read directly (curl 8 rejects bare-path URLs).
	if [ "${url#file://}" != "$url" ]; then
		if ! cat "${url#file://}" > "$tmp" 2>/dev/null; then
			rm -f "$tmp"
			log "subscription $sid local profile unreadable: $url"
			echo '无法读取本地订阅文件' >&2
			return 1
		fi
		: > "$hdr"
	elif [ "$mode" = proxy ]; then
		mp=$(mixed_proxy_port) || {
			rm -f "$tmp" "$hdr"
			log "subscription $sid proxy download failed: mixed proxy unavailable"
			echo '订阅设置为经代理下载，但当前服务未运行或未开启 Mixed 端口' >&2
			return 1
		}
		if ! curl -sSL --fail -m 90 $insecure_flag --proxy "http://127.0.0.1:$mp" --noproxy '' -A "$ua" -D "$hdr" -o "$tmp" "$url"; then
			rc=$?
			rm -f "$tmp" "$hdr"
			if [ "$skip_verify" != 1 ] && case "$rc" in 35|51|60|77) true ;; *) false ;; esac; then
				echo 'TLS 证书或握手校验失败，可在订阅高级设置中开启「跳过证书验证」后重试' >&2
			fi
			log "subscription $sid proxy download failed (curl $rc)"
			return 1
		fi
	else
		rc=0
		curl -sSL --fail -m 90 $insecure_flag -A "$ua" -D "$hdr" -o "$tmp" "$url" || rc=$?
		if [ "$rc" != 0 ] && [ "$mode" = auto ]; then
			mp=$(mixed_proxy_port) || mp=''
			if [ -n "$mp" ]; then
				log "subscription $sid direct download failed (curl $rc), retrying via local mixed proxy"
				rm -f "$tmp" "$hdr"
				rc=0
				curl -sSL --fail -m 90 $insecure_flag --proxy "http://127.0.0.1:$mp" --noproxy '' -A "$ua" -D "$hdr" -o "$tmp" "$url" || rc=$?
			fi
		fi
		if [ "$rc" != 0 ]; then
			rm -f "$tmp" "$hdr"
			if [ "$skip_verify" != 1 ] && case "$rc" in 35|51|60|77) true ;; *) false ;; esac; then
				echo 'TLS 证书或握手校验失败，可在订阅高级设置中开启「跳过证书验证」后重试' >&2
			fi
			log "subscription $sid download failed (curl $rc)"
			return 1
		fi
	fi

	# age-encrypted subscription (Bettbox parity): armor and raw formats share
	# the "age-encryption.org" magic in the first bytes.
	if head -c 80 "$tmp" | grep -q 'age-encryption.org'; then
		local ident idf dec
		ident=$(uci_get "bettbox.$sid.age_identity")
		[ -n "$ident" ] || ident=$(uci_get bettbox.config.age_identity)
		[ -n "$ident" ] || {
			rm -f "$tmp" "$hdr"
			log "subscription $sid is age-encrypted but no age_identity configured"
			echo '订阅已使用 age 加密，请先配置 age 私钥' >&2
			return 1
		}
		command -v age >/dev/null || {
			rm -f "$tmp" "$hdr"
			log "age not installed (apk add age)"
			echo '订阅已使用 age 加密，但系统未安装 age 工具（apk add age）' >&2
			return 1
		}
		idf="$work/agekey"
		dec="$work/decrypted"
		printf '%s\n' "$ident" > "$idf"
		chmod 600 "$idf"
		if ! age -d -i "$idf" -o "$dec" "$tmp"; then
			rm -f "$idf" "$dec" "$tmp" "$hdr"
			log "subscription $sid age decryption failed"
			echo '订阅 age 解密失败，请检查私钥配置' >&2
			return 1
		fi
		rm -f "$idf" "$tmp"
		tmp="$dec"
		log "subscription $sid age-decrypted"
	fi

	# Downloaded YAML stays verbatim; raw/Base64 share links are converted by
	# the existing on-demand sandbox before the stored profile is touched.
	normalized="$tmp.normalized"
	if ! sh /usr/libexec/bettbox/subscription-normalize.sh "$tmp" "$normalized"; then
		rm -f "$tmp" "$hdr" "$normalized"
		log "subscription $sid format invalid, keeping old profile"
		return 1
	fi
	rm -f "$tmp"
	tmp="$normalized"

	local nc
	mv -f "$tmp" "$(profile_file "$sid")" || return 1
	nc=$(count_profile_nodes "$(profile_file "$sid")")
	set_userinfo "$sid" \
		"$(grep -i '^subscription-userinfo:' "$hdr" | tail -1 | sed 's/^[^:]*:[[:space:]]*//' | tr -d '\r')" \
		"$(grep -i '^date:' "$hdr" | tail -1 | sed 's/^[^:]*:[[:space:]]*//' | tr -d '\r')"
	rm -f "$hdr"
	uci -q set "bettbox.$sid.node_count=$nc"
	uci -q set "bettbox.$sid.last_update=$NOW"
	uci commit bettbox
	log "subscription $sid updated"

	if [ "$(uci_get bettbox.config.profile)" = "$sid" ] && [ "$(uci_get bettbox.config.enabled)" = "1" ]; then
		/usr/libexec/bettbox/apply.sh live || {
			log "subscription $sid downloaded but live apply failed"
			echo '订阅已下载，但热应用配置失败' >&2
			return 1
		}
	fi
	return 0
)

update() {
	[ -n "$1" ] || die "usage: subscription.sh update <sid>"
	case "$1" in *[!A-Za-z0-9_-]*) die 'invalid subscription id' ;; esac
	local members member rc=0
	members=$(uci_get "bettbox.$1.merge_members")
	if [ -n "$members" ]; then
		for member in $members; do
			[ -n "$(uci_get "bettbox.$member.url")" ] || continue
			update_one "$member" || log "merge member $member refresh failed; using saved profile"
		done
		sh /usr/libexec/bettbox/profile-merge.sh refresh "$1" '' || rc=$?
	else
		update_one "$1" || rc=$?
		if [ "$rc" -eq 0 ]; then
			refresh_merges "$1" || rc=$?
		fi
	fi
	if [ "$rc" -eq 0 ]; then
		(sh /usr/libexec/bettbox/sub-export.sh refresh-if-enabled </dev/null >/dev/null 2>&1) &
	fi
	return "$rc"
}

refresh_merges() {
	local sid member members changed result=0
	for sid in $(uci -q show bettbox | sed -n 's/^bettbox\.\([A-Za-z0-9_-]*\)\.merge_members=.*/\1/p'); do
		members=$(uci_get "bettbox.$sid.merge_members")
		changed=0
		for member in $members; do
			case " $1 " in *" $member "*) changed=1 ;; esac
		done
		[ "$changed" = 1 ] || continue
		sh /usr/libexec/bettbox/profile-merge.sh refresh "$sid" '' || result=1
	done
	return "$result"
}

update_all() {
	local sid updated='' failed='' result=0
	for sid in $(uci -q show bettbox | sed -n "s/^bettbox\.\([A-Za-z0-9_-]*\)=subscription$/\1/p"); do
		[ -n "$(uci_get "bettbox.$sid.url")" ] || continue
		if update_one "$sid"; then updated="$updated $sid"; else failed="$failed $sid"; fi
		sleep 2
	done
	if [ -n "$updated" ]; then
		refresh_merges "$updated" || result=1
		(sh /usr/libexec/bettbox/sub-export.sh refresh-if-enabled </dev/null >/dev/null 2>&1) &
	fi
	[ -z "$failed" ] || result=1
	return "$result"
}

# called from cron: refresh every auto_update subscription whose interval passed
cron() {
	local sid interval last updated='' failed='' result=0
	for sid in $(uci -q show bettbox | sed -n "s/^bettbox\.\([^.]*\)\.auto_update='1'/\1/p"); do
		[ -n "$(uci_get bettbox.$sid.url)" ] || continue
		interval=$(uci_get "bettbox.$sid.update_interval")
		[ -n "$interval" ] || interval=1440
		last=$(uci_get "bettbox.$sid.last_update")
		[ -n "$last" ] || last=0
		if [ $((NOW - last)) -gt $((interval * 60)) ]; then
			if update_one "$sid"; then updated="$updated $sid"; else failed="$failed $sid"; fi
			sleep 2
		fi
	done
	if [ -n "$updated" ]; then
		refresh_merges "$updated" || result=1
		(sh /usr/libexec/bettbox/sub-export.sh refresh-if-enabled </dev/null >/dev/null 2>&1) &
	fi
	[ -z "$failed" ] || result=1
	return "$result"
}

add() {
	# add <url> [label]
	local url="$1"
	[ -n "$url" ] || die "usage: subscription.sh add <url> [label]"
	local sid
	sid="sub$(date +%s)$$"
	while uci -q get "bettbox.$sid" >/dev/null; do
		sleep 1
		sid="sub$(date +%s)$$"
	done
	uci set "bettbox.$sid=subscription"
	uci set "bettbox.$sid.url=$url"
	uci set "bettbox.$sid.label=${2:-$sid}"
	uci set "bettbox.$sid.auto_update=1"
	uci set "bettbox.$sid.update_interval=1440"
	uci set "bettbox.$sid.use_script=0"
	uci set "bettbox.$sid.custom_options={}"
	uci commit bettbox
	if ! update_one "$sid"; then
		uci -q delete "bettbox.$sid"
		uci commit bettbox
		rm -f "$(profile_file "$sid")"
		echo "subscription download failed, not added" >&2
		return 1
	fi
	echo "$sid"
}

import_file() {
	# The web backend provides a private temporary file, not a command string.
	local input="$1" label="$2" sid candidate
	[ -f "$input" ] || die "import input missing"
	mkdir -p "$BETTBOX_PROFILES" "$BETTBOX_STATE" || return 1
	candidate=$(mktemp "$BETTBOX_PROFILES/import.XXXXXX") || return 1
	if ! sh /usr/libexec/bettbox/subscription-normalize.sh "$input" "$candidate"; then
		rm -f "$candidate"
		return 1
	fi
	sid="sub$(date +%s)$$"
	while uci -q get "bettbox.$sid" >/dev/null; do sleep 1; sid="sub$(date +%s)$$"; done
	local nc
	if ! mv -f "$candidate" "$(profile_file "$sid")"; then rm -f "$candidate"; return 1; fi
	nc=$(count_profile_nodes "$(profile_file "$sid")")
	if ! uci set "bettbox.$sid=subscription" ||
		! uci set "bettbox.$sid.url=file://$(profile_file "$sid")" ||
		! uci set "bettbox.$sid.label=${label:-$sid}" ||
		! uci set "bettbox.$sid.auto_update=0" ||
		! uci set "bettbox.$sid.update_interval=1440" ||
		! uci set "bettbox.$sid.use_script=0" ||
		! uci set "bettbox.$sid.custom_options={}" ||
		! uci set "bettbox.$sid.node_count=$nc" ||
		! uci set "bettbox.$sid.last_update=$NOW" || ! uci commit bettbox; then
		uci -q delete "bettbox.$sid"; uci commit bettbox
		rm -f "$(profile_file "$sid")"
		return 1
	fi
	echo "$sid"
}

remove() {
	[ -n "$1" ] || die "usage: subscription.sh remove <sid>"
	case "$1" in *[!A-Za-z0-9_-]*) die 'invalid subscription id' ;; esac
	[ "$(uci_get bettbox.config.profile)" != "$1" ] || die "select another profile before deleting the active profile"
	local sid members
	for sid in $(uci -q show bettbox | sed -n 's/^bettbox\.\([A-Za-z0-9_-]*\)\.merge_members=.*/\1/p'); do
		members=$(uci_get "bettbox.$sid.merge_members")
		case " $members " in *" $1 "*) die '该订阅仍被合并订阅使用' ;; esac
	done
	uci -q delete "bettbox.$1"
	uci commit bettbox
	rm -f "$(profile_file "$1")"
}

case "$1" in
import)
	import_file "$2" "$3"
	;;
update)
	update "$2"
	;;
update-all)
	update_all
	;;
cron)
	cron
	;;
add)
	add "$2" "$3"
	;;
remove)
	remove "$2"
	;;
*)
	die "usage: subscription.sh update|update-all|cron|add|remove ..."
	;;
esac
