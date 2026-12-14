# Phase 6 至 Phase 8 验收 · Windows 0.8.0+19

2026-12-14，基线 0.7.0+18。操作入口与数据范围见[使用说明](../使用说明.md)。本次范围为 04 和 05 方案中的首期能力。其余三次大更新单独安排。

## Phase 6 · 指定窗口与应用

- 使用原有工具权限、伙伴模式、单次审批、操作日志和停止机制。SQLite 从 v8 备份并升级至 v9，新增授权范围表。屏幕、电脑操作、浏览器、麦克风的旧演练开关重置为关闭。
- 用户选择单个窗口后截图，在本机执行 [Windows OCR](https://learn.microsoft.com/en-us/uwp/api/windows.media.ocr.ocrengine)。默认分享文字，图像需系统允许并由用户逐次选择。没有后台抓屏或整桌面连续采集。
- 通过 [UI Automation 控件模式](https://learn.microsoft.com/en-us/dotnet/framework/ui-automation/ui-automation-control-patterns-overview)操作指定应用。核对路径、文件指纹、进程、窗口及控件标识。敏感控件、提权窗口及常见终端等受限。模型仅可针对用户本轮选择的控件列表请求一次操作。高风险操作和向模型分享资料都需确认。
- 首轮 Flutter 78 项通过。独立测试窗验证了截图、OCR、读取、输入、点击、滚动及密码框拒绝。验证过程中修复了自动生成的控件编号误判。

## Phase 7 · 受控浏览器

- 使用独立 WebView2 InPrivate 配置及授权 HTTPS 来源。按[微软 WebView2 安全建议](https://learn.microsoft.com/en-us/microsoft-edge/webview2/concepts/security)限制跨站导航、权限、下载和宿主接口。页面脚本与控件引用隔离。控件变化、页面切换或已使用的操作凭据都会使操作失效。
- Flutter 79 项通过。在真实 WebView2 引擎加载本地测试站，验证正文读取、密码字段排除、跨站链接过滤、普通填写、点击、拒绝重复操作、站内跳转与返回。没有访问用户日常浏览器或真实账号。

## Phase 8 · 按住说话

- 使用 Windows 音频输入和本机 [SpeechRecognitionEngine](https://learn.microsoft.com/en-us/dotnet/api/system.speech.recognition.speechrecognitionengine)。准备识别器不会打开设备。按下才开始，松开时先结束采集，再识别。支持停止、取消、失焦中止、超时、撤权和编辑草稿。音频仅在内存处理。
- 测试版使用编译期合成输入。中文示例识别为「今天天气很好」。修复了 Windows 重复读取 Dart 管道时的超时，使用实际 Dart 客户端复核语音与页面的多次往返。未开启个人麦克风。真实设备、系统隐私拒绝和不同语言包仍需实机验证。

## 最终校验

- Flutter 静态分析无问题。84 项仓库测试和 1 项本地界面渲染检查通过，含 1024×768、1280×800、1440×900 和 125% 缩放。另有 Windows 测试窗、WebView2 和合成语音集成检查。模型使用本机模拟接口，验证文字、图片及下一轮不重复携带资料。
- 用本机 Flutter AOT、MinGW 和 .NET Framework 编译，沿用已校验的 0.7.0 运行库。Windows ZIP 解压后逐项校验 36 个文件，源码 ZIP 校验 87 个文件。发行目录已更新。隐藏启动检查确认主窗口存在并响应，随后正常退出。已有库生成 v8 备份，升级至 v9 后外键错误为 0，quick_check 返回 ok。
- 复现步骤使用 PowerShell 7，已安装 Flutter 和系统语音包。先运行 `flutter test`，再依次执行以下命令。测试程序仅用于本地验证，不进入运行包。

```powershell
./windows/bridge/build.ps1 -Destination "$((Get-Location).Path)/build/bridge"
./tool/verify_window.ps1
./tool/verify_voice.ps1
./tool/verify_browser.ps1
dart compile exe tool/verify_device.dart -o build/bridge-fixture/verify_device.exe
./build/bridge-fixture/verify_device.exe
```

应用默认不取得新权限。请逐个授权可信应用和网站。敏感内容识别存在误报和漏报，发送前请核对预览。未实测外部付费模型、真实交易、其他电脑及从全新 Visual Studio 工程构建。
