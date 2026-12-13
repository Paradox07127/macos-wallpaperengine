# 架构说明

[English](../en/architecture.md) · **简体中文**

Loomscreen 是本地 macOS 应用：SwiftUI 提供设置与资源库界面，AppKit 管理桌面窗口，
AVFoundation、WKWebView、Metal 分别承载三类壁纸运行路径。没有应用服务端；
可选网络客户端用于创意工坊、天气、封面/歌词和更新。

## Target 与包

| 组件 | 职责 |
|---|---|
| `LiveWallpaper` / `LiveWallpaperLite` | Pro 与 Lite 应用 target；启动、UI、会话、策略、持久化适配和平台服务 |
| `LoomscreenAppStore` | Mac App Store 应用 target（`com.loomscreen.appstore`）；以 `LITE_BUILD` 和 `MAS_BUILD` 编译 Lite 源码，不内嵌任何 XPC 服务、扩展或 Sparkle |
| `Packages/LiveWallpaperCore` | 共享 schema、能力目录、播放状态机、持久化工具和 SwiftUI 设计系统 |
| `Packages/LiveWallpaperProWPE` | WPE 包、场景、模型解析与类型化 schema；依赖 Core |
| `WallpaperMaintenance` | Pro 与 Lite 都内嵌的非沙盒 XPC 服务（`WallpaperMaintenance.xpc`）；替系统壁纸扩展运行 `lsregister` 并重启 WallpaperAgent |
| `SteamConnector` | Pro 的 XPC 服务；在宿主沙盒外负责 SteamCMD 查找、验证、登录和库操作 |
| `SystemWallpaperProvider` | macOS 壁纸扩展；独立于应用播放已发布的视频与 Pro 实时场景 |

Core 同时包含共享 UI 和数据/运行时契约，不是纯领域模型包。WPE Metal 渲染器位于
应用 target 的 `Runtime/Metal`，不在 ProWPE 包中。当前没有独立的 SharedUI 或 VideoWeb 包。

Lite 应用源码以 `LITE_BUILD` 编译，且不链接 ProWPE product。Xcode 应用编译条件不会
传入 Swift 包。`ProductCapabilities` 与 `FeatureCatalog` 提供运行时能力集合，
应用在启动时为 Pro 加入 Workshop 能力；未注入目录时不授予功能，不默认当作 Pro。

## 应用与会话所有权

```mermaid
flowchart TD
    App[AppDelegate / 启动计划] --> SM[ScreenManager]
    SM --> Policy[播放意图 + 系统策略]
    SM --> Coordination[播放 / 自动化 / 持久化协调器]
    Coordination --> Sessions[逐屏壁纸会话]
    Sessions --> Video[AVFoundation 视频]
    Sessions --> Web[WKWebView 网页]
    Sessions --> Scene[逐屏 render actor / Metal]
    SM --> Overlay[监控 / 音乐 / 粒子窗口 owner]
    App --> Workshop[Workshop 服务与配置]
    Workshop --> XPC[SteamConnector XPC / SteamCMD]
    App --> Export[WallpaperExportService]
    Export --> Provider[SystemWallpaperProvider]
```

- `LiveWallpaper/App/LiveWallpaperApp.swift` 装配应用级服务，承载管理窗口与浮动导览，协调启动和退出。
- `LiveWallpaper/App/ScreenManager.swift` 及扩展管理显示器身份、配置、策略与运行时协调；播放切换、自动化和持久化交给专用 coordinator。
- `LiveWallpaper/Runtime/Session/` 管理视频、HTML、场景的准备、激活、暂停、休眠和销毁。
- 用户意图由每屏 `WallpaperPlaybackStateMachine` 保存。策略暂停不改写播放/暂停选择；切换与配置 generation 拒绝过时的异步结果。
- 监控、音乐与粒子各有窗口 owner 和逐屏设置，共用显示器不意味着共用壁纸解码器。

## 管理工作台

`SettingsWindowHost` 固定承载 `EditDeskRoot`，旧 UI 开关已经退役。
`EditDeskRouter` 持有页面/显示器导航；根视图持有窗口级壁纸库筛选、创意工坊浏览状态、
引导、提示与撤销历史。

`HomePage` 经 `EditDeskStageModel` 连接 SwiftUI 控件与 AppKit/CALayer 舞台。
全景、壁纸架与展开的壁纸库共用舞台 progress 模型，显示器详情由 `DisplayDetailHost` 协调。
壁纸应用走 `ApplyRouter`，带逐屏取消与明确的成功/失败结果。
封面使用截帧或缓存，不再启动第二个实时壁纸会话。

`OverlayEditorSession` 把统一的小组件/音乐/时钟画布连接到产品 setter，
编辑器合并展示不合并运行时窗口 owner。设置由同一管理窗口内的齿轮按钮打开，顶部为搜索框，侧栏分组；系统壁纸是设置中的一页，不是顶层页面。
欢迎导览与当前页指引都是覆盖层，不是独立引导窗口。用户流程见[工作台指南](workspace.md)。

## 应用命令与文件目录

`Application/Configuration/DisplayConfigurationController.swift` 是显示器配置的统一产品提交入口。
界面和播放路径把手动修改的计划保留、场景编辑失效、书签名称预热、存储变更及通知交给它处理。
`WallpaperConfigurationStore` 仍负责配置读取和 revision；新入口没有再加一份缓存。

`Application/Workshop/` 放下载、文件夹导入和共享库变更协调器；
`Infrastructure/Workshop/` 保留 HTTP、缓存、SteamCMD/XPC 和资源服务。
这些只是现有 app target 内的目录，没有新增包；Pro 专属源码保留 `LITE_BUILD` 边界。

`ScreenManager` 的扩展按调用边界分文件：`+Wallpaper` 放内容选择命令，
`+AmbientActivation` 准备 HTML/scene session，`+AmbientTransaction` 提交准备好的替换。
`+Overlays` 管桌面覆盖层配置和显隐，`+SourceAccess` 把刷新的资源授权同步到配置、历史、收藏与方案。
它们仍属于同一个应用生命周期 owner；这次拆分不增加运行时状态。

## WPE 渲染管线

```mermaid
flowchart LR
    Input[项目 / 包 / 资源] --> Parser[ProWPE 解析器与类型化文档]
    Parser --> Driver[WPEParitySceneDriver]
    Driver --> Plan[WPEParityFramePlan]
    Plan --> Renderer[WPEParityFrameRenderer]
    Renderer --> Executor[WPEParityGraphExecutor]
    Compiler[WPERenderGraphCompiler] --> Executor
    Executor --> Present[WPEMetalPresenter / Metal surface]
```

应用在文件授权范围内解析主项目、依赖和引擎资源根。`Runtime/Metal/Parity/` 负责场景准备、
shader 绑定、资源加载与逐帧执行；ProWPE 提供场景、脚本、文字、粒子、HLSL 和渲染图契约。
主应用的 `wpe-shaderc` helper 使用 DXC 与 Metal Shader Converter 生成带缓存身份的 shader 产物。
逐帧路径综合脚本状态、音频、指针、动态纹理、文字与粒子，再执行已编译的 pass。

这是唯一的 WPE 场景渲染器。旧渲染器、选择开关和旧回退模式已退役。替换加载失败时，
可用的上一张壁纸会保留，并明确报告失败，不再构造旧后端。呈现、MetalFX、捕获、音视频
解码与资源授权基础设施继续共用。

`Runtime/Metal/RenderThread/WPEDisplayRenderActor.swift` 在串行隔离域内持有 renderer，
支持独立渲染线程 executor 或主 executor。配置命令通过 FIFO stream 传递，
frame readiness 与 generation 保护加载、重载和销毁边界。
逐帧输入、准备好的场景数据、资源绑定与纹理/target cache 属于这条管线及其共享呈现基础设施。

兼容性测试与本地 Metal trace 验证具体路径，不证明完整 Windows parity。
修改 shader、混合、粒子和 attachment 语义需要参考实现/Windows 证据，不能只从当前
渲染器的注释反推 WPE 行为。随机效果与字体呈现不以像素完全相同为验收标准。

## 持久化与后台工作

配置使用 JSON、UserDefaults 与 security-scoped bookmark。Core 提供模型和序列化工具，
应用适配层连接设置、书签、方案和运行时变更。`.lwconfig` 保存设置与引用，
不打包可移植的壁纸媒体或密钥。

存储 inventory 在 MainActor 解析根目录并持有 scope，然后由 `WPEStorageInventoryScanner`
扫描。扫描检查取消和每根工作预算；设置 UI 只接收最新 generation。
这条离开 UI actor 的扫描边界已经实现。

Monitor 数据源发布快照并使用共享历史。视图区分缺测和零值，网络/磁盘累计仍为估算。
Now Playing 元数据、封面与播放位置工作跟随数据源需求和曲目身份。
预览使用已有快照/缓存，不创建第二份壁纸会话。

## 外部执行与密钥

主应用保持沙盒。Pro 已通过非沙盒 SteamConnector XPC 执行 SteamCMD；helper 的回执
不等于文件授权。导入前应用按请求项目 ID 在授权 Steam 库中定位，再复验目录。
应用内仓库修改协调下载与删除，但无法锁住独立运行的 Steam 客户端。

新 Steam API key 保存到登录钥匙串，旧安装仍保留文件迁移路径。应用内登录经 XPC
把凭据交给 SteamCMD 终端输入；Loomscreen 不保存密码/Guard code，不把它们放入命令参数
或日志。缓存登录状态由 SteamCMD 管理。登录和账号快照使用各账号私有配置目录上的协作锁；
最多三个下载在隔离的 worker 配置中并行运行，发布时串行合并共享内容及该项目的清单记录。
你在终端里自己启动的 SteamCMD（包括诊断里给出的登录命令）不会等账号锁，因此受支持的
登录方式是应用内登录表单。

HTML 的本地文件与远程/网络策略各有边界。诊断在本地生成并脱敏，启用在线功能仍会产生
网络请求。详见[安全策略](SECURITY.md)。

## 系统壁纸 provider

macOS 26+ 上，`WallpaperExportService` 复制支持的视频文件并发布 manifest，供
`SystemWallpaperProvider` 读取。扩展独立于应用渲染、发布 heartbeat，并检查兼容性。
活动壁纸由 macOS 选择，应用资源库状态不能代表所有系统侧状态。

Pro 可将场景和依赖资源发布为独立资源包，扩展复用 WPE 渲染器并通过 IOSurface
呈现画面。场景也可录制为视频；网页通过 ScreenCaptureKit 录制实际预览窗口。
录制的视频不会更新时钟、日历或其他实时数据。实时场景不读取应用的音频和音乐状态。

provider 使用的私有壁纸/XPC 桥接被限制在 `SystemWallpaperProvider/` 中，是随系统版本
变化的平台边界，不是公开的通用壁纸 SDK。它不运行 HTML runtime 或应用叠加窗口。
桌面动画暂停时，实时场景仍以每秒一帧更新日期和时间；隐藏或睡眠中的场景可休眠。
provider 不兼容时可以关闭自身路径，不替换应用原有壁纸架构。

主应用发布场景胶囊时准备 shader 产物，并冻结编译器身份与渲染设置。扩展消费预编译缓存，
不携带 shader 编译器。产物缺失或不兼容会明确失败，并可保留海报静帧，不回退到旧渲染器。

所选项目与各显示器的目标保存在已有 provider manifest 中。发布的媒体、场景资源包
及显示器目标属于本机，不随 `.lwconfig` 导出：目标 Mac 必须重新准备媒体并选择
macOS 壁纸。应用内已有的壁纸设置与源引用仍按原方式备份。

## 设计与验证

共享组件与 token 位于 Core 的 `UI/`，契约见
[DESIGN.md](../../Packages/LiveWallpaperCore/DESIGN.md)。用户可见改动保持九语与无障碍行为。

`make verify` 按顺序执行结构/本地化、工具契约、改动行 lint、包测试、应用契约分片与签名 WPE/转场 Metal 套件。
完整签名 Pro 套件、Lite/archive 发版检查是范围更广的独立门禁；分片通过不等于全量应用测试。
具体命令见[构建](building.md)与[发版](releasing.md)。
