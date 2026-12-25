# Bettbox 本地 LuCI 热重载预览

改完 `luci-app-bettbox/htdocs/` 下的 JS / CSS 后直接刷新浏览器即可生效，无需重新打包或上传到路由器。

## 1. 零配置离线 Mock 预览（无需连接路由器）

```sh
BETTBOX_PREVIEW_MOCK=1 node scripts/preview/server.js
```

打开浏览器访问 `http://127.0.0.1:8377/`。内置轻量 LuCI 垫片与样例数据，可直接预览各页面、外观主题、`真实探测` 与 `脱敏诊断信息` 交互。

## 2. 连真机只读预览（推荐调试真机数据）

```sh
ROUTER=root@10.0.0.1 node scripts/preview/server.js
```

- `luci-app-bettbox/htdocs/luci-static/resources/{bettbox,view/bettbox,icons}/` 直接从本地仓库读取（`Cache-Control: no-store`）；
- 其他 `/luci-static/` 静态资源代理自路由器（可通过 `THEME=zen` 切换宿主样式表）；
- `/ubus/` 请求经一条常驻 SSH + `bridge.uc` 桥接转发到路由器，默认只放行 `acl.d/luci-app-bettbox.json` 中的读方法；
- 如需在本地预览中执行写操作，显式加环境变量 `BETTBOX_PREVIEW_WRITE=1`。
