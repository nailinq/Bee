# CLAUDE.md

Bee 是一个 macOS 窗口切换器（类似 Windows Alt+Tab），特色是用字母角标定位窗口，并能在面板中直接关闭 / 退出窗口。
**功能清单与交互规格见 `docs/FEATURES.md`**，实现前先读它，完成功能后更新其中的勾选状态。

用户是 macOS 开发新手：解释时说明「为什么」，涉及系统权限、签名、Xcode 设置的操作要给出具体步骤，用中文交流。

## 构建与运行

```sh
xcodebuild -scheme Bee -configuration Debug build          # 构建
xcodebuild -scheme Bee -configuration Debug test           # 测试（需先添加测试 target）
```

日常调试在 Xcode 中 ⌘R 运行。

## 项目结构

- `Bee.xcodeproj/project.xcproj`：Xcode 27 的新版文本格式项目文件。`Bee/` 是**文件夹引用**，在 `Bee/` 下新建的 `.swift` 文件会自动加入 target，**无需修改项目文件**。
- 环境：Xcode 27.2，部署目标 macOS 27.2，Swift 5 语言模式，`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`（未标注的代码默认在主线程 actor 上）。
- Bundle ID：`com.mulpet.Bee`
- 不显示 Dock 图标：构建设置 `INFOPLIST_KEY_LSUIElement = YES`（Info.plist 的 `LSUIElement`），启动前生效，不需要代码。
- Bee 自己的普通窗口（设置、权限引导）一律用 `WindowPresenter.present` 显示：处理协作式激活被拒、窗口被压在后面的问题，打开期间临时显示 Dock 图标。
- 日志用 `os.Logger`（subsystem `com.mulpet.Bee`），查看：`log stream --predicate 'subsystem == "com.mulpet.Bee"'`

计划的代码分层（在 `Bee/` 下按目录组织）：

| 目录 | 职责 |
|---|---|
| `App/` | 入口、菜单栏、权限引导、设置存储 |
| `Windows/` | 窗口枚举、MRU、增量更新、缩略图缓存 |
| `Input/` | 全局快捷键（CGEventTap）、按键状态机（切换模式 / Stick 模式 / 动作前缀 / 双字母） |
| `Hints/` | 角标分配器（纯逻辑，重点单测） |
| `Actions/` | 关闭 / 退出 / 最小化等窗口操作 |
| `UI/` | 面板（NSPanel + SwiftUI）、液态玻璃、设置界面 |

纯逻辑（角标分配、状态机、搜索匹配）不要依赖系统 API，便于单元测试。
目前还没有测试 target（添加需要在 Xcode 里操作）。在那之前，纯逻辑文件可以和一个临时的 `main.swift` 一起用 `swiftc` 在 scratchpad 里编译运行来验证。

我（Claude）用命令行构建出来的 Bee 没有辅助功能权限（权限授给的是用户在 Xcode 里运行的那份），所以涉及窗口和按键的行为只能请用户实际测试。

## 必须知道的 macOS 约束

- **App Sandbox 必须保持关闭**（`ENABLE_APP_SANDBOX = NO`，不要重新打开）。沙盒内无法用辅助功能 API 控制其他应用的窗口，也无法全局监听键盘。因此不能上架 App Store，以开发者签名 + 公证方式分发。
- **权限**：辅助功能（AX API、CGEventTap）和屏幕录制（缩略图）。检查用 `AXIsProcessTrusted()` / `CGPreflightScreenCaptureAccess()`。
- **权限与签名绑定**：签名变化后系统会认为是新应用，权限失效且设置里的开关看起来仍是打开的。调试中出现「明明授权了却不生效」时执行：
  `tccutil reset Accessibility com.mulpet.Bee` 和 `tccutil reset ScreenCapture com.mulpet.Bee`，然后重新授权。
- **CGEventTap 回调必须极快**：超时会被系统禁用（收到 `tapDisabledByTimeout`），需要在回调里重新 `CGEvent.tapEnable`。回调里不要做 AX 调用或任何 I/O。
- **AX 调用是同步跨进程的**，目标应用卡住时会阻塞。不要在主线程批量调用；放到后台（`nonisolated` / 独立 actor），并用 `AXUIElementSetMessagingTimeout` 设置超时。
- **按键用 `keyCode` 识别**，不要用 `characters`（按住 ⌥ 时字符会变）。
- 截图使用 ScreenCaptureKit，`CGWindowListCreateImage` 已废弃。
- 窗口 ID 与 AX 窗口对象的对应关系需要私有函数 `_AXUIElementGetWindow`；跨 Space 操作需要私有 CGS/SkyLight API。私有 API 全部集中在 `Bee/Windows/PrivateAPI.swift`，注明用途，并且每处都要有公开 API 的退路。SkyLight 函数用 dlsym 运行时加载，不在项目里链接私有框架。
- **其他桌面（含全屏）的窗口**：AX 的 kAXWindows 只返回当前桌面的窗口，其他桌面的由 `Spaces`（PrivateAPI.swift）补齐——CGS 列窗口 + 暴力构造 AX 对象。暴力查找较慢，`WindowStore` 用 `EnumerationCache` 缓存已找到的对象和找不到的窗口，不要绕过缓存。
- **切换到某个窗口必须用 SkyLight**（`SkyLight.focus`）：公开 API 只能激活整个应用，会把同一应用的其他窗口一起提到前面。开源项目 AltTab 是很好的参考。

## 关键设计约定（不要违反）

- **角标稳定性**：面板打开期间已分配的角标绝不改变；动作执行后只删除项，不重排。
- 动作键 `p w q f m h` 永远不作为角标，两种模式角标一致。`w q f m h` = 关闭窗口 / 退出应用 / 全屏 / 最小化 / 隐藏。
- `p` 的功能**待用户决定**，在此之前不要实现，但它仍保留为动作键（不分配为角标）。
- 一个字母要么是单字母角标，要么是双字母前缀，不能两者兼任。
- Stick 模式中跳转到窗口后退出 Stick 模式；执行动作后面板保持（例外：`f` 全屏会切换桌面，执行后退出 Stick 并切到该窗口）。
- 设置项集中在 `Preferences`（UserDefaults）；Switcher 每次打开面板时读取，不直接读设置的模块（如按键监听）由 `AppState.applyPreferences()` 同步。
- 液态玻璃：SwiftUI 用 `.glassEffect()`，AppKit 用 `NSGlassEffectView`。



## 修改约束
- 等用户说开始再动手
- 单人开发，直接提交到main