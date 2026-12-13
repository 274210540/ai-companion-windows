# Phase 1 验收记录 · Windows 0.4.0+14

## 本轮改动

- `lib/main.dart`、`lib/providers.dart`、`lib/forms.dart` 集中管理供应商，提供模型目录、选择器和当前伙伴的独立绑定。首页只有系统设置入口。伙伴聊天只选择已启用的供应商和模型。
- `lib/chat.dart` 提供 OpenAI 兼容模型目录适配器，使用 HTTPS、拒绝重定向、限制响应大小并区分空目录、鉴权错误及不支持目录。保留手动添加路径。能力来自显式字段或成功的流式测试，缺失则显示未验证。
- `lib/store.dart` 在 v3 中新增供应商、目录和绑定表。升级前备份，旧记录和凭据引用保留。相同地址只有在凭据相同且模型窗口兼容时才合并。
- `test/providers_test.dart`、`test/desktop_test.dart`、`test/store_test.dart` 和 `tool/mock_model.dart` 覆盖迁移、绑定、目录、测试服务和桌面交互。
- `pubspec.yaml`、`README.md`、`使用说明.md` 更新版本、配置和回退说明。伙伴隔离保留，权限模式见 [设计补充](04a-伙伴权限与记忆隔离.md)。

## 验证

- Flutter 3.50.2、Dart 3.14.2。静态分析无问题，40 项测试全部通过。
- 合成数据检查 1280×800、920×640 和 125% 缩放。参见本地构建目录 `build/phase1-review` 中的 settings、edit 和 picker 截图。
- 缺少 Visual Studio C++ 工具链，未通过标准 Windows 构建。改用 Flutter 前端、gen_snapshot 和 MinGW 编译，沿用同一 SDK、依赖和素材的 0.3.7 发行运行库及资源。程序包 22 个文件、源码包 50 个文件均解压比对。
- 解压版在单实例保护下启动，Flutter 子窗口存在、可响应，关闭返回 0。未读取真实对话或使用真实供应商密钥做网络请求。未验证另一台 Windows 设备。真实数据库首次启动新版时才迁移。
- Windows ZIP SHA-256 为 `4A4E0BC2C56F15DDFEC7B0E4004D913AB6211C3DAE21A07F86C697E3F2A6FFCE`。
