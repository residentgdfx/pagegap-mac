# 页隙 PageGap · Mac 摸鱼小说阅读器

想在 Word 上方放一点小说，又不想来回切窗口？页隙把本地 TXT 小说显示在一块原生无边框小窗里。你可以把它挪到页面空白处、把背景调成透明，再用快捷键翻页。平时鼠标直接穿过小窗，底下的 Word 一样能点。

[下载 macOS 通用版](https://github.com/residentgdfx/pagegap-mac/releases/latest) · [原理和测试](#实现与测试) · [提交建议或问题](https://github.com/residentgdfx/pagegap-mac/issues)

![页隙模式示意：文档和阅读窗是两层，小说不写进文档](docs/pagegap-guide.svg)

## 怎么用

1. macOS 13 或以上，前往 [Releases](https://github.com/residentgdfx/pagegap-mac/releases)，下载 `PageGap-0.1.1-macOS-universal.zip`。同时包含 Apple 芯片和 Intel 版，不用装 Windows。不要点 GitHub 自动附带的 Source code。
2. 解压并打开 `PageGap.app`。屏幕上方菜单栏会出现书本图标，点「打开 TXT 小说…」。没准备文件，可以先用内置原创试读。
3. 点「拖动悬浮窗位置」，把它拖到你顺眼的地方；松手后自动恢复鼠标穿透。也可改字号、深浅主题、区域大小，或把背景设成「只显示文字」。

| 操作 | 全局快捷键 |
| --- | --- |
| 收起 / 恢复 | `⌃⌥⌘H` |
| 上一页 | `⌃⌥⌘←` |
| 下一页 | `⌃⌥⌘→` |

这里的 `⌃⌥⌘` 依次指 Control、Option、Command。快捷键冲突时，菜单对应操作仍能用。若菜单栏图标被刘海或其他图标挤掉，可先收起几项菜单栏图标；退出入口在书本菜单底部。

包是 GitHub Actions 构建的临时签名版（ad hoc），没有做 Apple 公证。如果系统提示开发者无法验证，先核对下载出处和 Release 的 `SHA256SUMS.txt`；信任时按 [Apple 的单 App 打开方式](https://support.apple.com/zh-cn/102445) 操作。不用关闭 Gatekeeper。也可以用下面的命令在本机编译。

## 设计边界

- 支持本地 TXT（每本最多 12 MB），识别 UTF-8、带 BOM 的 UTF-16 和符合规则的 GB18030/GBK 中文文本。遇到少见编码，另存为 UTF-8 即可。
- 识别常见「第×章」与 Chapter 标题，可在目录直接跳章；每本书可独立添加书签。按书记住进度，下次打开会接着读。小说不上传，不改动文件；路径、进度和外观只存在本机偏好。
- 它不是 Word 插件，不读取别的应用、不请求辅助功能、输入监听或录屏权限，也不记录输入。只注册上面三个快捷键。
- 是全局悬浮窗，不会自动识别 Word 或跟着某个文档移动。优先支持普通桌面窗口；独占全屏、某些桌面空间配置和其他更高层的窗口不保证覆盖。它不做录屏/分享隐藏；共享屏幕前请先手动收起。

## 实现与测试

Windows 原型是 [binbyu/Reader](https://github.com/binbyu/Reader)。它用 [Win32 无边框分层窗口](https://github.com/binbyu/Reader/blob/v3.1.6/Reader/ui/MainWin.cpp#L2275-L2290)、[系统置顶](https://github.com/binbyu/Reader/blob/v3.1.6/Reader/ui/MainWin.cpp#L1694-L1705) 和 [分层透明绘制](https://github.com/binbyu/Reader/blob/v3.1.6/Reader/renderer/RendererD2D.cpp#L588-L606)，不是把小说注入 Word。

页隙是独立的 Swift + AppKit 实现，没有使用 Reader 源码或素材。窗口采用无边框 `NSPanel`；默认不获取键盘焦点，鼠标穿透可临时关闭以拖动；文字按可见区域、字号和行高实测分页，不靠固定中文字数。系统快捷键通过 Carbon 的精确组合键注册。

```sh
# 本机需要 Xcode 或 Xcode Command Line Tools
./scripts/build-app.sh                     # 只构建本机架构
./scripts/build-app.sh --universal         # 同时构建 arm64 + x86_64
open ./dist/PageGap.app

# 文本导入测试
xcrun swiftc Sources/ReaderCore/ReaderCore.swift Tests/ReaderCoreTests/CoreTests.swift -o /tmp/pagegap-tests
/tmp/pagegap-tests
# AppKit 冒烟测试
./dist/PageGap.app/Contents/MacOS/PageGap --smoke-test
```

自动流程检查文本解码、分页、通用包架构和 AppKit 界面的显示、翻页、隐藏；不等同于在实体 Mac 上逐一实测 Word、全屏与快捷键组合。如果你遇到问题，欢迎附上 macOS 版本和简单复现步骤。用得顺手，欢迎点 ⭐。
