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
- **Tweak zip / framework 上传（修正原分支 bug）**：原分支 `importTweak` 解压 `.zip` 后把内部的 `.dylib`/`.framework`
  移动成了 `上传名.zip`（如 `Foo.zip`），`list()` 因此识别不了（isTweak/isFramework 均为 false）。本插件改为按 zip
  内的真实名字落盘（`Foo.dylib` / `Bar.framework`）；也支持 `filename=Bar.framework` 的 zip 体上传（`?filename=` 覆盖）。
  实测 `.zip`(dylib) → `LCZipTweak.dylib` isTweak=true；`.zip`(framework) → `LCZipFW.framework` isFramework=true，可正常改名启停。
- **Tweak 重签**：已实现。`POST /api/v1/tweaks/sign` 复刻 `LCUtils.signTweaks` 的流程：遍历目录里的
  `.dylib`/`.framework`，`force=false` 时先用 `LCRemoteCheckCodeSignature`（`Host/LCRemoteSignSupport.m`，
  `fcntl F_ADDFILESIGS_RETURN/F_CHECK_LV`，同 `LCMachOUtils.checkCodeSignature`）跳过已有效签名的文件，
  并先对候选调用 `LCPatchAppBundleFixupARM64eSlice`（LiveContainerShared.framework 导出，`signTweaks` 同款 arm64e 预处理），
  再交给导出的 `SecuritySigner.signWithFileURLs:key:pass:completionHandler:`（key=`LCUtils.certificateData`，
  pass=`LCSharedUtils.certificatePassword`），最后报告 before/after cdhash。与 UI 右上角 sign 按钮唯一的语义差别：
  按钮固定 `force:true`，本接口 `force` 默认 false（已有效签名跳过），传 `?force=1` 即完全等价。未配置证书时与 LC 自身行为一致：no-op，
  返回 `signed:false, changedCount:0, error:"no certificate configured..."`。`Import Tweak` 仍不自动重签、
  也不做 `LCParseMachO` 的 rpath 补丁（在 LC → Tweaks 页签名/导入仍带这两步）。
- **卸载** `keepData=false` 只删数据容器目录，不再删 Keychain 条目（`LCUtils.removeAppKeychain` 同因不可用）。
- **guest 日志文件名**用 `guestAppInfo` 的 `relativeBundlePath`（拿不到 `selected`），目录与格式不变：
  `<appGroup>/LiveContainer/RemoteControl/guest-logs/<safe>_<pid>.log`。
- **guest sidecar**：`LCGuestSidecar.m` 基本原样编译进 `LCRemoteGuest.dylib`，由 dylib 构造函数在 LiveProcess 进程里调
  `LCGuestSidecarStart()`（原版是在 `LiveProcess/main.m` 里调用）；监听 127.0.0.1:8850 与 host 代理协议不变。
  **实测发现**：在 guest 进程里 `containerURLForSecurityApplicationGroupIdentifier:` 被 LiveContainer hook 到了
  假 AppGroup 目录（`…/LiveContainer/Data/AppGroup/<gid>`），拿不到真实 app group。因此 guest 里读写
  `guest-sidecar-token` 与写 `guest-logs/<app>_<pid>.log` 改用 LiveContainer 传给 guest 的真实路径
  `NSUserDefaults.lcAppGroupPath`（`LCGuestSidecar.m` 的 `LCGroupURL()` 与 `LCRemoteGuestMain.m` 的
  `LCRemoteGroupURL()` 都已改）。日志文件名用 `guestAppInfo[@"relativeBundlePath"] ?: guestAppInfo[@"LCDataUUID"]`。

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

## 验证状态（真机 iPhone-79 / iOS 17.0.2 / Dopamine，2026-12-29）

网关注释：设备原装的是 fork 3.8.14（无 AddOn），已用 upstream nightly **3.8.18-Release (main/527ea7e)** 覆盖安装
（`appinst`，bundle id 不变；数据容器内容保留，容器 UUID 由 `1825E971…` 变为 `5CF1AB3F…`）。
新构建下 `LCSharedUtils.appGroupID()` = `group.com.SideStore.SideStore`，旧的 `Library/Preferences/Unknown.plist`
（旧 LCRemoteToken/LCRemoteEnabled）不再被读取，插件会在新 suite 从默认值开始（enabled=false，首次打开设置页生成新 token）。

实测通过：

- [x] 两个 dylib 被 TweakLoader 加载：`Loaded tweak LCRemoteGuest.dylib` / `Loaded tweak LCRemoteAddOn.dylib`
- [x] 设置 → 插件管理 → 外部插件 出现 `LCRemoteAddOn.dylib`；点进去是 Remote Control 设置页（SwiftUI 页面正常渲染、可操作）
- [x] 设置页打开 “Enable HTTP server” → Status 变 `Running on :8848`；重启 LiveContainer 后自动恢复监听（enabled 持久化）
- [x] `GET /api/v1/health`（无鉴权）、`401`（无 token）、`/config` `/apps` `/apps/{id}` `/logs` `/self` `/tweaks` `/windows` `/screenshot` 正常
- [x] `POST /api/v1/apps/open {"bundleId":"com.hz.lcxhsbridge.console"}` → `guestReady:true`，窗口出现在 `/api/v1/windows`
- [x] guest sidecar（由 global tweak 里的 `LCRemoteGuest.dylib` 在 LiveProcess 进程启动）：`/api/v1/guest/info`、
  `/api/v1/guest/ui/tree`（96-97 个元素）、`/api/v1/guest/screenshot`（600x900 JPEG）正常
- [x] guest stdout/stderr 重定向到 `…/LiveContainer/RemoteControl/guest-logs/<container>_<pid>.log`，`/api/v1/logs/guest` 可列/可增量读
- [x] `POST /api/v1/windows/{id}/scale|maximize|close` 生效，close 后 guest pid 退出、windows 清空
- [x] tweak 管理：新建文件夹 `POST /api/v1/tweakfolders`、`POST /api/v1/tweaks` 上传 dylib、列表、PATCH 启/停用（改名 `.disabled`）、DELETE、删目录
- [x] `POST /api/v1/apps?replace=0` 同 bundleId 并存：连续两次上传测试 IPA → `com.hz.lcremote.selftest.app` 与
  `com.hz.lcremote.selftest_820235297.app` 两份，`/api/v1/apps` count 4（列出 2 份同 bundleId，containers 均空）；
  `GET /api/v1/apps/{id}` / `POST /api/v1/apps/open` 按 bundleId 命中的是扫描缓存里的那份（本次 `.app` 主名）→ 启动成功 pid 2432，
  只给该份建容器 `D22F2FEC…`；`DELETE` 一次删掉它（含容器），再 `DELETE` 一次删掉时间戳那份；两次后 apps 回到 2。
  局限：API 以 bundleId 定位时**无法指定哪一份副本**（与 scan/缓存顺序有关；原版 `.first` 也是同样不确定）。
- [x] `.zip` / `.framework` 形式 tweak 上传：修 bug 后（见上）`.zip`(dylib) → `LCZipTweak.dylib` isTweak=true；
  `.zip`(framework) → `LCZipFW.framework` isFramework=true；zip 体 + `?filename=LCZipFW.framework` 也识别为 framework；
  framework 的 PATCH 启停（`.disabled` 改名）正常；测试目录已清理
- [x] `POST /api/v1/tweaks/sign`（含 `force=1&folder=global`）：无证书 → `signed:false, changedCount:0, error:"no certificate configured..."`（no-op，与 LC 一致）
- [x] `POST /api/v1/apps`（multipart 上传自建 6 KB 测试 IPA `com.hz.lcremote.selftest`）→ 201；`/api/v1/apps` 3 个；
  `GET /api/v1/apps/{id}` 正常；`PATCH` classicMode/isJITNeeded/isLocked/tweakFolder 写入并回读一致，再改回
- [x] `POST /api/v1/apps/open` 测试 app → `guestReady:true`，`/api/v1/guest/info` 返回该 bundleId，`/api/v1/guest/screenshot` 显示 "LCRemote SelfTest"；
  detail `isAppRunning:true`、首次启动自动建容器（`dataUUID` 出现）、close 后 `isAppRunning:false`
- [x] `DELETE /api/v1/apps/{id}?keepData=0` → 返回 removedDataFolders 并删除 bundle 与容器目录；`keepData=1` → 只删 bundle、容器保留（用后手动清理）
- [x] `POST /api/v1/apps/from-url` → 202 job，`/api/v1/jobs/{id}` 轮询到 `status:"done"`（需先在弹窗点“允许”本地网络权限，否则 URLSession 等待挂起）
- [x] `/api/v1/keepalive` 四种模式 off / audio / screenAwake / audioAndScreen：`audioPlaying` / `idleTimerDisabled` 与模式一致；非法 mode → 400
- [x] host `/api/v1/ui/*`：`/ui/tree`；`/ui/tab {"name":"设置"}`；`/ui/activate`（label 插件管理 → LCRemoteAddOn.dylib → Remote Control 页）；
  `/ui/tap` 点 Port 输入框获焦（SwiftUI Form 里的按钮是 CGDrawingView，坐标 tap 不命中，需用 activate——与原实现一致）；
  `/ui/text` 追加文本；把端口 8848→8849→8848 并实测服务器在原端口重启；`/ui/taps` 两步序列（tap App tab + activate 设置 tab）均 `changed:true`
- [ ] 未测：`/api/v1/tweaks/sign` 在**已导入证书**设备上的实际重签路径（本机无证书）；`/api/v1/apps` 用 `replace=0` 并存同 bundleId 多份；`.zip`/`.framework` 形式的 tweak 上传
