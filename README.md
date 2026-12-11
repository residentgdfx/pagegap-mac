# 页隙 PageGap · Mac 摸鱼小说阅读器

打开就是叠在 Word、浏览器或普通窗口上方的几行小说：默认无边框，背景完全透明，文字不透明。想认真读，也可以切回普通窗或全屏。页隙不改动底下的文档。

[下载 macOS 通用版](https://github.com/residentgdfx/pagegap-mac/releases/latest) · [反馈问题](https://github.com/residentgdfx/pagegap-mac/issues)

![页隙：小说悬浮在文档上](docs/pagegap-guide.svg)

## 先读起来

1. macOS 13 或以上，[下载 Release 里的 ZIP](https://github.com/residentgdfx/pagegap-mac/releases/latest)，将解压出来的 `PageGap.app` 拖到「应用程序」。Apple 芯片和 Intel 使用同一个包。
2. 打开后，从菜单栏的书本图标选择「打开本地小说…」。也可以先读内置原创试读。
3. 想让小说像字直接落在文档上，选「窗口 → 拖动悬浮窗位置」。首次默认鼠标穿透；要用点击、滚轮和局部快捷键，可切换到普通窗，或临时关掉穿透。
4. 到「快捷键设置…」改键。全局组合可在别的应用里用；局部操作只在阅读窗口获得焦点时生效，普通打字不会被拦截。

下载版使用临时签名，未做 Apple 公证。macOS 拦截时，确认下载出处、核对 Release 的 SHA-256，再按 [Apple 的单 App 打开方式](https://support.apple.com/zh-cn/102445) 操作。不要关闭系统保护。

## 主要功能

- 窗口：透明悬浮、鼠标穿透、独立调整底色和文字的不透明度、置顶、全屏阅读、位置记忆、鼠标移出隐藏及可选恢复方式。
- 格式：TXT、EPUB 正文、普通无 DRM MOBI（原始或 PalmDOC 压缩）。不支持受保护书籍、固定版式或全部 Kindle 变体。
- 阅读：左右翻页、按行滚动、定时翻页和自动逐行滚动；目录、上下章、全文搜索、按进度跳转、书签、最近阅读和每本续读。
- 外观：字体、字号、配色、字距、行距、段间距、缩进与留白；英文按单词换行、压缩空行、阴影、背景图和实时预览。
- 编辑：复制页面、对全文副本编辑和本地过滤、另存或导出 TXT。不默认改原文件。

网页导入只读取主动打开的公开 HTTPS 静态页面，可选择同站章节，预览后另存 TXT。不提供规则书源库、自动追更、手机书架双向同步或专用缓存格式转换。默认桌面阅读无需联网；不承诺跨系统的像素或操作系统行为相同。悬浮窗不规避屏幕录制或共享，分享前如不想显示请先手动收起。

## 自行构建

```sh
# 需要 Xcode 或 Xcode Command Line Tools
./scripts/build-app.sh
open ./dist/PageGap.app
./dist/PageGap.app/Contents/MacOS/PageGap --smoke-test
```

`--universal` 生成 Apple 芯片和 Intel 通用包。Mac 上的发布流程验证解码与分页、界面启动及架构。欢迎附 macOS 版本和复现步骤提问题，用得顺手也欢迎点 ⭐。
