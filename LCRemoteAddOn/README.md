# LCRemoteAddOn — LiveContainer Remote Control 插件 · 图文安装与使用指南

把 [congyong/LiveContainer `remote-control`](https://github.com/congyong/LiveContainer/tree/remote-control)（对应上游 [PR #1746](https://github.com/LiveContainer/LiveContainer/pull/1746)）的 **8848 HTTP API + MCP** 改造成 LiveContainer 正式 **Add-On 插件**：
不改 LiveContainer IPA，跟着官方 LC 升级即可。

| 设置 → 插件管理 → 外部插件 | 点插件进入 Remote Control 设置页 |
|---|---|
| ![插件管理](docs/img/01-addons.png) | ![Remote Control](docs/img/02-remote-control.png) |

> 图 1：`设置 → 插件管理`，外部插件里出现 `LCRemoteAddOn.dylib`。
> 图 2：`Remote Control` 设置页，打开 **Enable HTTP server** 后 Status 显示 `Running on :8848`（截图裁到 TOKEN 段之前，真机上的 TOKEN 在更下方）。

---

## 1. 它是什么

两个 ad-hoc 签名的 arm64 dylib：

| 产物 | 放到 LC 数据容器里的位置 | 作用 |
|---|---|---|
| `LCRemoteAddOn.dylib` | `Documents/Tweaks/UIAddOns/` | **宿主插件**：设置页 + HTTP 服务器（默认 8848）+ Bearer 鉴权 + app 管理 + 窗口/截图/UI 自动化 + tweak 管理 + keep-alive |
| `LCRemoteGuest.dylib` | `Documents/Tweaks/global/`（或单个 app 的 tweak 文件夹） | **客侧插件**：在 LiveProcess（guest）进程里起 `127.0.0.1:8850` sidecar（guest UI 树/点击/截图/OCR），并把 guest 的 stdout/stderr 重定向到 `guest-logs/` |

工作方式：

```
┌──────────────── LiveContainer 宿主进程 ──────────────────────────┐
│  TweakLoader ← Tweaks/global/*.dylib  +  Tweaks/UIAddOns/*.dylib  │
│  LCRemoteAddOn.dylib                                               │
│    ├─ 设置页（LCUITweakHelper.registerSettingsPage）              │
│    └─ HTTP :8848（除 /health 都要 Bearer token）── /api/v1/*      │
│                                         │ /api/v1/guest/* 转发    │
│  LiveProcess.appex（guest app 进程）     ▼                         │
│  LCRemoteGuest.dylib → 127.0.0.1:8850 sidecar + 日志重定向         │
└────────────────────────────────────────────────────────────────────┘
```

---

## 2. 前置条件

- **带 Add-On 机制的 LiveContainer**：上游 main 自 2026-12-26（`8bfc6d20`）起有 `LCUITweakHelper` / `LCAddOn`，
  即 **nightly 20261227 及以后**（本指南用 3.8.18-Release `main/527ea7e` 验证）。
  稳定版 3.8.0 与旧的 fork main(3.8.14) **没有** `插件管理` 入口。
- arm64，iOS 15+，与 LC 要求一致。
- 越狱设备（Dopamine 等）可直接加载 ad-hoc 签名 dylib；**非越狱** 的 JIT-Less 需在 LC 的「模块 / Tweaks」页给这两个 dylib 重签一次。
- 设备与电脑同一局域网（或 Tailscale），能访问到手机的 8848 端口。

已验证环境：**iPhone-79 / iOS 17.0.2 / Dopamine rootless / LiveContainer 3.8.18-Release (main/527ea7e)**。

---

## 3. 安装步骤

### 第 1 步：拿到两个 dylib

- **下载**：[Releases 最新版](https://github.com/titer18/LiveContainer/releases/latest) 的
  `LCRemoteAddOn.dylib` 和 `LCRemoteGuest.dylib`（或本仓库 `LCRemoteAddOn/dist/` 里自己构建的产物）。
- **自己构建**：

  ```bash
  cd LCRemoteAddOn
  ./build.sh
  # 产物：dist/LCRemoteAddOn.dylib  dist/LCRemoteGuest.dylib
  ```

### 第 2 步：找到 LiveContainer 的数据容器

LiveContainer 是普通 App，它的数据在：

```
/var/mobile/Containers/Data/Application/<LC_DATA_UUID>/Documents/
```

`<LC_DATA_UUID>` 每次重装 / 升级 LC 都可能变，**不要照抄别人机器上的 UUID**。找到它的方法：

```bash
# ① 越狱设备 SSH（root）——最直接：
ssh root@<device-ip> 'ls -d /var/mobile/Containers/Data/Application/*/Documents/Tweaks'
# 输出那一行的 <LC_DATA_UUID> 就是当前 LC 的数据容器
```

- 图形界面：Filza 里进 `/var/mobile/Containers/Data/Application/`，逐个看 `Documents/Tweaks`（或直接搜索 `UIAddOns`）。
- 也可以用 ios-mcp 的 `get_app_info com.kdt.livecontainer` 看 `data container` 字段。

### 第 3 步：把两个 dylib 放到指定目录

目标结构（`Documents/Tweaks/` 是 LC 的 tweaks 根目录）：

```
.../Documents/
└── Tweaks/
    ├── UIAddOns/                  ← 宿主插件目录（必须直接放这一层）
    │   └── LCRemoteAddOn.dylib
    ├── global/                    ← 全局模块（所有 guest 都会加载）
    │   └── LCRemoteGuest.dylib
    ├── TweakLoader.dylib → ...    （LC 自带符号链接，别动）
    └── <其他已有 tweak>
```

SSH 一键命令（把 UUID 换成第 2 步查到的）：

```bash
LC_DATA=/var/mobile/Containers/Data/Application/<LC_DATA_UUID>
mkdir -p "$LC_DATA/Documents/Tweaks/UIAddOns" "$LC_DATA/Documents/Tweaks/global"
cp LCRemoteAddOn.dylib "$LC_DATA/Documents/Tweaks/UIAddOns/"
cp LCRemoteGuest.dylib "$LC_DATA/Documents/Tweaks/global/"
chown -R mobile:mobile "$LC_DATA/Documents/Tweaks/UIAddOns" "$LC_DATA/Documents/Tweaks/global"
chmod 644 "$LC_DATA/Documents/Tweaks/UIAddOns/LCRemoteAddOn.dylib" "$LC_DATA/Documents/Tweaks/global/LCRemoteGuest.dylib"
ls -la "$LC_DATA/Documents/Tweaks/UIAddOns" "$LC_DATA/Documents/Tweaks/global"
```

> 也可以用 Filza 粘贴（files 的所有者是 `mobile:mobile`，权限 644）。
>
> ⚠️ **不要改文件名**：`LCUITweakHelper.registerSettingsPage` 用 `dladdr` 取「dylib 所在目录名 `UIAddOns` + 文件名」生成
> identifier，与 `插件管理 → 外部插件` 列表的 `external.<文件名>` 对应。改名/放到子目录会导致点进去没有 Remote Control 设置页。
>
> `LCRemoteGuest.dylib` 放 `global/` 时**所有 guest 都会加载它**（它在宿主进程里会自己跳过，不会重复起 8848）。
> 只想让某个 app 用 guest 自动化，可以改放到该 app 的 tweak 文件夹，并在 app 设置里选对应 tweakFolder。

### 第 4 步：完全退出并重开 LiveContainer

- 从多任务里**划掉** LC 再打开（只回桌面不算），让 LCBootstrap 重新加载插件。
- 打开 **设置 → 插件管理**：确认顶部「启用插件」开关是**开**的；「外部插件」里应出现 **`LCRemoteAddOn.dylib`**（图 1）。
- 如果列表为空：检查第 3 步路径/文件名/权限后重启 LC；确认 LC 是带 AddOn 的版本（页面底部显示 `Version 3.8.18-Release (main/527ea7e)` 这类 nightly）。
- 首次加载后系统日志里能看到 `Loaded tweak LCRemoteGuest.dylib` / `Loaded tweak LCRemoteAddOn.dylib`。

### 第 5 步：打开 Remote Control 设置页并启用

在 **插件管理 → 外部插件** 里点 `LCRemoteAddOn.dylib` → 进入 **Remote Control** 页面（图 2）：

- 打开 **Enable HTTP server** → `Status` 变成 `Running on :8848`（默认端口 8848）。
- `Port` 可改 1024–65535，点 **Apply** 立即重启服务器。
- `Keep-alive` 默认 `Silent audio (online while locked)`；可选 Off / Screen stays awake / 两者。
- 下方 `TOKEN` 段就是 Bearer token：点 **Copy token** 复制；**Regenerate** 立即轮换（已连接客户端会 401）。
- 这些设置存在 app-group defaults（`group.com.SideStore.SideStore`：`LCRemoteEnabled` / `LCRemotePort` / `LCRemoteToken` / `LCRemoteKeepAlive`），**重启 LC 后自动恢复**。
- 默认是关闭的（opt-in）；服务只在 LC 在前台时监听，退到后台会被挂起（keep-alive 可缓解锁屏后的挂起）。

### 第 6 步：验证

```bash
# 不需要 token
curl http://<device-ip>:8848/api/v1/health
# {"ok":true,"port":8848,"server":"LiveContainer-Remote/1","version":"3.8.18"}

TOKEN=<设置页里 Copy token 的内容>
curl -H "Authorization: Bearer $TOKEN" http://<device-ip>:8848/api/v1/config
curl -H "Authorization: Bearer $TOKEN" http://<device-ip>:8848/api/v1/apps
```

- 不带 token 访问 `/api/v1/apps` 应返回 `401`。
- `GET /api/v1/tweaks`、`GET /api/v1/windows`、`GET /api/v1/screenshot -o shot.jpg` 也可以顺手试。
- 打开某个 app（multitask 窗口）后再用 guest 接口验证 8850 sidecar：

  ```bash
  curl -X POST -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
       -d '{"bundleId":"<app bundle id>"}' http://<device-ip>:8848/api/v1/apps/open
  curl -H "Authorization: Bearer $TOKEN" http://<device-ip>:8848/api/v1/guest/info
  curl -H "Authorization: Bearer $TOKEN" -o guest.jpg http://<device-ip>:8848/api/v1/guest/screenshot
  ```

### 第 7 步：接 MCP 客户端（可选）

MCP 桥沿用 remote-control 的 `tools/mcp/lc_mcp.py`（43 个工具，无需修改）：

```json
{
  "mcpServers": {
    "livecontainer": {
      "command": "python3",
      "args": ["/path/to/LiveContainer/tools/mcp/lc_mcp.py"],
      "env": {
        "LC_REMOTE_URL": "http://<device-ip>:8848",
        "LC_REMOTE_TOKEN": "<设置页 Copy token 的内容>"
      }
    }
  }
}
```

完整 HTTP 路由与 MCP 工具表见 [docs/MCP.md](../docs/MCP.md)。

---

## 4. 常见问题 / 排错

| 现象 | 原因 / 处理 |
|---|---|
| 设置里没有「插件管理」入口 | LC 版本太旧（稳定版 3.8.0 / 旧 3.8.14 没有 AddOn）；换 nightly 20261227+ |
| 插件管理里没有 `LCRemoteAddOn.dylib` | 文件不在 `Documents/Tweaks/UIAddOns/`（不能是子目录）、文件名被改、权限不是 `mobile:mobile 644`；改好后**完全重启 LC** |
| 插件在列表里，但点进去没有 Remote Control 页 / 直接卡住 | dylib 被改名或挪了目录（identifier 对不上）；改回原名原目录重启 LC |
| 点了 Enable HTTP server 但 Status 还是 Off / 报错 | 看 `GET /api/v1/logs`（宿主日志，含 `[LCRemoteAddOn] server …` 的 NSLog）；端口被占用就换端口 |
| `curl` 连不上 8848 | LC 要在前台；确认设备 IP（`Settings → Wi-Fi` 或 `ipconfig getifaddr en0` 对端）；端口是否被改；同网段/Tailscale 是否通 |
| 401 unauthorized | token 用当前设置页 `TOKEN` 段的（或 `Library/Preferences/group.com.SideStore.SideStore.plist` 的 `LCRemoteToken`）；点过 Regenerate 旧 token 即失效 |
| `from-url` 下载一直 `running` | 首次用 `POST /api/v1/apps/from-url` 时 iOS 会弹「本地网络」权限，点**允许**后 job 才会继续（实测卡了很久，点允许后 1 秒内 done） |
| `/api/v1/guest/*` 返回 502 | guest app 没在跑；先用 `/api/v1/apps/open`（multitask 窗口）打开它；`LCRemoteGuest.dylib` 要在 `Tweaks/global/`（或该 app 的 tweak 文件夹） |
| `POST /api/v1/tweaks/sign` 返回 `signed:false` + `no certificate configured…` | LC 还没导入证书（设置 → 导入证书）；导入后再调用即可。没证书时 LC 自己的 sign 按钮也不会显示 |
| 新装/卸载的 app 在 LC 界面列表看不到 | Add-On 写不进宿主的内存列表：API 已立即生效，**重启 LC** 后界面列表刷新（或看 `/api/v1/apps`） |

---

## 5. 与 fork 内置 remote-control 版的差异 / 限制

原实现编译在 `LiveContainerSwiftUI` 模块内，直接用 internal Swift 类型（`DataManager`、`LCAppModel`、`LCPath`、
`LCContainer`、`LCUtils` 的 Swift extension）。dylib 链接不到这些符号（已用 `nm -gU` 核对：`DataManager` / `LCAppModel` 零导出），
所以 `Host/Sources/LCRemoteSupport.swift` 里用导出的 ObjC 类 + 磁盘扫描做了等价替代：

- **App 列表**：每次 API 调用重新扫描 `Documents/Applications` + app-group 共享 Applications（`LCAppInfo`）。
  安装/卸载在 API 里立即生效；**LC 自己的界面列表要重启才刷新**。
- **启动 app**：`/apps/{id}/launch`、`/apps/open` 支持 multitask（`LCUtils.launchMultitaskGuestApp`）与普通模式
  （`LCSharedUtils.launchToGuestAppWithClassicMode:`）；不含原版 `runApp` 的 UI 专属逻辑（把已有窗口提前、共享 app 转交、`isJITNeeded` 的 JIT 启动流程）。
- **`replace=0` 同 bundleId 多份**：`/api/v1/apps` 会列出全部副本；但按 bundleId 定位的接口（detail/launch/delete）只能命中扫描缓存里的一份，**无法指定是哪一份副本**（原版 `.first` 同样不确定）。
- **Tweak 上传 `.zip` / `.framework`**：修了原分支 bug —— 原来解压后按 `上传名.zip` 落盘，`list()` 识别不了；
  现在按 zip 内真实名字落盘（`Foo.dylib` / `Bar.framework`），也支持 zip 体 + `?filename=Bar.framework`。
- **Tweak 重签** `POST /api/v1/tweaks/sign`：与 UI 右上角 sign 按钮**同一套流程**（候选筛选 → `LCRemoteCheckCodeSignature`
  跳过有效签名 → `LCPatchAppBundleFixupARM64eSlice` → 导出的 `SecuritySigner.signWithFileURLs:key:pass:`，
  key=`LCUtils.certificateData`、pass=`LCSharedUtils.certificatePassword`，并报告 before/after cdhash）。
  唯一区别：按钮固定 `force:true`，API 的 `force` 默认 false（已有效签名的跳过），`?force=1` 即完全等价。
  无证书时 no-op 并返回 `error:"no certificate configured…"`。`Import Tweak` 仍**不**自动重签、也不做 `LCParseMachO` 的 rpath 补丁。
- **卸载** `keepData=false`：只删数据容器目录，不再删 Keychain 条目（`LCUtils.removeAppKeychain` 同为 Swift-only）。
- **guest 日志文件名**：用 `guestAppInfo` 的 `relativeBundlePath` → 拿不到时用 `LCDataUUID`（原版用 `selected`）；
  目录仍为 `<appGroup>/LiveContainer/RemoteControl/guest-logs/<safe>_<pid>.log`。
- **guest sidecar**：`LCGuestSidecar.m` 基本原样编译进 `LCRemoteGuest.dylib`，由 dylib constructor 在 LiveProcess 里调 `LCGuestSidecarStart()`。
  实测 guest 里 `containerURLForSecurityApplicationGroupIdentifier:` 被 LC hook 到了假 AppGroup 目录，
  所以读写 token / 写 guest-logs 改用 LC 传给 guest 的真实路径 `NSUserDefaults.lcAppGroupPath`（`LCGroupURL()` / `LCRemoteGroupURL()` 已改）。

---

## 6. 源码结构 / 构建

```
LCRemoteAddOn/
  Host/
    LCRemoteAddOn-Bridging.h     # 宿主导出符号的最小 ObjC 声明（LCAppInfo/LCUtils/LCSharedUtils/LCUITweakHelper/窗口类/extract/SecuritySigner）
    LCRemoteAddOnMain.m          # __attribute__((constructor))：仅宿主进程 → 主队列调 LCRemoteAddOnEntry.start()
    LCRemoteSignSupport.m        # checkCodeSignature 等价（fcntl F_ADDFILESIGS_RETURN / F_CHECK_LV）
    Sources/                     # 从 LiveContainerSwiftUI/RemoteControl 拷来的 Swift 实现（已做上述改写）
      LCRemoteSupport.swift      # 新增：路径/组 defaults/App 扫描/容器解析/启动器/@objc 入口
      ...
  Guest/
    LCGuestSidecar.m             # 来自 LiveProcess（1061 行 ObjC，仅改 LCGroupURL 取真实 app-group 路径）
    LCRemoteGuestMain.m          # constructor：仅 guest 进程 → stdout/stderr 重定向 + LCGuestSidecarStart()
  docs/img/                      # 本指南的两张真机截图
  build.sh                       # 本机 Xcode 构建（不依赖 Xcode 工程 target）
```

```bash
./build.sh
# dist/LCRemoteAddOn.dylib  dist/LCRemoteGuest.dylib  （arm64 · ad-hoc signed · codesign --verify --strict 通过）
```

本机验证环境：Xcode 15.4 / Swift 5.10 / iPhoneOS 17.5 SDK。

关键接口点（上游 main）：
- `LiveContainer/LCBootstrap.m`：`LCAddOnsEnabled`（默认 true）且 `Documents/Tweaks/UIAddOns` 非空 →
  设 `LCTweakFolder=UIAddOns` → `dlopen TweakLoader.dylib` → 加载 `Tweaks/global` + `Tweaks/UIAddOns` 进宿主进程。
- `LiveContainerSwiftUI/Models/LCAddOn.swift` + `Views/Settings/LCAddOnsView.swift`：外部插件列表 = `UIAddOns` 里的 `.dylib`/`.framework`，`identifier = "external." + 文件名`。
- `LiveContainerSwiftUI/Utilities/LCUITweakHelper.h`：`registerSettingsPage:`（block 返回 UIViewController，identifier 用 `dladdr` 取目录名 `UIAddOns`）。

---

## 7. 真机验证记录（2026-12-29，iPhone-79 / iOS 17.0.2 / Dopamine / LC 3.8.18-Release main/527ea7e）

设备原装 fork 3.8.14（无 AddOn），用 upstream nightly 3.8.18 覆盖安装（`appinst`，bundle id 不变；数据容器内容保留，
容器 UUID 由 `1825E971…` 变为 `5CF1AB3F…`）。新构建的 app-group id 为 `group.com.SideStore.SideStore`（旧 `Unknown.plist` 不再读取）。

实测通过：

- [x] 两个 dylib 被 TweakLoader 加载：`Loaded tweak LCRemoteGuest.dylib` / `Loaded tweak LCRemoteAddOn.dylib`
- [x] 设置 → 插件管理 → 外部插件出现 `LCRemoteAddOn.dylib`；点进去是 Remote Control 设置页（SwiftUI 正常渲染、可操作）
- [x] 设置页打开 Enable HTTP server → `Running on :8848`；重启 LC 后自动恢复监听（enabled 持久化）
- [x] `/api/v1/health`（免鉴权）、无 token → 401、`/config` `/apps` `/apps/{id}` `/logs` `/self` `/tweaks` `/windows` `/screenshot` 正常
- [x] `POST /api/v1/apps/open {"bundleId":"com.hz.lcxhsbridge.console"}` → `guestReady:true`，窗口出现在 `/api/v1/windows`
- [x] guest sidecar（`Tweaks/global/LCRemoteGuest.dylib` 在 LiveProcess 进程启动）：`/api/v1/guest/info`、
  `/api/v1/guest/ui/tree`（96–97 个元素）、`/api/v1/guest/screenshot`（600×900 JPEG）正常
- [x] guest stdout/stderr 重定向到 `…/LiveContainer/RemoteControl/guest-logs/<container>_<pid>.log`，`/api/v1/logs/guest` 可列/可增量读
- [x] `POST /api/v1/windows/{id}/scale|maximize|close` 生效，close 后 guest pid 退出、windows 清空
- [x] tweak 管理：新建文件夹、上传 `.dylib`、列表、PATCH 启/停用（改名 `.disabled`）、DELETE、删目录
- [x] `POST /api/v1/apps?replace=0`：两份同 bundleId 共存（`com.hz.lcremote.selftest.app` 与 `…_820235297.app`），列表 count 4；
  detail/open 命中缓存里的那份并只给它建容器；两次 DELETE 分别删掉两份（含容器）。局限：bundleId 无法指定副本
- [x] `.zip` / `.framework` tweak 上传（修 bug 后）：`.zip`(dylib) → `LCZipTweak.dylib` isTweak=true；
  `.zip`(framework) → `LCZipFW.framework` isFramework=true；zip 体 + `?filename=LCZipFW.framework` 也 OK；framework 可 PATCH 启停
- [x] `POST /api/v1/tweaks/sign`（含 `force=1&folder=global`）：无证书 → `signed:false, changedCount:0, error:"no certificate configured…"`（no-op，与 LC 一致）
- [x] `POST /api/v1/apps`（multipart 上传自建 6 KB 测试 IPA）→ 201；`PATCH` classicMode/isJITNeeded/isLocked/tweakFolder 写入并回读一致
- [x] 新装 app `POST /api/v1/apps/open` → `guestReady:true`，`guest/screenshot` 显示 "LCRemote SelfTest"；首次启动自动建容器；close 后 `isAppRunning:false`
- [x] `DELETE /api/v1/apps/{id}?keepData=0` 删 bundle+容器；`keepData=1` 只删 bundle 保留容器
- [x] `POST /api/v1/apps/from-url` → 202 job → 轮询到 `status:"done"`（首次需在系统弹窗点“允许”本地网络权限，否则 URLSession 挂起）
- [x] `/api/v1/keepalive` off / audio / screenAwake / audioAndScreen 的 `audioPlaying` / `idleTimerDisabled` 与模式一致；非法 mode → 400
- [x] host `/api/v1/ui/*`：`/ui/tree`、`/ui/tab {"name":"设置"}`、`/ui/activate`、`/ui/tap`（点 Port 输入框获焦）、`/ui/text`、`/ui/taps`；
  用 `activate Apply` 把端口 8848→8849→8848 实测服务在 8849 重启、8848 关闭再恢复
- [ ] 未测：`tweaks/sign` 在**已导入证书**设备上的实际出签名路径（本机无证书）

---

## 8. 来源与许可

- 上游：[LiveContainer/LiveContainer](https://github.com/LiveContainer/LiveContainer)（AGPL-3.0）
- remote-control 原实现：[congyong/LiveContainer `remote-control`](https://github.com/congyong/LiveContainer/tree/remote-control) / 上游 [PR #1746](https://github.com/LiveContainer/LiveContainer/pull/1746)（已关闭未合并）
- 本仓库 `LCRemoteAddOn/` 为基于前两者的 Add-On 改造，沿用 AGPL-3.0。
