# Design System: Bettbox LuCI — Minimalist Network Console
**Project ID:** `18401415027241125303`
**Design System Asset:** `assets/6492765649525301113` (`Bettbox Minimalist Utility`)
**Target Platform:** OpenWrt 25.12 LuCI Web Console (Desktop-first + Mobile Responsive `<= 767px`)

---

## 1. Visual Theme & Atmosphere

Bettbox LuCI adopts a **Minimalist Modern Utility** aesthetic engineered specifically for high-density network telemetry and router configuration without visual fatigue. The mood is calm, clinical, and trustworthy—resembling precision instrumentation paired with crisp editorial whitespace.

- **Clean Surface Separation:** Instead of heavy drop shadows or mismatched gradient fills, visual hierarchy relies on subtle tonal surface stepping—a whisper-cool ice-tinted canvas behind crisp pure-white elevated cards bounded by razor-thin hairline borders.
- **Zero-Noise Telemetry:** Network metrics (speeds, latency, IPv4/IPv6 addresses, PIDs, SHA-256 fingerprints) are set in tabular monospace figures so real-time 1-second updates never cause horizontal text jitter.
- **Host-Neutral Coexistence:** While providing a first-party Light/Dark minimalist utility palette (`meridian` / `apple`), the token architecture cleanly maps to LuCI host CSS custom properties (`--bg-base`, `--bg-panel`, `--text`, `--accent`, `--line`) when running in `host` follow mode (such as `luci-theme-zen`) with zero hard dependency on any external theme package.

---

## 2. Color Palette & Design Tokens

### 2.1 Light Mode Palette (Primary Reference)

| Descriptive Name | Hex Code | CSS Token | Functional Role |
|---|---|---|---|
| **Ice Canvas Tint** | `#F8F9FF` | `--bg` (`--bg-base`) | Main application backdrop behind all panels; creates soft contrast against pure white cards. |
| **Pure Crisp White** | `#FFFFFF` | `--surface` / `--surface-solid` | Primary elevated card surface, solid modals, dropdown menus, and QR framing. |
| **Frosted Mist Slate** | `#EFF4FF` | `--subtle` | Recessed nested wells, inactive segmented tracks, input backgrounds, and skeleton base tracks. |
| **Cool Sky Container** | `#E5EEFF` | `--surface-hover` | Subtle interactive hover state for list rows, secondary pills, and table row highlights. |
| **Deep Obsidian Navy** | `#0B1C30` | `--ink` (`--text`) | Primary headings, KPI numbers, active node titles, and high-contrast body text. |
| **Muted Slate Charcoal** | `#434655` | `--secondary` | Form labels, descriptive subtext, secondary navigation items, and metadata captions. |
| **Cool Steel Gray** | `#64748B` | `--muted` | Placeholder text, timestamps, unit suffixes (`MB/s`), and disabled/timeout indicators. |
| **Soft Periwinkle Hairline** | `#E2E8F0` / `#C3C6D7` | `--bb-line` | 1px card boundaries, table dividers, and quiet input borders (`#C3C6D7` on focusable controls). |
| **Electric Cobalt Blue** | `#2563EB` | `--bb-accent` | Primary call-to-action buttons, active navigation underlines, active toggle switches, and download curves. |
| **Royal Cobalt Press** | `#1D4ED8` | `--accent-strong` / `--accent-press` | Hover/pressed state for primary buttons and active text contrast. |
| **Whisper Azure Wash** | `#DBE1FF` / `#EFF6FF` | `--soft` | Active node card tint, active tab pills, and gentle focus halos. |
| **Vibrant Emerald** | `#10B981` | `--bb-ok` (`--ok`) | Healthy running status dots, low-latency tags (`< 80 ms`), and upload throughput indicator. |
| **Mint Wash** | `#ECFDF5` | `--ok-soft` | Soft background tint behind healthy status badges and "Rule Active" pills. |
| **Warm Amber** | `#F97316` | `--bb-warn` (`--warn`) | Moderate latency (`80–200 ms`), dirty unsaved reminders, and bandwidth caution banners. |
| **Soft Apricot Wash** | `#FFF7ED` | `--warn-bg` | Background tint for non-blocking warnings (e.g., direct WAN PCDN caution). |
| **Crimson Alert** | `#BA1A1A` | `--bb-danger` (`--danger`) | Destructive actions ("Stop Service", "Delete", "Reset"), timeout badges, and error alerts. |
| **Blush Error Tint** | `#FFDAD6` | `--danger-bg` | Hover background for danger buttons and inline validation error callouts. |

### 2.2 Dark Mode Palette (High-Contrast Slate)

| Descriptive Name | Hex Code | CSS Token | Functional Role |
|---|---|---|---|
| **Deep Slate Night** | `#0F172A` | `--bg` | Dark mode primary canvas; deep low-glare backdrop. |
| **Elevated Charcoal Surface** | `#1E293B` | `--surface` / `--surface-solid` | Solid card containers, modals, drawers, and dropdown menus (never translucent over modals). |
| **Recessed Slate Well** | `#0B1220` | `--subtle` | Input wells, segmented control tracks, and monospace code blocks. |
| **Crisp Snow Ink** | `#F1F5F9` | `--ink` | Primary text and dark-mode KPI figures. |
| **Silver Mist** | `#94A3B8` | `--secondary` / `--muted` | Secondary labels and metadata. |
| **Luminous Sky Blue** | `#3B82F6` | `--bb-accent` | High-visibility primary interactive accent on dark surfaces. |
| **Subtle Slate Hairline** | `#334155` | `--bb-line` | 1px card borders and dividers in dark mode. |
| **Coral Red** | `#F87171` | `--bb-danger` | High-contrast danger text and outline in dark mode. |

### 2.3 LuCI Host-Theme Pass-Through (`host` Mode)

When `body[data-bb-style="host"]` is active, `.bb-app` inherits host variables without overwriting them:
- `--bg: var(--bg-base, #F8F9FF)`
- `--surface: var(--bg-panel, #FFFFFF)`
- `--subtle: var(--bg-input, #EFF4FF)`
- `--ink: var(--text, #0B1C30)`
- `--secondary: var(--text-secondary, #434655)`
- `--bb-accent: var(--accent, #2563EB)`
- `--bb-line: var(--line, #E2E8F0)`

---

## 3. Typography Rules & Hierarchy

Bettbox uses a clean geometric sans-serif paired with a strict tabular monospace font so Chinese UI labels and numeric network telemetry align cleanly.

- **Primary Sans Stack:** `"Inter", system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC", "Microsoft YaHei", sans-serif`
- **Telemetry & Code Stack:** `"JetBrains Mono", "Cascadia Code", Consolas, monospace` with `font-variant-numeric: tabular-nums`

| Level | Size / Line-Height | Weight | Tracking | Usage |
|---|---|---|---|---|
| **KPI Display** | `28px–31px / 1.2` | `600` (SemiBold) | `-0.025em` | Overview live download/upload speed, active connections, core memory. |
| **Page Title** | `20px / 28px` | `600` (SemiBold) | `-0.02em` | View headings (`概览`, `代理与策略组`, `内网回家`). |
| **Section / Card Title** | `15px / 22px` | `600` (SemiBold) | `-0.01em` | Panel headers, policy group names, modal headers. |
| **Body Default** | `14px / 20px` | `400` (Regular) | `0em` | Standard copy, list items, helper descriptions. |
| **Label / Form Caption** | `12px / 18px` | `500–600` | `0em` | Input labels, secondary metadata, compact buttons. |
| **Micro Tag / Overline** | `11px / 14px` | `600–700` | `+0.04em` | Status pills, protocol tags (`AnyTLS`, `Selector`), breadcrumbs. |
| **Mono Data / Code** | `12px–13px / 1.45` | `500` (Medium) | `0em` | IP addresses, CIDRs, latency (`38 ms`), YAML/URI snippets, SHA-256 fingerprints. |

---

## 4. Geometry, Elevation & Shadows

A disciplined 3-step corner scale eliminates the current mix of mismatched radii across subviews:

- **Main Panel Cards & Modals:** Gently rounded corners (`12px`, `--bb-radius`) with a 1px hairline border (`1px solid var(--bb-line)`) and whisper-soft ambient shadow (`0 1px 3px rgba(11, 28, 48, 0.04)`).
- **Controls, Inputs, Buttons & Micro-Cards:** Subtly rounded corners (`8px`, `--bb-control-radius`) for all `<input>`, `<select>`, `.btn`, node micro-cards, and nested configuration wells.
- **Tags, Segmented Pills & Code Badges:** Crisp small corners (`6px`) or full pill capsules (`9999px`) strictly reserved for status dots, active switches, and compact status badges.
- **Floating Overlays & Solid Surface Rule:** Modals (`.modal:has(.bb-modal-content)`), slide-over drawers, dropdown menus (`.bb-select-menu`), and device pickers **must** use opaque `--surface-solid` with elevated diffused shadow (`0 8px 24px rgba(11, 28, 48, 0.10), 0 2px 6px rgba(11, 28, 48, 0.05)`)—never transparent glass that degrades text legibility.

---

## 5. Component Specifications

* **Top Navigation Bar:** Sticky `56px`-tall horizontal bar with Bettbox mark on the left, **6 unified top-level tabs** (`概览`, `代理`, `连接`, `配置`, `诊断`, `设置`), active state marked by a `2px` bottom Electric Cobalt Blue (`#2563EB`) indicator bar and `#2563EB` bold text; right side holds only a compact status capsule and a light/dark toggle icon button (eliminating duplicate "Theme" buttons on individual pages).
* **Sub-Navigation Strip:** Used inside multi-view pillars (`配置`: 订阅与合并 / 覆写脚本 / 自建节点库；`诊断`: 网络健康 / 路由追踪 / DNS / 流量统计 / 日志；`设置`: 基础与外观 / 代理与 DNS / 设备分流 / 内网回家 / 内核与维护) as a clean `1px`-bottom-bordered underline tab bar.
* **Segmented Controls:** Recessed `#EFF4FF` pill track (`padding: 3px`, `border-radius: 8px`) with crisp `#FFFFFF` active segment (`box-shadow: 0 1px 3px rgba(11, 28, 48, 0.08)`), used for `规则 / 全局 / 直连` mode switching and `10 年自签 / 本地路径 / 上传 PEM` cert mode switching.
* **Buttons:**
  * *Primary:* Solid `#2563EB` fill, `#FFFFFF` text, `8px` radius, `36px` desktop height (`44px` mobile).
  * *Secondary / Default:* Pure white `#FFFFFF` fill, `1px solid #C3C6D7` border, `#0B1C30` text, subtle `#EFF4FF` hover.
  * *Soft:* `#DBE1FF` / `#EFF6FF` background, `#1D4ED8` text, borderless—used for non-destructive secondary tools (`复制`, `一键测速`).
  * *Danger:* `#FFFFFF` (or `#1E293B` dark) solid fill, `1px` crimson border, `#BA1A1A` text; fills with `#FFDAD6` on hover.
* **Node Micro-Cards (Proxies Grid):** Pure white `#FFFFFF` surface, `8px` radius, `1px` border. Active node shifts to `#EFF6FF` subtle wash with `1.5px solid #2563EB` border and a check icon. Displays region badge + node name on top, protocol tag + latency pill on bottom.
* **Inputs, Selects & Switches:** `36px` height on desktop (`44px` on mobile, `16px` font size to prevent iOS auto-zoom), crisp `1px` hairline border, `3px` `#2563EB` (20% opacity) focus ring. Toggles use pill track (`42×24px`) with `#2563EB` active fill.
* **QR & Code Export Cards (Homebound):** QR code is always framed inside a pure `#FFFFFF` padded square (`padding: 10px`, `border-radius: 8px`) regardless of light/dark mode so camera scanners read reliably. YAML/URI blocks use `#0B1220` or `#EFF4FF` recessed monospace containers with one-click copy buttons.

---

## 6. Core State Patterns (Completing Missing Flows)

1. **First-Run Onboarding Stepper (`配置` / `概览`):** When zero profiles exist, display a calm 3-step horizontal guide (`1. 导入订阅或节点` → `2. 确认透明代理模式` → `3. 启动核心服务`) instead of dropping the user onto raw empty tables.
2. **Actionable Empty States:** Every list view (`订阅`, `代理`, `连接`, `日志`, `设备分流`) must provide a centered empty card with a 1-line line-art icon, clear explanation, and 1 primary CTA (`从链接导入订阅` / `清除筛选条件` / `开启核心服务`).
3. **Shimmer Skeleton Loading States:** Initial RPC/REST fetches render fixed-height skeleton placeholders matching final card geometry (`1.5s ease-in-out` subtle shimmer between `#EFF4FF` and `#E5EEFF`) to guarantee zero cumulative layout shift (`CLS = 0`).
4. **Stopped / Degraded Core Recovery Banner:** When Mihomo is stopped or unreachable, KPI cards display clean `—` placeholders while the Service Control Hero Bar offers a single-click `启动服务` / `查看最近日志` recovery path without modal interruption.

---

## 7. Information Architecture & Responsive Layout Principles

### 7.1 Consolidated 6-Pillar Navigation

Reduces redundant top-level clutter and merges overlapping sub-tools into clear mental models (all legacy LuCI menu paths redirect cleanly for bookmark compatibility):

| # | Pillar (`admin/services/bettbox/*`) | Merged Scope & Sub-Tabs |
|---|---|---|
| 1 | **`overview`（概览）** | Service hero switch + mode segmented bar, 4-KPI telemetry row, Dual-Exit & Traffic summary, 3×2 Connectivity matrix. |
| 2 | **`proxies`（代理）** | Search/filter/sort toolbar + collapsible policy group cards with 4-column node grids + node share modal/QR. |
| 3 | **`connections`（连接）** | Live/History segmented switch, protocol/keyword filter bar, responsive table (desktop) / card list (mobile), 1-click rule creation drawer. |
| 4 | **`profiles`（配置）** | Sub-tabs: `订阅与合并`（含首次引导与空状态）、`覆写脚本`（兼容旧 `scripts` 路由）、`自建节点库`（导入/Warp/落地节点）。 |
| 5 | **`toolbox`（诊断）** | Sub-tabs: `网络健康`、`路由追踪`、`DNS 查询`、`流量统计`、`运行日志`（将分散的 `logs` 收口为诊断一环，并保留 `/logs` 直达兼容）。 |
| 6 | **`settings`（设置）** | Sub-tabs: `基础与外观`、`代理与 DNS`、`设备分流`、`内网回家`（独立进程网关）、`内核与维护`（Geo/内核/APK 更新与备份，兼容旧 `resources` 路由）。 |

### 7.2 Responsive Grid & Breakpoints

- **Desktop (`>= 1024px`):** Centered max-width container (`1360px` max, `24px` side padding), `16px` vertical rhythm, `4`-column KPI and node grids, `2`-column settings/homebound panels (`60/40` split for network/traffic).
- **Tablet (`768px – 1023px`):** `2`-column KPI and node grids; settings sub-tabs scroll horizontally without wrapping.
- **Mobile (`<= 767px`):**
  - Top bar compacts to brand + status dot + theme icon; 6 primary tabs render as a horizontal scrollable pill strip (`padding: 0 12px`).
  - All grids collapse to `2×2` (KPI metrics) or `1`-column stacked cards (forms, exit IPs, connectivity rows).
  - Every interactive button, switch, select trigger, and input enforces `min-height: 44px` and `16px` input font size for thumb ergonomics.
