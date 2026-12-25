#!/bin/sh
# SPDX-License-Identifier: GPL-3.0
# Render the active profile (+ UCI + JS overrides) into the runtime config.

. /usr/libexec/bettbox/common.sh
umask 077

apply() (
	# Each render owns its scratch files; a competing CLI request cannot replace
	# a candidate while it is being validated. Publish only the validated result.
	local work
	mkdir -p "$BETTBOX_RUN" "$BETTBOX_STATE" || return 1
	work=$(mktemp -d "$BETTBOX_RUN/render.XXXXXX") || return 1
	trap 'rm -rf "$work"' EXIT
	local sid
	sid=$(uci_get bettbox.config.profile)
	[ -n "$sid" ] || die "no profile selected (uci bettbox.config.profile)"

	local src
	src=$(profile_file "$sid")
	[ -f "$src" ] || die "profile file missing: $src"

	mkdir -p "$BETTBOX_RUN" "$BETTBOX_STATE"

	local base="$work/base.json"
	yq -o=json -I=0 '.' "$src" > "$base" || die "profile is not valid YAML"

	local managed is_managed=0 use_script active_nodes="$work/active-nodes.json" active_names="$work/active-node-names.json" has_nodes=0 names_arg=""
	managed=$(uci_get "bettbox.$sid.use_managed")
	use_script=$(uci_get "bettbox.$sid.use_script")
	if [ -n "$(uci_get "bettbox.$sid.merge_members")" ]; then
		managed=0
		[ "$use_script" = "1" ] || is_managed=1
	elif [ "$managed" = "1" ]; then
		is_managed=1
	fi
	if [ -s /etc/bettbox/nodes.json ]; then
		ucode /usr/libexec/bettbox/node-store.uc active-for "$sid" "$is_managed" > "$active_nodes" || printf '[]\n' > "$active_nodes"
		ucode /usr/libexec/bettbox/node-store.uc active-names "$sid" "$is_managed" > "$active_names" || printf '[]\n' > "$active_names"
		if [ "$(ucode -e 'import {readfile} from "fs"; let a=null; try{a=json(readfile(ARGV[0]));}catch(e){} print(type(a)=="array"&&length(a)>0?"1":"0");' "$active_nodes")" = "1" ]; then
			has_nodes=1
			names_arg="$active_names"
		fi
	fi
	# JS override (Bettbox script contract) via bettbox-forge
	if [ "$(uci_get bettbox.$sid.use_script)" = "1" ] || [ "$managed" = "1" ]; then
		local script nodes_scripted=0 base_orig="$work/base.orig.json"
		script=$(uci_get bettbox.$sid.script)
		local script_file="$BETTBOX_SCRIPTS/$script.js"
		if [ "$managed" = "1" ]; then
			script_file="$work/managed.js"
			uci -q get "bettbox.$sid.managed_routing" > "$work/managed.json" || printf '{}\n' > "$work/managed.json"
			ucode /usr/libexec/bettbox/managed-routing.uc "$work/managed.json" "$script_file" ${names_arg:+"$names_arg"} || return 1
		fi
		if [ -f "$script_file" ] && command -v bettbox-forge >/dev/null; then
			local opts out="$work/scripted.json" err="$work/forge.err"
			opts=$(uci_get bettbox.$sid.custom_options)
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
				log "override script failed, falling back to unscripted profile: $(cat "$err")"
			fi
			rm -f "$out" "$err" "$base_orig"
		else
			[ "$managed" != "1" ] || die '缺少内置托管脚本或 Bettbox Forge'
			log "override script '$script' not found, skipping"
		fi
	fi

	local out="$work/config.yaml" validation="$work/validation.log" core
	core=$(core_binary)
	set -- "$base" "$out" "$sid"
	[ "$has_nodes" = 1 ] && set -- "$@" keep-markers "$active_names"
	if ! ucode /usr/libexec/bettbox/render.uc "$@" 2> "$work/render.log"; then
		cat "$work/render.log" >&2
		rm -f "$out"
		die "config render failed"
	fi
	if [ -s "$work/render.log" ]; then
		cat "$work/render.log" >&2
		while IFS= read -r message; do [ -z "$message" ] || log "$message"; done < "$work/render.log"
	fi

	if [ "$has_nodes" = 1 ]; then
		if ! timeout 20 /usr/bin/mihomo bettbox-patch-nodes "$out" "$active_nodes" "$out.patched"; then
			rm -f "$out" "$out.patched"
			die "node library patch failed"
		fi
		mv -f "$out.patched" "$out"
	fi

	if ! timeout 120 "$core" -t -d "$BETTBOX_ETC" -f "$out" >"$validation" 2>&1; then
		tail -5 "$validation" >&2
		rm -f "$out"
		die "config validation failed"
	fi

	if [ -f "$out.sig" ]; then
		if [ -f "$BETTBOX_RUN/fakeip.sig" ] && ! cmp -s "$out.sig" "$BETTBOX_RUN/fakeip.sig"; then
			touch "$BETTBOX_RUN/flush-fakeip"
		fi
		mv -f "$out.sig" "$BETTBOX_RUN/fakeip.sig"
	fi

	mv -f "$out" "$BETTBOX_RUN/config.yaml"
	(sh /usr/libexec/bettbox/sub-export.sh refresh-if-enabled >/dev/null 2>&1) &
)

# Hot-apply through the controller API when the core is running, like
# Bettbox's updateConfig; falls back to a service restart.
apply_live() {
	apply || return 1
	if [ "$(uci_get bettbox.config.enabled)" != "1" ]; then
		/etc/init.d/bettbox stop
		return $?
	fi
	if [ -f "$BETTBOX_RUN/config.yaml" ] && api_call GET /version | grep -q version; then
		# The runtime file is intentionally outside the core home directory.
		# Send validated content instead of relaxing Mihomo's SAFE_PATHS guard.
		# A file body also avoids the per-argument size limit for large profiles.
		local body rc
		body=$(mktemp "$BETTBOX_RUN/reload.XXXXXX") || return 1
		if ! ucode -e 'import {readfile,writefile} from "fs"; let payload=readfile(ARGV[0]); if(payload==null || writefile(ARGV[1],sprintf("%J",{payload:payload,force:true}))==null)die("cannot prepare core reload");' "$BETTBOX_RUN/config.yaml" "$body"; then
			rm -f "$body"
			return 1
		fi
		api_call PUT '/configs?force=true' "@$body" >/dev/null
		rc=$?
		rm -f "$body"
		if [ "$rc" = 0 ] && [ -f "$BETTBOX_RUN/flush-fakeip" ]; then
			api_call POST /cache/fakeip/flush '' >/dev/null 2>&1 || true
			rm -f "$BETTBOX_RUN/flush-fakeip"
		fi
		return "$rc"
	fi
	/etc/init.d/bettbox restart
}

apply_service() {
	# Settings can change inbound ports, DNS, routing, or the enabled flag.
	# When only runtime-patchable keys (mode / log_level) changed while the core
	# is already ready and the rendered config is otherwise unchanged, apply via
	# PATCH /configs to avoid an unnecessary restart.
	if [ "$(uci_get bettbox.config.enabled)" = "1" ]; then
		if [ -f "$BETTBOX_RUN/ready" ] && [ -f "$BETTBOX_RUN/last-good-uci.json" ] &&
			[ -f "$BETTBOX_RUN/config.yaml" ] && api_call GET /version >/dev/null 2>&1; then
			local delta prev_cfg before_hash after_hash
			delta=$(ucode -e '
				import { check_runtime_delta_file } from "/usr/libexec/bettbox/uci-snapshot.uc";
				let r = check_runtime_delta_file(ARGV[0]);
				if (r && r.patchable && length(keys(r.delta)) > 0) printf("%J", r.delta);
			' "$BETTBOX_RUN/last-good-uci.json" 2>/dev/null || true)
			if [ -n "$delta" ]; then
				prev_cfg=$(mktemp "$BETTBOX_RUN/prepatch.XXXXXX") || prev_cfg=""
				if [ -n "$prev_cfg" ]; then
					chmod 600 "$prev_cfg"
					cp "$BETTBOX_RUN/config.yaml" "$prev_cfg"
					before_hash=$(grep -vE '^(mode|log-level):' "$prev_cfg" | sha256sum | awk '{print $1}')
					if apply; then
						after_hash=$(grep -vE '^(mode|log-level):' "$BETTBOX_RUN/config.yaml" | sha256sum | awk '{print $1}')
						if [ -n "$before_hash" ] && [ "$before_hash" = "$after_hash" ] &&
							api_call PATCH /configs "$delta" >/dev/null 2>&1; then
							rm -f "$prev_cfg"
							case "$delta" in
							*'"mode"'*)
								[ "$(uci_get bettbox.config.close_connections)" != "0" ] && api_call DELETE /connections '' >/dev/null 2>&1 || true
								;;
							esac
							(umask 077; ucode -e 'import { save_snapshot_file } from "/usr/libexec/bettbox/uci-snapshot.uc"; exit(save_snapshot_file(ARGV[0]) ? 0 : 1);' "$BETTBOX_RUN/last-good-uci.json") || true
							log "applied runtime-only settings without restart: $delta"
							return 0
						fi
						cp "$prev_cfg" "$BETTBOX_RUN/config.yaml"
						rm -f "$prev_cfg"
						log "config changed beyond runtime PATCH or PATCH failed; falling back to service restart"
					else
						rm -f "$prev_cfg"
						return 1
					fi
				fi
			fi
		fi
		/etc/init.d/bettbox enable && /etc/init.d/bettbox restart
	else
		/etc/init.d/bettbox stop
	fi
}

case "$1" in
apply)
	apply
	;;
live)
	apply_live
	;;
service)
	apply_service
	;;
*)
	die "usage: apply.sh apply|live|service"
	;;
esac
