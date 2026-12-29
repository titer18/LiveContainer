<div align="center">

# LiveContainer · Remote Control Add-On

**把 remote-control 的 8848 HTTP API + MCP 做成 LiveContainer 正式插件（Add-On）**  
不改 LiveContainer IPA · 跟着官方 LC 升级 · 设置页开关 · Bearer Token 鉴权

<img src="LCRemoteAddOn/docs/img/01-addons.png" width="265" alt="插件管理：外部插件 LCRemoteAddOn.dylib"> <img src="LCRemoteAddOn/docs/img/02-remote-control.png" width="265" alt="Remote Control 设置页：Running on :8848">

</div>

> 基于 [congyong/LiveContainer `remote-control`](https://github.com/congyong/LiveContainer/tree/remote-control)（上游 [PR #1746](https://github.com/LiveContainer/LiveContainer/pull/1746)）的 **Add-On 插件化** 版本：
> 插件由两个 dylib 组成 —— 宿主侧 `LCRemoteAddOn.dylib`（`Tweaks/UIAddOns/`）+ guest 侧 `LCRemoteGuest.dylib`（`Tweaks/global/`）。
> 在官方 LiveContainer（带 Add-On 机制的 nightly 20261227+，即 3.8.18-Release `main/527ea7e` 及以上）上直接安装。

## ⚡ 快速安装

1. **下载** → [Releases 最新版](https://github.com/titer18/LiveContainer/releases/latest)：`LCRemoteAddOn.dylib`、`LCRemoteGuest.dylib`
2. **放进 LiveContainer 数据容器** `/var/mobile/Containers/Data/Application/<LC_DATA_UUID>/Documents/Tweaks/`：
   - `UIAddOns/LCRemoteAddOn.dylib`
   - `global/LCRemoteGuest.dylib`
3. **完全退出并重开 LiveContainer** → `设置 → 插件管理 → 外部插件` 出现 `LCRemoteAddOn.dylib`
4. **点它进入 Remote Control 设置页** → 打开 **Enable HTTP server** → Status 变 `Running on :8848`；下方 `TOKEN` 段点 **Copy token**
5. **验证**：`curl http://<device-ip>:8848/api/v1/health` → `{"ok":true,"port":8848,"server":"LiveContainer-Remote/1",…}`

> 📖 **图文详解（目录结构、SSH/Filza 命令、权限、MCP 配置、排错表）**：[`LCRemoteAddOn/README.md`](LCRemoteAddOn/README.md)

## 🧩 它能做什么

| 领域 | 能力 |
|---|---|
| **App 管理** | 列表/详情/安装 IPA（上传或设备端 URL 下载 + job 轮询）/卸载/启动（multitask 窗口）/修改 AppInfo 开关/`replace=0` 同 bundleId 多份并存 |
| **窗口与截图** | multitask 窗口 `scale` / `maximize` / PiP / `close`；宿主整屏截图；`/api/v1/windows` |
| **UI 自动化** | 宿主：accessibility 树、`activate`、`tap`、`taps` 序列、tab 切换、文本输入；guest：`/api/v1/guest/*` 树/点击/截图/OCR（8850 sidecar） |
| **Tweaks** | 列表/上传（`.dylib`、`.zip`、`.framework`、zip 体 framework）/启停（`.disabled`）/删除/新建文件夹/重签（与 UI sign 按钮同一流程） |
| **日志 & 保活** | 宿主日志 `/api/v1/logs`；guest stdout/stderr `/api/v1/logs/guest`；keep-alive：`off / audio / screenAwake / audioAndScreen` |
| **MCP** | 沿用 `tools/mcp/lc_mcp.py`（43 个工具，无需改动）：`LC_REMOTE_URL` + `LC_REMOTE_TOKEN` |

## 📦 版本要求 / 已验证环境

- **LiveContainer nightly 2026-12-27+**（Add-On 机制，上游 `8bfc6d20` 起；稳定版 3.8.0 没有 AddOn，旧 fork 3.8.14 也没有）
- arm64 · iOS 15+
- 真机验证：**iPhone-79 / iOS 17.0.2 / Dopamine rootless / LiveContainer 3.8.18-Release (main/527ea7e)**
- 插件是 ad-hoc 签名 dylib：越狱设备直接可用；非越狱 JIT-Less 需在 LC「模块/Tweaks」页用证书重签一次

## ⚠️ 与 fork 内置 remote-control 版的差异

- App 列表每次请求实时扫描 `Applications`：API 所见即所得；**LC 自己的界面列表需重启**才显示新装/卸载的 app
- 按 bundleId 定位的接口在 `replace=0` 有多份同 bundleId 副本时无法指定具体副本（命中扫描顺序里的一份）
- `POST /api/v1/tweaks/sign`：与 UI sign 按钮同一套 `SecuritySigner` 流程；仅 `force` 默认 false（UI 固定 true，`?force=1` 等价）；无证书时 no-op
- 不含原版 `runApp` 的 UI 专属逻辑（共享 app 转交、`isJITNeeded` 的 JIT 启动）；卸载不删 Keychain；导入 tweak 不做 rpath 补丁
- 其余细节/限制：[`LCRemoteAddOn/README.md`](LCRemoteAddOn/README.md)

## 🗂 仓库结构

| 路径 | 内容 |
|---|---|
| [`LCRemoteAddOn/`](LCRemoteAddOn/) | 插件源码（`Host/` Swift+ObjC、`Guest/` sidecar、`docs/img/` 截图、`build.sh`、图文安装文档） |
| [`tools/mcp/lc_mcp.py`](tools/mcp/lc_mcp.py) | MCP 桥（remote-control 原版，未改） |
| [`docs/MCP.md`](docs/MCP.md) | HTTP API / 43 个 MCP 工具文档（remote-control 原版） |
| [`README.upstream.md`](README.upstream.md) | 原 LiveContainer README（保留） |

**构建**：`cd LCRemoteAddOn && ./build.sh` → `dist/LCRemoteAddOn.dylib`、`dist/LCRemoteGuest.dylib`（Xcode 15.4 / Swift 5.10 实测）

## 🔗 来源 / 许可

- [LiveContainer/LiveContainer](https://github.com/LiveContainer/LiveContainer)（AGPL-3.0）
- [congyong/LiveContainer `remote-control`](https://github.com/congyong/LiveContainer/tree/remote-control) · 上游 [PR #1746](https://github.com/LiveContainer/LiveContainer/pull/1746)（已关闭未合并）
- 本仓库的 `LCRemoteAddOn/` 为前两者的 Add-On 改造，沿用 AGPL-3.0
