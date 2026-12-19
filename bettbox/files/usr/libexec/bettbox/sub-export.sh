#!/bin/sh
# SPDX-License-Identifier: GPL-3.0
# Client subscription exporter & service manager for bettbox-sub.

. /usr/libexec/bettbox/common.sh
umask 077

SUB_RUN=/var/run/bettbox-sub

gen_token() {
	ucode /usr/libexec/bettbox/sub.uc gen-token
}

ensure_token() {
	local tok
	tok=$(uci_get bettbox.sub.token)
	if [ -z "$tok" ]; then
		tok=$(gen_token) || return 1
		uci set bettbox.sub=sub || return 1
		uci set "bettbox.sub.token=$tok" || return 1
		uci commit bettbox || return 1
	fi
	printf '%s' "$tok"
}

resolve_sid() {
	local req_sid="$1" sid
	if [ -n "$req_sid" ]; then
		case "$req_sid" in *[!A-Za-z0-9_-]*) die '无效的订阅 ID' ;; esac
		if [ "$(uci_get "bettbox.$req_sid")" != "subscription" ]; then
			printf '订阅不存在：%s\n' "$req_sid" >&2
			return 4
		fi
		printf '%s' "$req_sid"
		return 0
	fi
	sid=$(uci_get bettbox.sub.profile)
	if [ -n "$sid" ]; then
		case "$sid" in *[!A-Za-z0-9_-]*) die '无效的订阅 ID' ;; esac
		[ "$(uci_get "bettbox.$sid")" = "subscription" ] || die '订阅分发所选订阅不存在'
		printf '%s' "$sid"
		return 0
	fi
	sid=$(uci_get bettbox.config.profile)
	[ -n "$sid" ] || die '尚未选用任何订阅，无法生成客户端订阅'
	printf '%s' "$sid"
}

render_sub() (
	local req_sid="$1" work sid src base managed use_script is_managed=0
	local active_nodes active_names has_nodes=0 names_arg="" target_dir="$SUB_RUN"
	mkdir -p "$SUB_RUN" "$BETTBOX_RUN" "$BETTBOX_STATE" || return 1
	chmod 700 "$SUB_RUN" 2>/dev/null || true

	ensure_token >/dev/null || return 1
	sid=$(resolve_sid "$req_sid") || return $?
	src=$(profile_file "$sid")
	[ -f "$src" ] || die "订阅文件不存在：$src"

	work=$(mktemp -d "$BETTBOX_RUN/sub.XXXXXX") || return 1
	trap 'rm -rf "$work"' EXIT
	base="$work/base.json"
	timeout 10 yq -o=json -I=0 '.' "$src" > "$base" || die '订阅 YAML 解析失败'

	managed=$(uci_get "bettbox.$sid.use_managed")
	use_script=$(uci_get "bettbox.$sid.use_script")
	if [ -n "$(uci_get "bettbox.$sid.merge_members")" ]; then
		managed=0
		[ "$use_script" = "1" ] || is_managed=1
	elif [ "$managed" = "1" ]; then
		is_managed=1
	fi

	active_nodes="$work/active-nodes.json"
	active_names="$work/active-node-names.json"
	if [ -s /etc/bettbox/nodes.json ]; then
		ucode /usr/libexec/bettbox/node-store.uc active-for "$sid" "$is_managed" > "$active_nodes" || printf '[]\n' > "$active_nodes"
		ucode /usr/libexec/bettbox/node-store.uc active-names "$sid" "$is_managed" > "$active_names" || printf '[]\n' > "$active_names"
		if [ "$(ucode -e 'import {readfile} from "fs"; let a=null; try{a=json(readfile(ARGV[0]));}catch(e){} print(type(a)=="array"&&length(a)>0?"1":"0");' "$active_nodes")" = "1" ]; then
			has_nodes=1
			names_arg="$active_names"
		fi
	fi

	if [ "$use_script" = "1" ] || [ "$managed" = "1" ]; then
		local script script_file opts out="$work/scripted.json" err="$work/forge.err" nodes_scripted=0 base_orig="$work/base.orig.json"
		script=$(uci_get "bettbox.$sid.script")
		script_file="$BETTBOX_SCRIPTS/$script.js"
		if [ "$managed" = "1" ]; then
			script_file="$work/managed.js"
			uci -q get "bettbox.$sid.managed_routing" > "$work/managed.json" || printf '{}\n' > "$work/managed.json"
			ucode /usr/libexec/bettbox/managed-routing.uc "$work/managed.json" "$script_file" ${names_arg:+"$names_arg"} || return 1
		fi
		if [ -f "$script_file" ] && command -v bettbox-forge >/dev/null; then
			opts=$(uci_get "bettbox.$sid.custom_options")
			if [ "$managed" = "1" ]; then
				opts=$(uci_get "bettbox.$sid.managed_options")
			elif [ "$has_nodes" = "1" ]; then
				cp "$base" "$base_orig"
				if timeout 15 /usr/bin/mihomo bettbox-prepend-nodes "$base" "$active_nodes" "$work/base.prepended.json" 2>>"$err"; then
					mv -f "$work/base.prepended.json" "$base"
					nodes_scripted=1
				else
					rm -f "$work/base.prepended.json"
				fi
			fi
			if timeout 60 bettbox-forge run --script "$script_file" --config "$base" \
				${opts:+--options "$opts"} --out "$out" 2>> "$err"; then
				cp "$out" "$base"
				if [ "$nodes_scripted" = "1" ]; then
					ucode /usr/libexec/bettbox/node-store.uc active-for "$sid" "$is_managed" 1 > "$active_nodes" || true
				fi
			else
				[ "$managed" != "1" ] || die '托管分流脚本执行失败'
				[ -f "$base_orig" ] && cp "$base_orig" "$base"
				log "sub render override script failed, using unscripted profile: $(cat "$err")"
			fi
			rm -f "$out" "$err" "$base_orig"
		else
			[ "$managed" != "1" ] || die '缺少内置托管脚本或 Bettbox Forge'
		fi
	fi

	local out_yaml="$work/client.yaml" out_meta="$work/meta.json" validation="$work/val.log" core
	core=$(core_binary)
	ucode /usr/libexec/bettbox/sub-render.uc "$base" "$out_yaml" "$out_meta" "$sid" \
		$([ "$has_nodes" = 1 ] && echo keep-markers) \
		$([ -n "$req_sid" ] && echo per-profile) || die '客户端订阅渲染失败'

	if [ "$has_nodes" = 1 ]; then
		timeout 20 /usr/bin/mihomo bettbox-patch-nodes "$out_yaml" "$active_nodes" "$out_yaml.patched" || die '节点库注入失败'
		mv -f "$out_yaml.patched" "$out_yaml"
	fi

	local proxy_url="" mp
	mp=$(uci_get bettbox.config.mixed_port)
	case "$mp" in ''|*[!0-9]*) mp="" ;; esac
	if [ -n "$mp" ] && [ "$mp" -gt 0 ] && [ "$mp" -le 65535 ] &&
		netstat -tuln 2>/dev/null | grep -Eq "[:.]${mp}[[:space:]]"; then
		proxy_url="http://127.0.0.1:$mp"
	fi

	if [ -n "$proxy_url" ]; then
		HTTP_PROXY="$proxy_url" HTTPS_PROXY="$proxy_url" NO_PROXY="127.0.0.1,localhost" \
			timeout 120 "$core" -t -d "$BETTBOX_ETC" -f "$out_yaml" >"$validation" 2>&1
	else
		timeout 120 "$core" -t -d "$BETTBOX_ETC" -f "$out_yaml" >"$validation" 2>&1
	fi
	if [ $? -ne 0 ]; then
		tail -5 "$validation" >&2
		die '客户端配置校验失败'
	fi

	if [ -n "$req_sid" ]; then
		target_dir="$SUB_RUN/profiles/$sid"
		mkdir -p "$target_dir" || return 1
		chmod 700 "$SUB_RUN/profiles" "$target_dir" 2>/dev/null || true
	fi

	chmod 600 "$out_yaml" "$out_meta"
	mv -f "$out_yaml" "$target_dir/client.yaml"
	mv -f "$out_meta" "$target_dir/meta.json"
	[ -n "$req_sid" ] || rm -rf "$SUB_RUN/profiles"
)

refresh_if_enabled() {
	[ "$(uci_get bettbox.sub.enabled)" = "1" ] || return 0
	render_sub >/dev/null 2>&1 || log "sub background refresh skipped or failed"
	return 0
}

cmd_status() {
	ensure_token >/dev/null 2>&1 || true
	ucode /usr/libexec/bettbox/sub.uc status
}

cmd_save() {
	local json_file="$1"
	[ -f "$json_file" ] || die '缺少配置输入文件'
	ucode /usr/libexec/bettbox/sub.uc save "$json_file" || return 1

	ensure_token >/dev/null || return 1
	if [ "$(uci_get bettbox.sub.enabled)" = "1" ]; then
		/etc/init.d/bettbox-sub enable || return 1
		/etc/init.d/bettbox-sub restart || die '配置已保存，但订阅分发服务启动失败'
	else
		/etc/init.d/bettbox-sub stop >/dev/null 2>&1 || true
		/etc/init.d/bettbox-sub disable >/dev/null 2>&1 || true
	fi
	cmd_status
}

cmd_action() {
	local act="$1" tok
	case "$act" in
	start)
		ensure_token >/dev/null || return 1
		uci set bettbox.sub=sub && uci set bettbox.sub.enabled=1 && uci commit bettbox || return 1
		/etc/init.d/bettbox-sub enable || return 1
		if ! /etc/init.d/bettbox-sub start; then
			uci set bettbox.sub.enabled=0 && uci commit bettbox >/dev/null 2>&1
			/etc/init.d/bettbox-sub disable >/dev/null 2>&1 || true
			die '订阅分发服务启动失败'
		fi
		;;
	stop)
		uci set bettbox.sub=sub && uci set bettbox.sub.enabled=0 && uci commit bettbox || return 1
		/etc/init.d/bettbox-sub stop || return 1
		/etc/init.d/bettbox-sub disable >/dev/null 2>&1 || true
		;;
	restart)
		[ "$(uci_get bettbox.sub.enabled)" = "1" ] || die '订阅分发服务未启用'
		/etc/init.d/bettbox-sub restart || return 1
		;;
	rebuild)
		render_sub || return 1
		;;
	regen_token)
		tok=$(gen_token) || return 1
		uci set bettbox.sub=sub && uci set "bettbox.sub.token=$tok" && uci commit bettbox || return 1
		if [ "$(uci_get bettbox.sub.enabled)" = "1" ] || [ -f "$SUB_RUN/meta.json" ]; then
			render_sub || return 1
		fi
		;;
	*)
		die '无效的订阅分发操作'
		;;
	esac
	cmd_status
}

case "$1" in
render)
	render_sub "$2"
	;;
refresh-if-enabled)
	refresh_if_enabled
	;;
status)
	cmd_status
	;;
save)
	cmd_save "$2"
	;;
action)
	cmd_action "$2"
	;;
*)
	die "usage: sub-export.sh render|refresh-if-enabled|status|save <json>|action <act>"
	;;
esac
