# 更新日志

## v2026.12.25 · 2026-12-25

面向 OpenWrt 25.12 / ImmortalWrt 25.12（`x86_64`、`aarch64_generic`、`aarch64_cortex-a53`）。请配套安装 `bettbox 1.19.36-r1` 和 `luci-app-bettbox 1.20.6-r1`。

- **同步上游 `appshubcc/Bettbox v1.20.6`（Mihomo `v1.19.36`）核心与扩展能力**：升级核心源码基线与 `bettbox-forge 1.20.6`（内置 NaiveProxy 支持与新版 `mipstack`/`sing-tun` TUN 依赖），TUN 模式默认启用 `congestion-controller: bbr3`（外部核心不强制覆盖）；同步新版延迟历史评分（空闲时段衰减、置信度缩放、首包握手延迟惩罚 `RecordFirstDelay`）与智能接管选路容差；历史流量保留扩展至最高 `365` 天（设置项新增 `90 / 180 / 365` 天，默认仍为 `7` 天）；节点库支持 `wireguard` / `naive+https` / `naive+quic` / `masque` / `hysteria2+realm+http` / `socks5h` 分享链接导入导出与细化中文错误提示。
- **工具箱新增「真实连接探测」与一键「脱敏诊断报告」**：工具箱路由追踪支持在「模拟追踪」与「真实探测」之间切换（经本机 Mixed 端口发起一次短 CONNECT 后立即断开，通过活动连接表与拨号日志 100% 求值实际规则与出口链，兼容原版核心）；日志页新增一键「诊断信息」弹窗（自动打码订阅 URL、分享链接、密钥、UUID、MAC 后三段、个人 DDNS 域名及公网 IP，支持复制与下载 `.txt`），并同步增强非 HTTPS 局域网下的 `UI.copy()` 复制体验。
- **运行时免重启热应用与启动失败自动回滚 UCI**：仅修改 `mode` / `log_level` 且渲染结果无其它差异时通过 `PATCH /configs` 热生效；服务重启失败时自动回滚 6 个核心网络 UCI 节（不影响订阅、备份与内网回家配置）并恢复上一份可用运行配置；同步新增本地 LuCI 热重载预览服务（`scripts/preview/`）与 `ucode` 后端单元测试集（`tests/ucode/`）。

## v2026.12.20 · 2026-12-20

面向 OpenWrt 25.12 / ImmortalWrt 25.12（`x86_64`、`aarch64_generic`、`aarch64_cortex-a53`）。请配套安装 `bettbox 1.19.35-r1` 和 `luci-app-bettbox 1.20.5-r1`。

- **同步上游 `appshubcc/Bettbox v1.20.5`（Mihomo `v1.19.35`）核心与智能接管能力**：升级核心构建源码与补丁基线至 `v1.20.5` / `v1.19.35`，移植节点延迟历史持久化（`delay_store.go`）与智能接管选路（`smart_pick.go`），暴露 `/bettbox/delay-history`、`/bettbox/delay-ranking` 与 `/bettbox/delay-usage` 接口；在 `render.uc`、UCI 默认配置与 LuCI 设置/代理页中新增「延迟历史」「智能接管」开关、敏感度（懒惰/均衡/积极）及节点延迟排名展示，并修复大请求体 `api_raw` 传参与订阅流量科学计数法解析。
- **单设备优先节点/策略组分流与可搜索分组下拉**：支持为指定设备配置优先直连或指定节点/策略组路由，LuCI 设备选择器升级为可搜索分组下拉框。
- **优化国内托管 DNS 上游组合**：将 `managed-routing.js` 的 `chinaDNS` 调整为腾讯低延迟 UDP（`119.29.29.29#DIRECT`）+ 阿里 DoH（`https://223.5.5.5/dns-query#DIRECT`）跨厂商互备，规避 `doh.pub` 公共 DoH 高频限流超时并保持本地 GeoDNS 精度。

## v2026.12.10-r1 · 2026-12-10

面向 OpenWrt 25.12 / ImmortalWrt 25.12（`x86_64`、`aarch64_generic`、`aarch64_cortex-a53`）。请配套安装 `bettbox 1.19.34-r22` 和 `luci-app-bettbox 1.20.4-r2`。

- **编辑弹框与全站视觉对齐 `luci-zen`（`v0.2.6-r12` / Z Design System v2.0.0）**：将「编辑订阅」与「编辑节点」由右侧全高抽屉升级为桌面端居中圆角浮层弹窗（毛玻璃遮罩、圆形关闭按钮、点击遮罩安全关闭与未保存保护），移动端（`<= 767px`）自动转为带顶部拖拽条的 Bottom Sheet。
- **统一色板、圆角、导航胶囊与清理旧色**：Meridian / Apple 浅深色板、圆角尺度（`18px/14px/10px` 与 `20px/14px/11px`）、5 色强调色、漫反射阴影与顶栏主导航选中胶囊全面对齐 `luci-zen`；补齐宿主模式无循环变量透传，清理残留旧绿调硬编码，并同步递增静态样式缓存版本号。

## v2026.12.10 · 2026-12-10

面向 OpenWrt 25.12 / ImmortalWrt 25.12（`x86_64`、`aarch64_generic`、`aarch64_cortex-a53`）。请配套安装 `bettbox 1.19.34-r22` 和 `luci-app-bettbox 1.20.4-r1`。

- **完整同步上游 `appshubcc/Bettbox v1.20.4` 内核与补丁**：升级核心构建源码基线至 `v1.20.4`，纳入 Fake-IP 缓存批量落盘（`patch_fakeip_batch.go`，降低闪存 I/O）、TLS Session Cache 复用（`patch_session_cache.go`）、底层中继转发优化（`patch_relay.go`）及内核级精准 QUIC 阻断（`patch_block_quic.go`）；在 `120-traffic-history.patch` 与 `render.uc` 中接入 `profile.bettbox-block-quic`，并在 LuCI 设置页新增「QUIC 放行直连」开关及「自动测速间隔 / 延迟容差」覆写项。
- **同步托管分流脚本、节点导入与默认订阅 UA**：同步精简版 `managed-routing.js`（保留绿联 NAS 直连与国内 DoH/Fake-IP 豁免、APNs 5223 推送直连与订阅节点 DNS 兜底）、`managed-routing.uc` 支持 `/etc/bettbox/rules/` 本地规则集且自动将自定义分流规则排在内置直连规则之前；新增 `nodes_import.go` 增强分享链接与 YAML 节点导入兼容性，节点库前置代理快捷选择优先展示常规库内节点；默认订阅拉取 UA 调整为 `ClashMetaForAndroid/2.12.33 Bettbox/v1.20.4`。
- **GitHub Actions 自动清理旧版 Release**：新增 `.github/workflows/cleanup-releases.yml`（每周定时清理 + 支持 `dry_run` 手动触发）与 `.github/scripts/cleanup-releases.py`，并在 `build.yml` 发版成功后自动精简历史 Release 及对应标签，默认仅保留最新 3 个正式版本并始终保护 `latest`。

## v2026.12.08-r1 · 2026-12-08

面向 OpenWrt 25.12 / ImmortalWrt 25.12（`x86_64`、`aarch64_generic`、`aarch64_cortex-a53`）。请配套安装 `bettbox 1.19.34-r21` 和 `luci-app-bettbox 1.20.3-r3`。

- **紧急修复 `backup.sh` 创建备份时覆写 `/etc/config/bettbox` 的严重缺陷**：修复 `backup.sh` `create()` 中 `set --` 覆盖位置参数 `$1` 导致 `tar -cf "$1"` 将备份归档直接写入 `/etc/config/bettbox` 的问题（影响应用内更新前自动备份与手动/WebDAV 备份），并新增输出路径护栏拒绝写入 `/etc/config/*`。

## v2026.12.08 · 2026-12-08

面向 OpenWrt 25.12 / ImmortalWrt 25.12（`x86_64`、`aarch64_generic`、`aarch64_cortex-a53`）。请配套安装 `bettbox 1.19.34-r20` 和 `luci-app-bettbox 1.20.3-r3`。

- **国产 NAS 直连与零 DNS 泄露兼顾**：在 `managed-routing.js` 保留 `v1.20.3` 境外默认 `nameserver`（防冷门海外域名 DNS 泄露）的基础上，内置绿联 NAS 域名（`ug.link`、`ugnas.com`、`ugreen.com`）国内 DoH 解析、Fake-IP 豁免与置顶 `直连` 规则，修复绿联 App 在内网因 GeoDNS 解析到美东节点及 Fake-IP 导致无法连接的问题；同步升级 `dns-policy.uc` 的 `protect_real_ip()`，使「真实 IP 域名」除豁免 Fake-IP 外也自动走国内直连 DNS；`render.uc` 与 `sub-render.uc` 的 YAML 序列化补齐 `+` 开头键名引号转义。
- **完善「内网回家」与 `/sub` 客户端订阅体验**：`sub-render.uc` 在注入回家节点时自动创建 `🏠 回家内网` 策略组（附带路由器内网测速地址 `http://<lan_ip>/` 与 `expected-status: 200-499`，在保持服务端 `MATCH,REJECT` 安全策略的前提下支持真实内网延迟测速）；修复泛域名证书导出带 `*` 通配符 SNI、修复 OpenWrt musl POSIX 正则导致保存域名失败与自签证书校验误报、修复 `sub-export.sh` 校验缺少 MMDB 时卡死超时以及 `sub-publish.js` 二维码弹窗关闭与重置 Token 确认异常。
- **自动化按需构建触发**：`.github/workflows/build.yml` 支持推送 `build/**` 标签按需自动构建与发版（默认 `aarch64_generic`，普通 `main` 提交不触发）。

## v2026.12.03 · 2026-12-03

面向 OpenWrt 25.12 / ImmortalWrt 25.12（`x86_64`、`aarch64_generic`、`aarch64_cortex-a53`）。请配套安装 `bettbox 1.19.34-r19` 和 `luci-app-bettbox 1.20.3-r2`。

- **订阅分发（`/sub`）支持按订阅分别拉取与独立流量头**：扩展 `sub_server.go`、`sub-export.sh`、`sub-render.uc` 与 `sub.uc`，在保留默认 `/sub/<Token>` 兼容的基础上新增 `/sub/<Token>/<订阅ID>` 与 `/sub?token=<Token>&profile=<订阅ID>` 按需缓存渲染（支持各自独立 `Subscription-Userinfo` 流量/到期头与独立订阅文件名，HTTP 写超时放宽至 90s）；LuCI「订阅分发」页新增「按订阅分别拉取」列表，展示每条订阅的流量概览与专属复制/二维码按钮。
- **修复内网回家服务端拒绝内网域名（如 `*.lan.ug.link`）的问题**：更新 `home.uc` 服务端渲染模板，移除服务端 `IP-CIDR`/`IP-CIDR6` 规则的 `,no-resolve` 并启用无监听端口的内部 DNS（`223.5.5.5`/`119.29.29.29`，本地域名走 `system`），使客户端嗅探或反查出的内网域名也能正确解析并放行（公网域名仍由 `MATCH,REJECT` 拦截）。
- **修复 `fw4` 入站放行状态误报**：更新 `home-firewall.sh` 与 `sub-firewall.sh`，补充匹配 OpenWrt 25.12 `fw4` 自动生成的 `!fw4: ubus:bettbox-home[...]` / `!fw4: ubus:bettbox-sub[...]` 注释格式，确保 LuCI 状态标签与清理逻辑准确。

## v2026.12.02 · 2026-12-02

面向 OpenWrt 25.12 / ImmortalWrt 25.12（`x86_64`、`aarch64_generic`、`aarch64_cortex-a53`）。请配套安装 `bettbox 1.19.34-r18` 和 `luci-app-bettbox 1.20.3-r1`。

- **同步上游 `appshubcc/Bettbox v1.20.3` 核心与托管分流**：更新上游 Mihomo 核心源码基线至 `v1.20.3`（继续通过编译标签裁减重型桌面组网组件以控制路由体积），同步 `managed-routing.js` / `managed-routing.json`（`v7`，DoH 分流解析、`nvidia_cn` / `synology` / `private_ip` 规则与 `sniffer`/`arc` 优化，保留 QuickJS-NG 兼容守卫）与 `profile_merge.go` 内置规则组保序逻辑；额外合入 APNs 5223 推送直连与国内 `cn` + `cn_ip` QUIC 免阻断规则；概览页切换代理模式支持自动关闭旧连接（新增 `close_connections` 设置开关，默认开启）。
- **内置独立「一键内网回家」通道（`bettbox-home`）**：复用 Mihomo 原生服务端监听（首选 AnyTLS，可选 Trojan / SS-2022），通过独立 `procd` 进程解耦运行、自动检测并放行 LAN 网段（默认仅放行内网，可选走主代理/直连）、自动管理 `fw4` 入站规则，支持 10 年自签 ECC 证书 / 本地路径 / PEM 上传并输出分享 URI、Clash 配置片段与二维码；同步纳入 sysupgrade 与备份恢复。
- **内置轻量 `/sub` 客户端订阅分发（`bettbox-sub`）**：新增 `/usr/bin/mihomo bettbox-sub-serve` 与 `配置 → 订阅分发` 标签页，零额外依赖支持局域网 / 内网回家 / `127.0.0.1`（Nginx/Lucky 反代）/ 公网访问，自动剥离路由器专属字段并透传或汇总 `Subscription-Userinfo` 流量与到期头，可选自动注入「内网回家」节点与 LAN 分流规则。
- **LuCI 极简现代工具界面重构（Z Design System）**：依据 `DESIGN.md` 对全站 6 大页面与设置模块完成信息架构与视觉统一，补全引导、空状态与骨架加载态，并将运行日志合并进「诊断」工具集；同步调整 `menu.d`、`ui.js`/`ui.css` 与各业务视图。

## v2026.11.27 · 2026-11-27

面向 OpenWrt 25.12 / ImmortalWrt 25.12（`x86_64`、`aarch64_generic`、`aarch64_cortex-a53`）。请配套安装 `bettbox 1.19.34-r17` 和 `luci-app-bettbox 1.20.0-r2`。

- **修复设备黑白名单模式下的直连吞吐回落**：在 `device-access.uc`、`render.uc` 与 `firewall.sh` 中为 TUN + 设备分流模式启用内核 TCP `redirect`（自动分配无冲突 `redir-port`，规避用户态 TUN/gVisor 转发直连 TCP 瓶颈）与 UDP TUN + `ct mark` 快速路径，并在 `fw4` `flow offload @ft` 之前放行 `LAN ↔ TUN` 双向转发，显著提升黑/白名单开启时的直连与满速转发吞吐；同步支持 `allow_lan=0` 与仅 IPv4 绑定时的安全回退。
- **全新「设备分流控制」统一配置体验**：合并原「设备 MAC 控制」与「设备兜底策略」为单一设备管理视图（`device-control.js`），提供 3 格概览统计、统一按设备行选择「完全不走代理 / 进入规则未命中直连 / 未命中走指定节点 / 跟随全局」、在线状态与 DHCP 静态租约识别（`acl.d` 仅增加 `dhcp` 只读权限）、Docker/私有随机 MAC 预警、搜索与添加设备弹窗以及折叠式高级 IP/网段兜底；新增向后兼容的 `device_control_enabled` 字段，关闭总开关时停用兜底规则但保留已配置名单不丢失。
- **全站前端对齐 Z Design System v2.0.0**：补充 `DESIGN.md` 规范声明，在 `ui.js` 引入渐进增强自定义 `<select>` 组件（支持键盘导航、自动翻转与 `<dialog>` Top Layer 适配）；将概览指标卡、出口卡片、设置与各子页微卡片统一为纯白实色独立卡片，优化暗色分段控件对比度、手机端（`< 600px`）零横向溢出与触控高度。
- **加固 LuCI `jsmin` 压缩兼容性与 CI 检查**：新增 `.github/scripts/check-luci-jsmin.js` 并接入 `ci.yml`，修复 `logs.js`、`proxies.js`、`toolbox.js`、`device-picker.js` 等文件中 `return /regex/` 在 OpenWrt LuCI 构建期 `jsmin` 压缩下的语法隐患。

## v2026.11.25 · 2026-11-25

面向 OpenWrt 25.12 / ImmortalWrt 25.12（`x86_64`、`aarch64_generic`、`aarch64_cortex-a53`）。请配套安装 `bettbox 1.19.34-r16` 和 `luci-app-bettbox 1.20.0-r1`。

- **同步上游 `appshubcc/Bettbox v1.20.0` 核心与托管分流**：更新核心源码与 `bettbox-forge 1.20.0`，同步内置托管脚本 `managed-routing.js`（`@version 2026112401`，新增 `games_cn`/`games_download_cn` 直连规则与 UDP 协议选项适配）；`bettbox-merge` 新增 `--nodes-only` 模式，支持为合并订阅指定自定义覆写脚本。
- **修复关闭服务后客户端卡顿并加固 IPv6 边界**：在 `firewall.sh` 接管期间为代理连接打标 `ct mark 0x162`，服务停止或设备绕过时保留轻量化 `reset_input` / `reset_forward` 规则，对残留旧代理连接与 Fake-IP 网段（`198.18.0.0/15`、`2001:2::/48`）立即回复 TCP RST / ICMP Unreachable，避免僵尸连接与 30 秒黑洞超时（卸载时由 `prerm` 彻底清理）；同步修复 `ipv6='0'` 时的 IPv6 流量隔离、未监听协议族 DNS 拒绝，以及开启 IPv6 时由 `device-access.uc` 自动豁免 `br-lan` 本地公网 IPv6 前缀。
- **加固 OpenWrt 路由器层 DNS 与诊断能力**：在 `dns-policy.uc` 新增 `adapt_router_dns()`，自动消除 `dnsmasq ↔ Mihomo(system)` 回环，并在核心直拦 DNS 模式下为 `.lan` 及单标签局域网主机名自动路由至 `127.0.0.1` 与豁免 Fake-IP；`render.uc` 同步 `dns.ipv6` 与 `[::]:port` 双栈监听并生成 Fake-IP 策略签名，变更时由 `apply.sh` / `init.d/bettbox` 自动调用 `/cache/fakeip/flush`；`dnsmasq.sh` 支持 DHCP 变更后自愈与空闲巡检降耗，`dns-forward.uc` 在核心异常退出后自动回退系统 DNS；修复 `health-check.sh` 热转发探测与工具箱 DNS 记录类型及 IPv6 Fake-IP（`2001:2::/48`）识别。
- **LuCI 外观体系与交互重构**：新增 5 色强调色方案（极光蓝/翡翠青/靛蓝紫/极简墨/暖琥珀）并调整 Meridian 默认视觉规范；将独立「资源」导航收口至「设置 → 资源与更新」（拆分 `resources-panel.js`）；连接页新增一键生成自定义分流规则弹窗（`connection-rule.js`）。

## v2026.11.24 · 2026-11-24

面向 OpenWrt 25.12 / ImmortalWrt 25.12（`x86_64`、`aarch64_generic`、`aarch64_cortex-a53`）。请配套安装 `bettbox 1.19.34-r15` 和 `luci-app-bettbox 1.19.10-r2`。

- **工具箱精简与交互重构**：保留 OpenWrt 核心刚需的 4 个排障工具（`网络健康`、`路由追踪`、`DNS 查询`、`流量统计`），收紧 `bettbox.uc` 与 `diagnostic.uc` 的后端允许列表；前端改为全宽 4 卡切换布局与分组分段控件，支持网络健康缓存首屏秒显、路由追踪视觉化出口链与可筛选规则明细表、DNS 应答表（含 `Fake-IP` 标记）以及流量统计按需加载与 KPI/进度条展示，并打通工具间一键带参数跳转。
- **修复服务启动、选用订阅与运行模式切换失败未回退问题**：`diagnostic.uc` 在核心启动失败且进程未存活时自动将 `bettbox.config.enabled` 回滚为 `0`；`overview.js` 将服务开关绑定至真实运行态并在异常时立即回弹；`subscriptions.js` 在启用新订阅失败后自动将 `bettbox.config.profile` 回滚并提交为原订阅；`overview.js` 运行模式切换异常时同步回退核心与 UCI 状态。

## v2026.11.23 · 2026-11-23

面向 OpenWrt 25.12 / ImmortalWrt 25.12（`x86_64`、`aarch64_generic`、`aarch64_cortex-a53`）。请配套安装 `bettbox 1.19.34-r14` 和 `luci-app-bettbox 1.19.10-r1`。

- **同步上游 `appshubcc/Bettbox v1.19.10` 核心与内置托管分流**：刷新 `100`–`130` 核心补丁并新增 `proxy_share`、`nodes`、`node_check`、`warp` 内置 Go 模块及 CLI 子命令；同步内置托管脚本 `managed-routing.js`（`@version 2026112201`）与规则目录（恢复 `FCM` / `ConnectCheck`），并在 `bettbox-forge 1.19.10` 中提取 `nodeRegions` 与支持 `bettboxNodeNames`。
- **新增「节点库」、落地链式代理与一键 Cloudflare WARP**：在 `订阅 → 节点库`（`/etc/bettbox/nodes.json`）中支持批量导入分享链接/YAML、一键注册 Cloudflare WARP、设置落地节点与前置代理（`dialer-proxy`）、指定注入范围/目标策略组/伴随节点以及按当前链路实时延迟测速，并纳入备份与 sysupgrade 保留。
- **全局共享规则、代理配置分享与订阅下载增强**：新增 `shared_managed_rules` 全局托管共享规则（目标组缺失时自动回退到「默认代理」）；代理页节点支持查看确定性 YAML、分享 URI 及内置离线 SVG 二维码并一键存入节点库；单订阅支持 `download_mode`（自动本地代理回退 / 仅直连 / 仅代理）、`skip_cert_verify` 与自定义 `user_agent`。
- **设备名单显示优化**：在 `device-picker.js` 中过滤 `fe80::/10` IPv6 链路本地地址，无有效 IPv4/全局 IPv6 时直接回退显示设备 MAC 与「暂无 IP」标识。

## v2026.11.20 · 2026-11-20

面向 OpenWrt 25.12 / ImmortalWrt 25.12（`x86_64`、`aarch64_generic`、`aarch64_cortex-a53`）。请配套安装 `bettbox 1.19.34-r13` 和 `luci-app-bettbox 1.19.8-r5`。

- **编辑订阅「托管分流」重构瘦身**：修复合并订阅下右上角渲染字面量 `null` 与重复标题问题；将 6 个地区开关改为 2 列紧凑网格、自定义地区压缩为单行编辑；102 项内置目录服务支持关键词实时搜索；30+ 内置开关与策略组排序默认折叠收起。
- **合并订阅状态对齐与全站细节修复**：合并订阅卡片统一显示 `托管分流` 标签并点击直达「托管分流」页，抽屉隐藏不适用的「脚本开关」页；修复工具箱流量统计与导航栏多处 `null` 文本渲染；完善「设置 → TUN」在设备控制接管时的禁用态样式与提示说明。

## v2026.11.18-r2 · 2026-11-18

面向 OpenWrt 25.12 / ImmortalWrt 25.12（`x86_64`、`aarch64_generic`、`aarch64_cortex-a53`）。请配套安装 `bettbox 1.19.34-r13` 和 `luci-app-bettbox 1.19.8-r4`。

- **修复随包核心入站与 TUN 未启动问题**：新增 [130-enable-listeners-tun.patch](bettbox/patches/130-enable-listeners-tun.patch)，恢复 `appshubcc/Bettbox` 核心 `ApplyConfig` 中被桌面端注释的 `updateListeners` 与 `updateTun` 调用，解决独立运行的 OpenWrt `/usr/bin/mihomo` 不创建代理端口与 `bettbox` TUN 网卡的问题；同时修复 `apply.sh` 热重载 `PUT /configs?force=true` 查询参数。
- **OpenWrt 启动就绪与资源优化**：在 `init.d/bettbox` 中新增按系统总内存计算的自适应 `GOMEMLIMIT`（35%，限制 `64MiB`–`768MiB`）、TUN 设备分流模式就绪校验 `bettbox_tun_ready()` 以及 `core_switch` 回退实例判空；`render.uc` 按 `transparent_mode` 自动关闭未使用的 `tproxy-port` / `redir-port` 监听；默认关闭 `geo_auto_update` 并在设置页提示手动更新建议。

## v2026.11.18-r1 · 2026-11-18

面向 OpenWrt 25.12 / ImmortalWrt 25.12（`x86_64`、`aarch64_generic`、`aarch64_cortex-a53`）。请配套安装 `bettbox 1.19.34-r12` 和 `luci-app-bettbox 1.19.8-r3`。

- **应用内无刷新切页与后台轮询清理**：顶栏 8 个主页面改为基于 `L.require` 的应用内平滑切换，消除每次切换整屏白闪与「正在收集数据...」提示；新增 `UI.poll` 自动注销离页页面的后台轮询任务。
- **订阅、编辑抽屉与脚本管理视觉统一**：当前已选用订阅卡改用整卡微弱高亮底色、均匀圆角描边与实心 `✓ 已选用` 胶囊标签；修复「编辑订阅」抽屉 Tab 下划线弧形弯勾、2 列表单半行留白并移除抽屉高级页失效的 `age 密钥`；重构「脚本管理」卡片信息条与底栏对齐（修复 `检查更新` 与 `•••` 折行错位，并支持关联订阅胶囊直跳）。
- **补齐全站 Zen 五色图标徽章与排版瘦身**：修复概览页 4 格指标卡右侧空白第 5 列、手机端 2×2 对齐以及模式条/表格/空状态/日志中残留的旧版绿色硬编码底色；为服务主卡、Geo 数据列表、设置面板、空状态补齐五色圆角图标徽章，并修复设置页长 URL / 域名列表 `wide` 通栏排版。

## v2026.11.18 · 2026-11-18

面向 OpenWrt 25.12 / ImmortalWrt 25.12（`x86_64`、`aarch64_generic`、`aarch64_cortex-a53`）。请配套安装 `bettbox 1.19.34-r12` 和 `luci-app-bettbox 1.19.8-r2`。

- **订阅页面、编辑抽屉与合并弹窗重构**：简化订阅卡片排版与重复状态标签；合并订阅卡片支持提取成员最早到期日、渲染 2 列 SVG 环形流量进度图，并通过 `profile-merge.sh` 与 `bettbox.uc` 持久化展示合并节点总数；合并弹窗改为逐行成员排序/增删与独立「添加成员」栏位；修复「编辑订阅」抽屉 Tab 下划线圆角弯曲、表单半宽留白与标题间距紧凑问题，并同步移除高级页失效的 `age 密钥` 区块。
- **对齐 `luci-zen`（`v0.2.6-r6`）视觉体系与五色图标徽章**：移除已下线的旧版绿主题硬编码进度条与残留变量，补充 `--bg-nested` / `--on-accent` / `--accent-strong` 映射，统一 Meridian（`#ff6a00`）与 Apple（`#007aff`）实心平面卡片与圆角规范，并在顶部导航、概览指标、面板标题、工具箱目录、设置分类及订阅卡片接入五色圆角图标徽章（暗色自动适配）。
- **修复未启动时的 `crond` 日志刷屏并新增日志清空**：修复 `init.d/bettbox` 在未运行服务时遗留 `cron.sh` 定时任务、`cron.sh` 无效执行以及 `crond` 命令行日志匹配报错；日志页新增前端「清空」按钮并保留服务端文件输出与导出能力。
- **精简路由器不适用功能**：工具箱移除 `Age 加解密`、`iPerf3 工具`、`NAT 检测` 及流量统计中的 `应用` 维度；设置页移除无前端入口的 `备份 WebDAV`、`age 身份密钥 (全局)` 与冗余 `SOCKS`/`HTTP` 独立端口配置（保留后端 UCI 向后兼容），同步收紧 `bettbox.uc` 与 `diagnostic.uc` 诊断工具白名单。

## v2026.11.16 · 2026-11-16

面向 OpenWrt 25.12 / ImmortalWrt 25.12（`x86_64`、`aarch64_generic`、`aarch64_cortex-a53`）。请配套安装 `bettbox 1.19.34-r11` 和 `luci-app-bettbox 1.19.8-r1`。

- 核心构建源切换为上游 **`appshubcc/Bettbox v1.19.8`（`core/Clash.Meta`，内嵌 Mihomo `v1.19.34`）**，继承上游 `patch_ipv6`、`patch_idle`、`patch_healthcheck` 等内核稳定性补丁并适配连接历史与流量统计补丁；同时加入 `no_easytier,no_tailscale,no_zerotier,no_fake_tcp` 裁剪标签并保留 `with_gvisor`。
- 配置渲染与默认设置对齐上游 `v1.19.8`：移除已废弃的 `bbr3` 拥塞控制、`exclude_china`、`geodata_mode` 与嗅探硬编码域名；默认 `GeoIP / MMDB` 源迁移至 `geoip.metadb`、开启 `quic-go-disable-ecn` 并改用 `IP-CIDR6` 回环保护规则；托管/合并订阅下跳过外层 QUIC 重复注入；补充 `tun.dns-mode`、`endpoint-independent-nat` 开关以及 `*_bettbox` `rule-providers` 自动补齐。
- 在 `luci-app-bettbox` 本地打包全套 166 个上游分流策略 SVG 图标，并在代理页优先映射本地图标资源，内网/离线打开无需依赖外部 CDN；同步修复 `toolbox.sh` 重复定义并将 `bettbox-forge` 与 `luci-app-bettbox` 版本升至 `1.19.8`。
- 扩展支持 **`aarch64_cortex-a53`（MediaTek Filogic）** 构建目标与在线/离线 APK 更新架构识别，并将 `aarch64_generic` SDK 对齐 `rockchip/armv8`。
- 修复 OpenWrt 固件开启 `CONFIG_USE_LTO` 时 `rquickjs-sys` Rust/C 静态库链接失败的问题。
- 优化 GitHub Actions 构建与校验流程：新增 `push` / `PR` 自动源码检查工作流（`ci.yml`），SDK 构建启用 Rust host toolchain 缓存与官方 CI LLVM 加速，移除已过时的旧版 `reuse-forge` 辅助脚本。
- 完善开源工程文档（`README.md` 附界面预览截图、`AGENTS.md`、`docs/ARCHITECTURE.md`、`docs/ZEN-UI-SPEC.md` 及多固件/内核依赖安装说明）。

## v2026.11.14 · 2026-11-14

面向 NanoPi R5C 使用的 OpenWrt 25.12 `aarch64_generic`。请配套安装 `bettbox 1.19.34-r9` 和 `luci-app-bettbox 1.19.7-r9`。

- 随包 Mihomo 更新到 v1.19.34，包含上游 TUN 自动路由修复，继续提供连接历史和闲置内存回收。
- 修复部分 OpenWrt 版本缺少 ucode `statvfs` 时 Bettbox 管理接口无法加载的问题。上传 APK 前使用 `df` 检查临时空间。
- 移除 LuCI 的 DNS 覆写。DNS 使用订阅或脚本配置，DNS 监听与真实 IP 域名仍可在 DNS 页管理。自定义规则统一附加到订阅规则之前。
- LuCI 支持合并 2 至 8 份订阅。随包核心使用上游合并逻辑处理节点去重、组顺序、冲突和节点 DNS，校验失败时保留上一份配置。
- 订阅可使用随包提供的上游托管脚本和分流目录，可自定义分流规则集与出口。
- 工具箱使用上游流量收集器，提供域名、应用、节点、订阅、规则与时间维度。默认关闭记录，保留期可设置。路由追踪由随包核心按真实规则、DNS 和策略链计算。

## v2026.11.09 · 2026-11-09

面向 NanoPi R5C 使用的 OpenWrt 25.12 **aarch64_generic（ARM64）** 安装包。请一起更新 `bettbox 1.19.33-r8` 和 `luci-app-bettbox 1.19.7-r8`。

- 设备控制支持按来源 MAC 设置白名单和黑名单。主 LAN 上同一 MAC 的 IPv4、IPv6 和普通 DNS 使用同一接管策略。旧 IP／网段条目继续生效，可在选定对应 MAC 后手动移除。
- 设置页隔离浏览器自动填充，避免账号、密钥、数字和文本输入被误计为修改或随其他设置保存。
- Bettbox 与 Mihomo 在线更新在下载失败时通过运行中的本机 Mixed 端口重试，使用同一官方地址和原有校验流程。
- 资源页新增「上传 APK 更新」。可选择同一官方 Release 的两个 OpenWrt APK，校验包内容和架构、拒绝降级并备份配置后离线安装。请在上传前确认文件来源。
- 更新前的配置备份在目标文件系统内创建后原子替换。Geo 更新按钮、进度和结果移入 Geo 数据卡片。

正在运行的 Bettbox 服务会在 APK 更新后重启。更新前配置备份保存在 `/etc/bettbox/state/before-package-update.tar`。

## v2026.11.08 · 2026-11-08

提供 OpenWrt 25.12 的 **x86_64** 和 **aarch64_generic（ARM64）** 安装包：`bettbox 1.19.33-r7`、`luci-app-bettbox 1.19.7-r7`。每台设备需一起更新对应架构的两个 APK，才能使用设备兜底策略。

- 新增「设置 → 设备兜底策略」：按设备 IPv4／IPv6／CIDR 选择沿用全局、直连、拒绝或现有策略组；规则插入全局 MATCH／FINAL 之前，已有业务分流规则仍优先，其他设备不受影响，订阅更新后保留。拒绝无效地址、重叠网段和已不存在的出口。仅在规则模式下生效，不自动识别迅雷进程。
- 新增全局主题设置，提供五种强调色及浅色／深色／跟随系统模式。
- 代理节点按名称识别国家与地区，使用本地 Qure 彩色旗帜和服务图标；保留订阅自定义图标优先级，资源随包提供，并附第三方来源及许可。
- 首页增加最近一分钟上传／下载趋势和当前会话连通性检测记录，复用现有轮询。
- 修复核心更新检查将临时缓存跨文件系统移动到状态目录而失败的问题，改为目标目录内写入临时文件后原子替换。
- 修复日志等级标记与 LuCI 公共样式冲突，压缩等级标签，清理正文重复的系统日志前缀，保留原始日志导出。

- 设备 IP 控制改为可搜索的设备多选框，显示已发现设备名和地址，支持自定义 IPv4／IPv6／CIDR、批量粘贴、去重与单项移除；读取设备列表失败时仍可手动添加，保存前保留地址校验。
- 首页连通性检测将连接时限由 3 秒调整为 5 秒，仅在超时后复测一次；保留两次结果，恢复时显示「复测可达」，持续失败仍报告超时。
- 修复设置页清空列表时提交空数组导致 UCI 无效参数的问题，统一删除已清空的配置项；区分保存失败与已保存但应用失败，并在写入草稿前完成字段校验。
- 真实 IP 域名支持 `DOMAIN`／`DOMAIN-SUFFIX`、可选 YAML 列表前缀及 `DIRECT`／`直连`／`real-ip` 写法；后缀匹配包含根域名和子域名，仍只控制 DNS 的真实地址返回，不替换代理分流策略。
- 修复热更新配置因运行文件位于核心目录外而被 SAFE_PATHS 拒绝的问题；改为通过私有临时文件发送已校验的配置内容，不扩大允许访问的路径。
- 增加 DNS「真实 IP 域名」及启用的 OpenWrt DDNS 域名自动保护，避免内网通过 DDNS 访问端口映射时，Fake-IP 将连接送进核心而绕过 NAT 回流；保留 blacklist／whitelist／rule 过滤语义和原有上游。
- DNS 接管改为常驻 dnsmasq 和独立上游文件的 SIGHUP 热切换，日常启停不再重启解析器；关闭代理时恢复系统上游，保留内网域名规则，并在 WAN DNS 变化时刷新。首次迁移、注册和卸载仍需一次性重载；新增提前于 dnsmasq 启动的文件准备与后台刷新服务、原始 DNS 状态保留及卸载恢复。
- TPROXY／REDIR 明确禁用订阅或覆写脚本遗留的 TUN 接管，避免双重接管使设备绕过策略失效。
- 修复设备 IP 控制使用 TUN 时，策略路由选中的流量被 fw4 转发链拒绝的问题；仅放行指定 LAN 到 Bettbox TUN 的已标记请求，停止时删除自有规则，并在防火墙重载后自动补回。
- 服务／核心／软件包更新任务结束后主动释放属于自己的操作锁，避免页面关闭后残留的完成任务让看门狗长期跳过健康检查；保留任务结果和其他任务的锁。
- 修复代理页在 LuCI 延迟挂载视图时误触发离页清理，导致状态接口已返回、页面仍一直显示「正在读取服务状态」的问题；保留真正离页时的测速队列取消与迟到结果隔离。

## v2026.10.30 · 2026-10-30

提供 OpenWrt 25.12 的 **x86_64** 和 **aarch64_generic（ARM64）** 安装包：`bettbox 1.19.33-r6`、`luci-app-bettbox 1.19.7-r6`。每台设备安装对应架构的一组两个 APK；也可从「资源」页检查在线更新。

### 新增与修复

- 代理测速增加近期成功结果复用（默认 60 秒，可关闭），按核心进程、配置与测试地址隔离，手动单节点测试始终刷新；最多保留 512 条会话结果。共享双并发队列支持取消排队，忽略取消后返回的旧结果，离开页面后停止后续任务。
- 大节点组按每批 48 项加载，保留全量搜索、单节点测试、图标和手机布局；批量任务合并入队时的界面更新，减少大量节点导致的卡顿。
- 新增工具箱「网络健康」和 `bettbox health`，分层报告核心、控制接口、核心 DNS、dnsmasq、上游、显式代理与本机访问，展示 RSS／PSS 等内存指标；明确区分未检测与失败，不将路由器本机探测当作局域网终端验收。
- 看门狗增加周期只读诊断、两次控制接口失败确认及 5 分钟重启冷却；外部 DNS／网站失败仅记录诊断，不重启核心。探测使用运行配置，启停／应用期间跳过检查，重启前再次确认服务状态。
- 配置渲染新增 DNS 静态检查：拒绝核心 DNS 自指向、缺失上游及不完整节点解析配置；潜在 system／dnsmasq 回环只提示核查，不擅自改写上游。
- 修复订阅未提供 DNS 时兜底监听端口固定为 1053 的问题，改为遵循设置，避免自定义端口与启动就绪检查、dnsmasq 转发不一致。
- 保留已有节点专用 DNS 策略，按订阅中明确匹配的节点域名规则补齐缺失项；不推测覆盖 geosite／rule-set 等无法离线判断的策略。
- 订阅支持分享链接、Base64 和混合文本转换，添加订阅增加粘贴导入；完整 YAML 原样保存，按连接参数去重，未知协议／参数明确报错。转换复用按需运行的 QuickJS，不增加常驻服务；失败保留旧订阅，临时下载与解密文件按任务隔离。
- 新增「设置 → 设备控制」：按来源 IPv4／IPv6 或 CIDR 设置白名单（仅列表进入分流）或黑名单（列表直连），默认关闭；覆盖 TUN、TPROXY、REDIR 的透明接管和 DNS，保留内网与端口转发回包豁免。
- 设备控制启用时，TUN 由插件按来源 IP 管理策略路由；核心重启后恢复路由，停止时清理。名单之外的直连流量不再受 Bettbox 的全局 dnsmasq 转发影响。
- 修复普通弹框被上下定位与正文伸展撑满屏幕的问题；删除／放弃修改确认框按内容收缩，长名称可滚动，编辑抽屉仍保持全屏高度。
- 删除脚本、删除订阅、放弃脚本／订阅修改、关闭全部连接及清空历史统一使用紧凑确认框；从连接页打开时自动加载所需样式。
- 首页正常停止时仅由顶部服务卡显示状态，移除统计下方重复的「核心未运行」提示及空白占位；统计读取异常时仍保留错误信息。
- 重做设置页为顶部分类、电脑双列表单和手机单列表单，统一分组起点与行高、压缩留白；保存区贴合内容，刷新保留分类，切换分类保留未保存修改。
- 修复订阅及脚本卡片内边距被公共样式覆盖、流量标题错位的问题，统一电脑和手机端卡片留白、当前订阅边框与操作按钮尺寸。
- 代理页区分服务未启动与控制器异常；未启动时显示当前订阅、启动服务和管理订阅入口，隐藏搜索、排序与测速工具，适配手机及深色模式。
- 修复服务停止确认早于进程退出、首页缓存状态造成额外约 10 秒等待的问题；启停期间暂停统计请求，忽略切换前的迟到结果，完成后立即刷新。
- 合并订阅和脚本为「订阅」入口，提供订阅管理／脚本管理分区；脚本以卡片展示来源、版本、更新和关联订阅，代码编辑收进更多菜单。
- 重做订阅编辑：电脑侧边抽屉、手机全屏，分为基本信息／脚本开关／高级；支持搜索与分类开关，各订阅独立保存，应用失败保留编辑内容。
- 脚本新建、URL／文件导入及管理支持中文名称；保存更新来源，旧脚本可补填链接。
- 脚本页新增检查更新和版本预览，展示上游提交、时间、说明、脚本大小与实际开关数；确认后安装预览文件，下载或校验失败保留旧脚本。
- 连接页新增「活动 / 已关闭 / 全部」、数量、关闭时间及清空历史操作，适配电脑和手机。
- 核心在服务运行期间记录最近 512 条已关闭连接，仅保存在内存；停止或重启服务后清空。关闭单个或全部连接会记入历史，清空历史不影响活动连接。
- 临时读取失败保留页面记录，确认服务停止后清空；官方核心不支持历史时仍可查看活动连接。
- 随包核心在配置加载后主动归还闲置堆内存；运行中每 5 分钟检查，未归还的闲置堆达到 16 MiB 时触发回收，不清空连接、DNS 缓存或 TUN 状态。

### 验证范围

已通过本地离线故障测试、启停／恢复回归、订阅转换与 QuickJS 验证，以及电脑／手机七种屏幕宽度的生产页面测试。发布流程继续执行原生 ucode 语法、双架构 SDK 构建和 APK／更新清单校验。测试、设计预览、排查记录与构建缓存不随源码发布。

设备来源分流、真实 DNS／TUN 路径、DDNS → NAS 连续性与内存变化仍需实际路由器验收。更新运行中的代理会重启服务，已有连接可能短暂中断；APK 更新前会保存配置备份，但不提供 APK 自动回滚。

## v2026.10.27 · 2026-10-27

面向 **OpenWrt 25.12 系列**，提供 **x86_64** 和 **aarch64_generic（ARM64）** 两组安装文件。每台设备只安装对应架构的一组两个 APK：

| 安装包 | 版本 | 内容 |
|---|---|---|
| `bettbox` | `1.19.33-r4` | Mihomo v1.19.33、服务脚本、QuickJS 脚本引擎、更新与诊断工具 |
| `luci-app-bettbox` | `1.19.7-r4` | LuCI 管理界面 |

### 新增与改进

- **核心独立更新**：资源页检查并下载 Mihomo 官方稳定版，校验 SHA-256、架构、版本和配置；保留随包核心与上一选择，提供回退入口。
- **APK 一键更新**：资源页同时更新 Bettbox/LuCI；按设备接受的 APK 架构选择文件，核对发布清单、GitHub digest 和 APK 内部信息，模拟安装事务并自动备份配置。
- **安装包合并**：`bettbox-forge` 随 `bettbox.apk` 安装，仍以独立进程执行覆写脚本；不再需要单独安装 forge APK。
- **QuickJS 引擎**：沿用上游 rquickjs/QuickJS-NG 执行与转换逻辑，保留脚本开关、策略组图标和 `main(config, customOptions)` 接口；默认执行限时 10 秒、JS 运行时内存分配上限 128MiB、栈 512KiB。
- **启停顺序**：重启前校验新配置，核心 API 与自身 DNS 监听就绪后再接管外置规则和 dnsmasq；停止时先恢复普通网络，失败保留可恢复状态。
- **异步管理任务**：启停、应用配置、核心/APK 更新等待真实完成结果；并发切换被拒绝。APK 安装运行在独立 procd 任务中，页面刷新和 rpcd 重连不会取消已受理任务。
- **NAS 外网回包**：TPROXY/REDIR 增加连接跟踪 reply 方向豁免，避免将端口转发回包当作新上网流量接管。
- **界面与诊断**：资源页提供软件/核心版本和更新状态，适配电脑、手机和深色模式；本版亦包含此前已提交的 V4 代理布局、独立单节点测试、订阅图标和移动端修复。
- **发布兼容性**：修复 OpenWrt 25.12.6 SDK 的合包替换元数据写入和 Python 库环境冲突；已编译产物独立保存，发布校验失败后可在源码及文件内容一致时重新打包。

### 安装与升级

下载匹配设备 APK 架构的 `bettbox-…-<架构>.apk` 和 `luci-app-bettbox-…-<架构>.apk`，只保留这一组两个文件，再在它们所在目录执行：

```sh
apk add --simulate --allow-untrusted ./bettbox-[0-9]*.apk ./luci-app-bettbox-[0-9]*.apk bettbox-forge
apk add --allow-untrusted ./bettbox-[0-9]*.apk ./luci-app-bettbox-[0-9]*.apk bettbox-forge
```

最后的 `bettbox-forge` 是新 Bettbox 提供的兼容名称，用来接续旧三包版本可能留下的依赖约束，不是第三个 APK。先核对模拟事务，若出现无关软件删除或冲突，不强制覆盖。首次使用在线更新须先安装包含该功能的本版；后续版本可在“资源 → Bettbox 更新”检查。

附件 `bettbox-update.json` 提供两架构的文件名、版本、大小和 SHA-256，供设备在线更新使用。项目 APK 未接入设备官方源签名密钥，使用 `--allow-untrusted`；在线更新会额外验证固定 GitHub 仓库、发布清单与所有资源的 digest。

### 验证与注意事项

本地源码、隔离进程和电脑/手机页面回归已通过，原生 QuickJS 的 33 个单元用例和 5 个 CLI 用例已在发布构建中通过。测试文件与过程记录仅保留本地；发布流程执行源码检查、两个 SDK 构建、原生 ucode 语法和 APK 元数据/完整性校验，通过后发布附件与更新清单。

尚未在生产路由器执行本版安装或转发验收。核心或软件更新会重启运行中的代理服务，已有代理连接及 DDNS → NAS 连接仍可能短暂中断，不能承诺无感。APK 安装开始后的错误可能已写入部分文件，本版没有 APK 自动回滚；更新前配置备份保存在 `/etc/bettbox/state/before-package-update.tar`，它不是旧 APK 或整个固件的备份。
