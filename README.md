# 星澜 · Astralis

一款中文 Windows AI 伴侣。用一段话设定伙伴的性格与说话方式，为每位伙伴选择模型。聊天中值得留下的片段，可以保存为记忆，随后在三维星图中回看。

**[下载 Windows x64 免安装版](https://github.com/274210540/ai-companion-windows/releases/download/v0.11.2/Astralis-0.11.2-Windows-x64.zip)**　·　[最新发布与校验值](https://github.com/274210540/ai-companion-windows/releases/latest)　·　[中文使用说明](./使用说明.md)

## 界面预览

![星夜流光主题 · 悬浮玻璃界面、DeepSeek 对话与 60fps 桌面伙伴](docs/screenshots/01-chat-starlight.jpg)

| 晨光素白主题（透光瓷白） | 3D 记忆宇宙与星辰管理 |
| :---: | :---: |
| ![晨光素白主题](docs/screenshots/02-chat-daylight.jpg) | ![3D 记忆宇宙](docs/screenshots/03-memory-universe.jpg) |

![DeepSeek 模型接入配置](docs/screenshots/04-deepseek-settings.jpg)

*<sub>以上截图均为演示数据渲染，不含真实聊天记录或密钥。</sub>*

## 快速开始

1. 在 Windows 10 / 11 x64 上，将 `Astralis-0.11.2-Windows-x64.zip` **全部解压**到新目录。请保留 `web_ui`、`data` 和 DLL 文件。
2. 双击 **`Astralis.exe`** 打开新版界面。若缺少运行环境，请安装 [Microsoft Edge WebView2 Runtime](https://developer.microsoft.com/microsoft-edge/webview2/)。
3. 创建伙伴。在系统设置中填入自己的 API Key 和接口地址（**推荐接入 DeepSeek**：性价比高、适合日常高频聊天，接口地址填 `https://api.deepseek.com/v1`，常用模型 `deepseek-chat` / `deepseek-reasoner`），获取并启用模型后再进入聊天。模型用量由你选择的服务商计费。

同一时间只打开一个入口。**`companion.exe`** 是原生 Flutter 界面，两者共用账户数据。新版 Astralis 已接入自动记忆、主动消息到期投递和多步本机工具。原生界面保留其独立工具面板及消息编辑入口。

## 0.11.2 亮点

| 功能 | 可以做什么 |
| --- | --- |
| 伙伴与模型 | 默认推荐接入 **DeepSeek**（高性价比，适合高频聊天），支持管理多家模型供应商并按伙伴自由切换。 |
| 记忆宇宙 | 保存双方的聊天片段，新建、编辑和删除星辰，定位历史原文，设置纪念与限时日期。 |
| 多步 Agent | 按需查询本机时间、文件、Git，执行获授权的文本写入及 PowerShell，支持审批、停止和工具审计。 |
| 本地文档工具 | 内置 `DocumentTools`，支持安全读取与局部编辑 UTF-8 文本、DOCX、XLSX、PDF、PNG/JPEG/WebP 图片及 ZIP 列表查看。 |
| 主动消息 | 后台检查到期计划，将提醒与后续关心投递到对应会话。 |
| 角色工坊 | 导入 PNG / JSON 角色卡，搭配世界书、预设和玩家人设，管理剧情变量、检查点与分支。 |
| 本地账户 | 切换独立账户、设置 PIN、预览旧版迁移，导出或恢复 `.aipartner.zip` 备份；支持多账户高版本回退保护与安全恢复。 |
| 小窗与更新 | 优化 `920×620` 小窗口滚轮与滚动位置保持、右键菜单；完成 Ed25519 签名更新客户端与独立 `updater.exe` 安全架构。 |
| 桌面外观 | 切换五套配色、动态壁纸、星空特效和桌面伙伴。 |

## 升级与隐私

- **先备份再升级。** 完全退出旧版和托盘进程，保留原目录，在新文件夹启动。检测到旧库后，在「账户与备份」核对统计并确认迁移。较新的数据库不能直接交给旧版打开。
- 聊天、记忆和头像保存在本机。模型会收到人设、当前消息、部分历史及相关记忆。PIN 用于锁屏，本地数据库和备份正文未加密。导出默认排除 API 密钥，选择携带时仅密钥部分加密。
- 只想聊天时，可以选择伙伴「仅聊天」或关闭电脑能力总开关。完整权限下已开启的写文件与 PowerShell 可免确认执行。PowerShell 以当前 Windows 用户权限运行，工作目录和命令过滤不提供文件系统沙箱。
- 当前版本请通过 [GitHub Releases](https://github.com/274210540/ai-companion-windows/releases/latest) 下载 `ZIP + .sha256` 手动校验升级（正式在线签名清单待阶段 C/D 生产密钥配置后启用）。使用注意事项见 [v0.11.2 发布说明](https://github.com/274210540/ai-companion-windows/releases/tag/v0.11.2)。

## 开发与构建

### 本机使用 TRAE CN

在 TRAE CN 打开包含 `pubspec.yaml` 的项目目录。启动前请关闭正在运行的 AI 伴侣。开发版和桌面版共用当前 Windows 用户的数据。

在 TRAE 终端运行以下命令。

```powershell
powershell.exe -NoProfile -File tool/trae.ps1 run
powershell.exe -NoProfile -File tool/trae.ps1 build
powershell.exe -NoProfile -File tool/trae.ps1 test
```

开发版输出到 `build/trae/Release`，不会覆盖桌面版。构建先离线解析依赖并运行测试，再用 Flutter AOT、MinGW 和系统 C# 编译器生成应用。此流程不支持 Flutter 热重载。

文档工具开发版的 Windows 构建还需 Python 3.14 x64。使用 `python -m pip install -r tool/document_requirements.txt` 准备独立构建环境，可用 `ASTRALIS_DOCUMENT_PYTHON` 指定 Python 路径。构建会将文档处理组件及其运行库打包到 `DocumentTools/`，最终使用者无需自行安装 Python 或 Office。可使用 `python tool/test_document_edit.py` 验证文档工具。

脚本会复用本地 Flutter SDK、MinGW、Pub 缓存和 `build/windows/x64/runner/Release` 中的原生插件及运行库。首次构建请检查 [工具链路径](tool/trae.ps1)，先准备匹配的运行库。切换 Flutter 或插件版本后需要重建原生依赖。

### 标准 Flutter Windows 构建（原生入口）

标准构建需要 Windows 10 或 11、Flutter 3.50 系列，以及 Visual Studio 的「使用 C++ 的桌面开发」工作负载、Windows SDK 和 C++ ATL 组件。Flutter 会在构建目录创建插件符号链接，通常需要启用 Windows 开发人员模式。[Flutter Windows 环境说明](https://docs.flutter.dev/platform-integration/windows/setup)

```powershell
flutter pub get
flutter run -d windows
flutter analyze
flutter test
flutter build windows --release
```

构建 Windows 桌面组件需要 .NET Framework 4.8 及系统自带的 64 位 C# 编译器。CMake 调用 `windows/bridge/build.ps1`，首次从 NuGet 获取固定版本的 WebView2 SDK，校验 SHA-256 后提取运行库和许可证。后续构建复用本地缓存。应用运行时需要 Edge WebView2 Runtime 才能使用受控浏览器。

如果发行构建在含中文的工程路径下报告无法读取 `app.dill`，请在较短的纯英文路径下构建，再复制整个 `Release` 目录。


源码构建 WebView2 外壳时，还需使用 [外壳构建脚本](windows/astralis_shell/build.ps1) 和 [更新器构建脚本](windows/updater/build.ps1)，并将 `web_ui` 复制到输出目录。完整流程见 [TRAE 构建脚本](tool/trae.ps1)。仓库不包含部分动态视频素材，使用完整资源请下载发行包。

## 模拟服务验收

在终端运行 `dart run tool/mock_model.dart`，用 `flutter run -d windows` 启动调试应用。厂商选「自定义」，API 前缀填 `http://127.0.0.1:8787/v1`，点「获取模型列表」勾选 `mock`，密钥可留空。模拟服务只绑定本机，控制台会显示用于验收的请求正文。使用测试资料操作。

1. 创建两个伙伴。给第一个伙伴设置头像、称呼和短句规则，关闭再打开应用，确认人设和头像仍在。
2. 用 `mock` 检查流式回复、当前输入只出现一次及系统消息中的人设。在伙伴模型选择器中切换到 `mock-401`、`mock-429`、`mock-disconnect` 验证错误反馈，再改回 `mock`，点「重试」，确认界面仍只有原来的一对消息。用 `mock-slow` 试取消。
3. 首次发送「我喜欢茉莉花茶」。确认候选前，在新会话问花茶，系统消息中应没有该事实。确认后关闭应用再打开，在新会话重复提问，检查请求中的记忆块。
4. 给第二个伙伴提相同问题，检查请求中的记忆没有串用。将第一个伙伴的记忆改为乌龙茶，再删除或清空，每次都用新会话核对请求。
5. 确认删除测试伙伴，检查预览的会话和记忆数量，以及另一个伙伴的数据仍可访问。

调试应用允许 HTTP 回环模拟服务，发行版要求 HTTPS。真实模型的口吻、回忆效果和供应商兼容性需要用用户授权的模型配置实测。
