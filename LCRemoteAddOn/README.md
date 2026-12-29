# LCRemoteAddOn — remote-control HTTP API as LiveContainer Add-On plugins

把 congyong/LiveContainer `remote-control` 分支的 8848 HTTP API 改造成 LiveContainer 正式插件（Add-On,
`Tweaks/UIAddOns/*.dylib`）形态：不用改 LiveContainer IPA，升级上游后仍可直接用官方构建 + 插件。

由两个 dylib 组成：

| 产物 | 放到 LC 容器的 | 作用 |
|---|---|---|
| `LCRemoteAddOn.dylib` | `Documents/Tweaks/UIAddOns/` | **宿主插件**：HTTP 服务器 (8848)、Bearer 鉴权、app 管理、窗口/截图/UI 自动化、tweak 列表、keep-alive、设置页 |
| `LCRemoteGuest.dylib` | `Documents/Tweaks/global/`（或单个 app 的 tweak 文件夹） | **客侧插件**：在 LiveProcess 里启动 127.0.0.1:8850 sidecar（guest UI 树/点击/截图/OCR），并把 guest 的 stdout/stderr 重定向到 `guest-logs/` |

## 前置条件

- LiveContainer 构建必须带 **Add-On 支持**（`LCUITweakHelper` / `LCAddOn`，上游 main 自 2026-12-26 `8bfc6d20` 起，
  即 nightly 20261227 及以后；`remote-control` 分支已合入这段 main）。
  稳定版 3.8.0 / fork 的旧 main (3.8.14) **没有** AddOn 机制。
- Dopamine / 越狱设备可直接加载 ad-hoc 签名 dylib；非越狱 JIT-Less 需用 LC 的 Tweaks 页给 dylib 重签。
- 生成的 dylib 是 arm64，最低 iOS 15（宿主），与 LC 要求一致。

## 安装

1. 把 `LCRemoteAddOn.dylib` 放进 LC 数据容器的 `Documents/Tweaks/UIAddOns/`
   （设置 → 插件管理 页面底部原文：`Move trusted .dylib files or .framework bundles directly into Tweaks/UIAddOns`）。
2. 把 `LCRemoteGuest.dylib` 放进 `Documents/Tweaks/global/`（全局模块文件夹，所有 guest 都会加载；
   它在宿主进程会自己跳过，不会重复起 8848）。
3. 完全退出并重开 LiveContainer。设置 → 插件管理 → 外部插件 里应出现 `LCRemoteAddOn.dylib`，
   点进去就是 Remote Control 设置页；或在 API 里 PUT/POST 用。
4. 配置与原来完全一致：同一个 app-group defaults 的 `LCRemoteEnabled` / `LCRemotePort`(8848) / `LCRemoteToken`
   / `LCRemoteKeepAlive`。之前在这台设备上开过 fork 版 Remote Control 的话，开关和 token 会直接沿用。
   默认 `LCRemoteEnabled=false`（与原版一样 opt-in 关闭）。
5. MCP 桥 `tools/mcp/lc_mcp.py`（remote-control 分支内）不用改，仍是 `LC_REMOTE_URL=http://<ip>:8848` + token。

## 与 fork 内置版的行为差异（Add-On 形态的限制）

原实现编译在 `LiveContainerSwiftUI` 模块内，能直接用 internal Swift 类型（`DataManager`、`LCAppModel`、
`LCPath`、`LCContainer`、`LCUtils` 的 Swift extension）。dylib 链接不到这些符号（已用 `nm -gU` 核对
`rc-latest` IPA：`DataManager` / `LCAppModel` 零导出），所以做了以下改写（见 `Host/Sources/LCRemoteSupport.swift`）：

- **App 列表**：每次 API 调用重新扫描 `Documents/Applications` + app-group 共享 Applications（用导出的
  `LCAppInfo`）。安装/卸载在 API 里立即生效；**LiveContainer 自己的界面列表要重启 LC 才刷新**
  （Add-On 写不进宿主的 `DataManager.model.apps`）。
- **启动 app**：`POST /api/v1/apps/{id}/launch`、`/apps/open` 支持 multitask（`LCUtils.launchMultitaskGuestApp`）
  和普通模式（`LCSharedUtils.launchToGuestAppWithClassicMode:`）；不含原版 `runApp` 的 UI 专属逻辑
  （把已有 multitask 窗口提到前台、共享 app 转给另一个 LC scheme、`isJITNeeded` app 的 JIT 启动流程）。
- **Tweak 重签**：`LCUtils.signTweaks` 是 Swift-only 导出符号，dylib 没法直接调。
  `POST /api/v1/tweaks/sign` 保留路由但返回 `signed:false` + 说明；`Import Tweak` 不再自动重签，
  也不做 `LCParseMachO` 的 rpath 补丁（在 LC → Tweaks 页签名/导入仍带这两步）。
- **卸载** `keepData=false` 只删数据容器目录，不再删 Keychain 条目（`LCUtils.removeAppKeychain` 同因不可用）。
- **guest 日志文件名**用 `guestAppInfo` 的 `relativeBundlePath`（拿不到 `selected`），目录与格式不变：
  `<appGroup>/LiveContainer/RemoteControl/guest-logs/<safe>_<pid>.log`。
- **guest sidecar**：`LCGuestSidecar.m` 原样编译进 `LCRemoteGuest.dylib`，由 dylib 构造函数在 LiveProcess 进程里调
  `LCGuestSidecarStart()`（原版是在 `LiveProcess/main.m` 里调用）；监听 127.0.0.1:8850 与 host 代理协议完全不变。

## 源码结构

```
LCRemoteAddOn/
  Host/
    LCRemoteAddOn-Bridging.h     # 宿主导出符号的最小 ObjC 声明 (LCAppInfo/LCUtils/LCSharedUtils/LCUITweakHelper/窗口类/extract)
    LCRemoteAddOnMain.m          # __attribute__((constructor))：仅宿主进程 → 主队列调 LCRemoteAddOnEntry.start()
    Sources/                     # 从 LiveContainerSwiftUI/RemoteControl 拷来的 Swift 实现（已做上述改写）
      LCRemoteSupport.swift      # 新增：路径/组 defaults/App 扫描/容器解析/启动器/@objc 入口
      ...
  Guest/
    LCGuestSidecar.m             # 原样拷贝自 LiveProcess（1056 行 ObjC）
    LCRemoteGuestMain.m          # constructor：仅 guest 进程 → stdout/stderr 重定向 + LCGuestSidecarStart()
  build.sh                       # 本机 Xcode 构建（不依赖 Xcode 工程 target）
```

关键接口点（上游 main）：
- `LiveContainer/LCBootstrap.m`：`LCAddOnsEnabled`(默认 true) 且 `Documents/Tweaks/UIAddOns` 非空 →
  设 `LCTweakFolder=UIAddOns` → `dlopen TweakLoader.dylib` → 加载 `Tweaks/global` + `Tweaks/UIAddOns` 进宿主进程。
- `LiveContainerSwiftUI/Models/LCAddOn.swift` + `Views/Settings/LCAddOnsView.swift`：外部插件列表 = `UIAddOns` 里的
  `.dylib`/`.framework`；`identifier = "external." + 文件名`。
- `LiveContainerSwiftUI/Utilities/LCUITweakHelper.h`：`registerSettingsPage:`（block 返回 UIViewController，
  identifier 用 `dladdr` 取 dylib 所在目录名 `UIAddOns` → 与 LCAddOn 对上）、`registerTabBarItem:`、`registerURLHandlerForHost:`。

## 构建

```bash
./build.sh
# 产物: dist/LCRemoteAddOn.dylib  dist/LCRemoteGuest.dylib  (arm64, ad-hoc signed)
```

本机验证环境：Xcode 15.4 / Swift 5.10 / iPhoneOS 17.5 SDK → 两个 dylib 编译、链接、`codesign --verify --strict` 通过。

## 验证状态

- [x] 本机编译链接通过；undefined 符号仅引用宿主已导出的类/函数
  （`LCAppInfo` `LCUtils` `LCSharedUtils` `LCUITweakHelper` `AppSceneViewController` `DecoratedAppSceneViewController` `extract` 等）。
- [ ] 真机加载 / 8848 / 8850 端到端测试：**未做**（写这份时 10.0.0.33:22 不可达）。
  Add-On 路线需要装带 AddOn 的 LC（nightly 20261227+），这台设备当前是 fork 3.8.14 自编译版。
