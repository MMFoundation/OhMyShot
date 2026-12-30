<!-- 与 README.md 同步更新。功能名称以 App 的简体中文界面为准，保留中英文页面共用的锚点。 -->
<a id="top"></a>

<h1 align="center">
  <img src="Docs/assets/readme.svg" width="100%" alt="OhMyShot">
</h1>

<p align="center">
  截图、录屏、标注、贴图，文字在本机识别。<br>
  原生 macOS 应用，闲置时几乎不耗电。
</p>

<p align="center">
  <a href="https://github.com/MMFoundation/OhMyShot/releases/latest"><img src="https://img.shields.io/badge/%E4%B8%8B%E8%BD%BD_macOS_%E7%89%88-1467CE?style=flat&amp;logo=apple&amp;logoColor=white" height="30" alt="下载 macOS 版 OhMyShot"></a>&ensp;
  <a href="https://www.ohmyshot.org/zh/#try"><img src="https://img.shields.io/badge/%E5%9C%A8%E7%BA%BF%E4%BD%93%E9%AA%8C-106A72?style=flat&amp;logo=safari&amp;logoColor=white" height="30" alt="在浏览器中体验 OhMyShot"></a>
</p>

<p align="center">
  <a href="https://github.com/MMFoundation/OhMyShot/releases/latest"><img src="https://img.shields.io/github/v/release/MMFoundation/OhMyShot?style=flat&amp;label=%E7%89%88%E6%9C%AC&amp;color=1467CE" alt="最新版本"></a>
  <img src="https://img.shields.io/badge/macOS_15%2B-Apple_%E8%8A%AF%E7%89%87-1D1D1F?style=flat&amp;logo=apple&amp;logoColor=white" alt="macOS 15 或更高版本，Apple 芯片">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/MMFoundation/OhMyShot?style=flat&amp;color=10736D" alt="许可证：GPL-3.0"></a>
  <a href="https://getmac.io"><img src="https://getmac.io/badge.svg" alt="GetMac 提供 macOS 测试环境"></a>
</p>

<p align="center">
  <a href="README.md"><b>English</b></a>&ensp;·&ensp;
  <a href="#features">功能</a>&ensp;·&ensp;
  <a href="#documentation">文档</a>&ensp;·&ensp;
  <a href="CHANGELOG.md">更新日志</a>
</p>

<a id="install"></a>
<a id="安装"></a>
<a id="getting-started"></a>

## 快速开始

**Apple 芯片 · macOS 15+** &nbsp; [Intel 实验版](Docs/intel.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/assets/capture-launcher-zh-Hans-dark.png">
  <img align="right" width="40%" src="Docs/assets/capture-launcher-zh-Hans-light.png" alt="OhMyShot 菜单栏面板，上方是八个截取命令，下方是两列工具">
</picture>

1. 从[官网](https://www.ohmyshot.org/zh/download/)或 [GitHub](https://github.com/MMFoundation/OhMyShot/releases/latest) 下载 DMG。
2. 将 **OhMyShot** 拖到「应用程序」并打开。按提示授予屏幕录制权限，然后重新启动应用。
3. 点菜单栏图标，选择「截取区域」，拖出选区。松手即截，想微调就先按 <kbd>Tab</kbd>，调好后按 <kbd>Return</kbd>。

### 默认快捷键

| 快捷键 | 操作 |
| --- | --- |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>1</kbd> | 翻译区域，原图上显示译文。 |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>2</kbd> | 截取文字，拷贝到剪贴板。 |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>3</kbd> | 截取全屏。 |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>4</kbd> | 截取区域或窗口。 |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>5</kbd> | 打开多合一。 |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>6</kbd> | 直接在选区上标注。 |

若快捷键与 macOS 冲突，可点击命令旁的按键，或在「设置 › 快捷键」中更改。[全部快捷键 →](Docs/keyboard.md)

<a id="why-ohmyshot"></a>

## 为什么选择 OhMyShot

- **按图中文字找截图。** 在截图历史里搜一句话，中文也可以。找到后直接拷贝代码，或在原图上看译文。
- **默认在本机处理。** 截图、录屏和识别结果留在你的 Mac 上。正式版的[匿名使用计数](#optional-usage-data)默认开启，可在「设置 › 通用 › 使用数据」中关闭。
- **常驻菜单栏，闲置占用低。** OCR 缓存就绪后，在 M3 Max 上的三轮[闲置测试](#power-budget)均为 **0 次唤醒**，内存占用 **26–27 MB**。
- **免费开源。** OhMyShot 以 SwiftUI 和 AppKit 开发，支持 VoiceOver，采用 [GPL-3.0](LICENSE) 许可证。所有功能均可免费使用，无需订阅。

<a id="features"></a>

## 功能

| 工具 | 用法 |
| --- | --- |
| [截图](Docs/keyboard.md#capture-overlay) | 跨显示器框选区域。拖动前按空格键可切换到窗口模式。 |
| [滚动截图](Docs/keyboard.md#scrolling-capture) | 把长网页或宽表格拼成一张图。可手动滚动或调节自动滚动速度。 |
| [标注](Docs/keyboard.md#annotation-editor) | 用箭头和编号标出步骤，高亮文字，检查打码建议。 |
| [快速访问](Docs/keyboard.md#quick-access-card) | 在卡片上拷贝、保存、标注、贴图、上传，或直接拖到其他应用。 |
| [截图历史](Docs/keyboard.md#capture-history) | 按日期或应用筛选，同步缩放对比两张截图，或多选后拼图。 |
| [文字识别](Docs/ocr.md) | 在原图上查看译文，拷贝代码，或编辑表格后导出为 CSV 或 TSV。 |
| [录屏](Docs/keyboard.md#record-screen) | 将屏幕、窗口或选区录成 MP4 或 GIF，或单独录制 M4A 音频。 |
| [Studio](Docs/keyboard.md#studio) | 剪掉多余片段，让镜头跟随光标，或只调整某一段的播放速度。 |
| [贴图](Docs/keyboard.md#pins) | 将图片、文字和广色域色样置顶，按项目分组，还能恢复最近关闭的 5 张贴图。 |

<p align="center">
  <img src="Docs/assets/measurement-snapping.gif" width="520" alt="调整边缘容差后，测量工具将宽松的选框吸附到卡片的像素边缘">
  <br>
  <sub><a href="Docs/measurement-snapping.md">测量工具</a>会自动吸附界面边缘，按 <kbd>Tab</kbd> 可切换像素和点。</sub>
  <br>
  <a href="https://www.ohmyshot.org/zh/#try">在浏览器中体验截图、OCR、测量与取色 →</a>
</p>

<details>
<summary><b>定时截图、原地标注和快速访问</b></summary>

- 可以复用上次选区，截取窗口时可选择是否保留阴影、添加背景。滚动截图支持上、下、左、右四个方向。
- 使用「定时器」时，按 <kbd>D</kbd> 或 <kbd>1</kbd>–<kbd>5</kbd> 调整倒计时，按 <kbd>Esc</kbd> 取消。「多合一」默认在松手后保留可调整的选区。
- 在「设置 › 截取方式 › 多合一 › 自定工具栏…」中添加「仅拷贝，不存历史」。本次只拷贝图片，跳过截图历史、文件保存、上传和恢复副本。
- 可以在冻结的选区上直接画，也可以打开编辑器。工具包括文字、可调圆角的形状、自动贴合文字的荧光笔、放大镜、擦除、模糊、像素化、裁剪和背景。双击可锁定工具，标注支持跨编辑器拷贝粘贴。保存为 `.ohmyshot` 项目后可以继续编辑。
- 快速访问卡片可停靠在屏幕任一角，按钮位置可在「设置 › 快速访问 › 自定按钮…」中调整。重复选择「恢复最近关闭的项目」可逐张找回卡片。截图历史中的项目移入废纸篓后，5 秒内可撤销。

</details>

<details>
<summary><b>识别文字、编辑表格和导出可搜索的 PDF</b></summary>

「截取文字」默认直接拷贝，会去掉代码编辑器窄边栏里的行号。松开鼠标前按住 <kbd>Option</kbd>，可在直接拷贝和打开「识别的文字」窗口两种方式之间切换。

在窗口中可以缩放、编辑单元格、打开链接、查看二维码和条码，或用翻译透镜在原图上看译文。可选的端侧模型包可改善中日韩文字识别，读取表格和图表，将公式转成 LaTeX。可以自定义分隔符和下载镜像。

在截图历史中，「合并拷贝文字」会按网格顺序拷贝。导出 PDF 时勾选「可搜索文字」，即可在本机识别最终页面。

</details>

<details>
<summary><b>声音、即时回放与 Studio 剪辑</b></summary>

在「多合一」中框选后按 <kbd>R</kbd> 即可录屏。可以录制系统声音和麦克风，查看实时电平、静音或开启语音突显。摄像头支持背景模糊和抠像，还可以显示点击与按键，调整 GIF 尺寸和帧率。

录制时按住 Option 点按菜单栏计时器，可在不中断录制的情况下打开菜单。右键点按视频缩略图，选择[「继续录制…」](Docs/keyboard.md#continue-a-recording)，即可将两段合成一个新 MP4，原视频不变。[实时字幕](Docs/keyboard.md#live-captions)支持本机语音识别和翻译，可选择将字幕写入视频或另存为 SRT。

在「设置 › 录制与回放」中开启「即时回放」，即可缓冲最近 15 秒至 5 分钟的画面。缓冲时长和快速保存时长可分别设置，默认均为 30 秒。「所选显示器」全部断开时暂停回放，识别到其中一台重新连接后才恢复。

Studio 支持音频波形、淡入淡出、无损裁切、剪辑点、0.5×–4× 变速，以及定点或跟随光标的缩放。保存为 `.omsstudio` 项目包后可迁移到另一台 Mac 继续编辑。打码会跟随素材中的原始画面，导出旧项目前请复核有歧义的遮罩。

</details>

<details>
<summary><b>分享、自动化与 CleanShot X 迁移</b></summary>

可以打印、发邮件、使用 macOS 共享菜单，或上传到自己的 S3 兼容存储（含 Cloudflare R2）、WebDAV 或自定义 HTTP 接口。支持导入 ShareX `.sxcu` 配置。编辑后重新上传即可取得新链接，旧记录在「设置 › 共享 › 最近上传」中管理。

在访达中通过「打开方式」打开图片。要从其他应用的共享菜单直接标注、贴图或识别文字，请在「系统设置 › 通用 › 登录项与扩展 › 共享」中启用 OhMyShot。

支持快捷指令、聚焦搜索和 [Raycast](Integrations/Raycast)。迁移[支持的命令](Docs/automation.md#commands)时，把 `cleanshot://` 换成 `ohmyshot://` 即可。全屏和定时截图可指定显示器及是否包含光标，定时截图还可指定区域和 1–99 秒的倒计时。`save-replay` 会保存当前可用的全部回放缓冲。[更多命令与示例 →](Docs/automation.md)

</details>

<a id="live-production-preview"></a>

### 直播制作（预览版）

在「直播制作…」中组合窗口、显示器、摄像头和图片，用「直切」或「叠化」把预览切换为播出画面。本地录制、RTMP 或 RTMPS 推流和[虚拟摄像头](Docs/virtual-camera.md)都只输出播出画面。

自 0.13.1 起，正式版已包含虚拟摄像头扩展。在「直播制作」中打开「虚拟摄像头…」安装扩展，在系统设置中批准，音频请在会议软件中另选。

开播前先在本机测试编码器，再核对播出画面、混音和服务器地址。菜单栏会显示直播状态，制作台的「直播统计」可查看连接和音视频传输情况。[使用说明与待验证的设备 →](Docs/recording-roadmap.md)

<a id="privacy-and-storage"></a>

## 隐私与存储

<a id="capture-history"></a>

### 截图历史

「设置 › 通用 › 保留截图」默认为 **1 周**。选择「永久」后，截图和录屏会一直保留，直到你手动删除或缩短保留时间。截图历史窗口底部会显示磁盘占用。

> [!WARNING]
> 打开 OhMyShot 0.12.2 或更早版本前，请先退出应用并备份 `~/Library/Application Support/io.github.fzlzjerry.ohmyshot/`。
> 这些版本会把「永久」当成「1 周」，启动时可能永久删除更早的截图和录屏。

<details>
<summary><b>找回拷贝失败的截图或中断的录屏</b></summary>

同时关闭截图历史和快速访问后，若手动截图拷贝失败且没有其他副本，OhMyShot 会在内存中暂存图片。可以选择「重新复制」或「存储为…」，也可从「未存储的截图…」找回。「仅拷贝，不存历史」会跳过这项恢复。

新手引导中的练习截图不会自动上传，拷贝和保存仍按你的设置执行。录制中断或从草稿恢复的片段会留在本机。缩放或光标跟随效果渲染失败时，可以在 Studio 中重试或保存原片。如果无法确认旧录屏是否按原设置完成，基于它制作的 GIF 也会留在本机。检查后仍可手动选择「上传」。

</details>

<a id="optional-usage-data"></a>

### 可选的使用数据

OhMyShot 不会向 MMFoundation 发送截图、录屏、识别出的文字、文件名、窗口标题或剪贴板内容。你可以主动分享、上传、推流，或用自己的 API 密钥开启云端 OCR 和翻译服务。

从 v0.3.0 起，正式版默认发送匿名使用计数。在「设置 › 通用 › 使用数据」中关闭后，应用会停止发送并清除本地报告及使用日期。重置设置会保留这一选择。Debug 版不发送报告。[隐私声明 →](https://www.ohmyshot.org/zh/privacy/)

<details>
<summary><b>每日使用报告包含哪些信息</b></summary>

OhMyShot 每个 UTC 日向 `www.ohmyshot.org` 发送一份报告，当天内随使用更新，随机 ID 每日更换。报告包括以下信息。

- 各功能（如 `captureArea`）的使用次数，以及通过快捷键、菜单栏还是自动化启动
- 截图、录屏、文字识别的保留次数，上传结果，保存或拷贝失败次数，以及因缺少权限而中止的截取次数
- 应用和 macOS 版本、芯片、显示器数量及应用语言
- 快速访问、拷贝、保存、上传的开关状态，截图格式与保留时间
- 根据「应用程序支持」文件夹创建时间估算的首次使用时间范围
- 过去 28 天内使用过的天数，只在报告开启期间由本机统计

报告不包含持久的设备标识符。网站逐项汇总数据，每日 ID 仅用于合并重试。应用运行时会重试最近七个 UTC 日内未发送的报告，并清除更早的报告。

</details>

<a id="power-budget"></a>

## 功耗预算

在运行 macOS 27.3 的 M3 Max 上，独立 Release 副本在 OCR 缓存就绪后占用 **26–27 MB** 内存，首次 OCR 预热完成后为 **27 MB**。各项测试的版本、方法和局限见[测量记录](Docs/perf.md)。

<details>
<summary><b>性能目标与 2026 年 12 月各版本的实测结果</b></summary>

| 指标 | 目标 | 实测 |
| --- | --- | --- |
| 闲置 CPU 和唤醒次数 | 0.0%，每秒 < 1 次 | 每轮 60 个采样间隔，CPU 为 0.000–0.025%，0 次唤醒 |
| 启动后内存 | < 30 MB | 模型缓存就绪后为 26–27 MB |
| 首次 OCR 预热后的内存 | < 60 MB | 两个工作进程退出后为 27 MB |
| 快捷键到选区显示 / 冻结画面 | p95 < 50 / 150 毫秒 | 待用真实快捷键复测 |
| 本机文字识别 | 约 1000 × 600 像素时 < 300 毫秒 | 34 张混合尺寸样本，p50 为 297–303 毫秒，p95 为 494–541 毫秒 |
| 1080p60 滚动窗口录屏 | CPU < 15% | 独立窗口合计 8.80%，跟踪窗口合计 9.18%，写入器未丢帧 |
| 应用体积，不含模型包 | < 30 MB | 0.12.0 分发签名前为 29.26–29.44 MB |

[闲置测试](Docs/perf.md#ocr-warmup-and-memory)在模型缓存就绪后进行。[0.12.0 录屏测试](Docs/perf.md#recording-cost)使用无声合成动画，合计值包含共享系统服务。文字识别样本包含代码、多种语言和长图。可用 `Scripts/power-sample.sh` 和 `Scripts/latency.sh` 在自己的 Mac 上测量。

</details>

<a id="build-and-run"></a>

## 构建与运行

<p>
  <img src="https://img.shields.io/badge/Swift_6-SwiftUI_%2B_AppKit-F05138?style=flat&amp;logo=swift&amp;logoColor=white" alt="Swift 6、SwiftUI 和 AppKit">
</p>

<a id="requirements"></a>

### 环境要求

安装包 `OhMyShot-<版本号>.dmg` 使用 Developer ID 签名并经 Apple 公证，适用于运行 macOS 15 及以上系统的 Apple 芯片 Mac。Liquid Glass、HDR 双路截屏与 Vision 文档表格识别需要 macOS 26 或更高版本。

使用 Xcode 27 或更高版本和 macOS 27 SDK。安装 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 与 Metal Toolchain，后者用于编译 VLM 模型包的 MLX 内核。

```sh
brew install xcodegen
xcodebuild -downloadComponent MetalToolchain

git clone https://github.com/MMFoundation/OhMyShot.git
cd OhMyShot
Scripts/bootstrap.sh
Scripts/run.sh
Scripts/test.sh
```

`Scripts/bootstrap.sh` 会准备锁定版本的 MLX 源码并生成 `OhMyShot.xcodeproj`。可以直接在 Xcode 中打开，也可以用 `Scripts/run.sh` 启动 **OhMyShot Dev**。测试脚本会运行 OhMyShotKit、OhMyShotLive 和 OhMyShotVLM 三个包的测试。

<details>
<summary><b>Debug 版与实验性 Intel 支持</b></summary>

`project.yml` 变化时，`Scripts/build.sh` 和 `Scripts/run.sh` 会自动重新生成项目。Debug 版使用独立的 Bundle ID、`ohmyshot-dev://` 和 <kbd>⌃⌥⌘</kbd> 加数字的快捷键，可与正式版同时运行。

构建 [Intel 实验版](Docs/intel.md)请运行 `Scripts/build-intel.sh Release`。该版本面向 macOS 15 及以上系统，不含 MLX 和自动更新。通过 Rosetta 测试时，回退的 OCR 能读出英文样例，但中文样例出现乱码。尚未在 Intel 实机上验证。

</details>

<a id="signing-and-screen-recording-permission"></a>

### 签名与屏幕录制权限

macOS 将屏幕录制权限与应用签名绑定。为了在重新构建后保留权限，请将 `Config/Signing.local.xcconfig.example` 复制为 `Config/Signing.local.xcconfig`，填入你的 Apple Development 团队，免费的个人团队即可。

授予权限后请重新启动应用。要清除 Debug 版的权限，可运行 `Scripts/reset-tcc.sh`。

<a id="updates"></a>

### 更新

正式版通过 [Sparkle](https://sparkle-project.org) 大约每 6 小时检查一次更新，开关在「设置 › 通用 › 更新」。下载和安装都需要你确认。Debug 版不检查更新。

带 EdDSA 签名的 GitHub appcast 经 `www.ohmyshot.org` 原样转发，传输失败时回退到直连 GitHub。[构建、签名与公证流程 →](Docs/release.md)

<a id="documentation"></a>

## 文档

以下技术文档为英文。

| 主题 | 指南 |
| --- | --- |
| 截取 | [快捷键](Docs/keyboard.md) · [选区放大镜](Docs/capture-picker.md) · [像素标尺](Docs/measurement-snapping.md) |
| 文字与自动化 | [文字识别与翻译](Docs/ocr.md) · [URL 命令、快捷指令、聚焦搜索与 Raycast](Docs/automation.md) |
| 视频 | [Studio 操作](Docs/keyboard.md#studio) · [直播制作](Docs/recording-roadmap.md) · [虚拟摄像头](Docs/virtual-camera.md) |
| 开发 | [构建与运行](#build-and-run) · [性能记录](Docs/perf.md) · [发布流程](Docs/release.md) · [本地化](Docs/localization.md) |
| 设计 | [产品定位](PRODUCT.md) · [界面与交互规范](DESIGN.md) |

<a id="contributing"></a>

## 参与贡献

<p>
  <a href="https://github.com/MMFoundation/OhMyShot/pulls"><img src="https://img.shields.io/badge/PRs-welcome-10736D?style=flat" alt="欢迎提交 PR"></a>
  <a href="https://mmfoundation.dev/discord"><img src="https://img.shields.io/badge/Discord-%E5%8A%A0%E5%85%A5%E6%88%91%E4%BB%AC-5865F2?style=flat&amp;logo=discord&amp;logoColor=white" alt="加入 MMFoundation 的 Discord"></a>
</p>

- [反馈问题或提出建议](https://github.com/MMFoundation/OhMyShot/issues)时，中英文均可。请附上 macOS 版本、显示器配置和复现步骤。涉及安全漏洞请按 [SECURITY.md](SECURITY.md) 私下报告。
- [参与翻译](Docs/localization.md)无需 Xcode。应用支持英语、简体中文、繁体中文、日语、西班牙语和法语。
- **提交 Pull Request** 前请运行 `Scripts/test.sh`，提交信息遵循 [Conventional Commits](https://www.conventionalcommits.org/zh-hans/)。影响闲置功耗或响应速度的改动请附测量结果。较大的改动请先阅读 [PRODUCT.md](PRODUCT.md) 和 [DESIGN.md](DESIGN.md)。

### 贡献者

<a href="https://github.com/MMFoundation/OhMyShot/graphs/contributors">
  <img src="https://contrib.rocks/image?repo=MMFoundation/OhMyShot" alt="贡献者">
</a>

<a id="sponsors"></a>

## 赞助者

可以通过 [Open Collective](https://opencollective.com/mmfoundation) 赞助 [MMFoundation](https://mmfoundation.dev/zh/)。所有收支公开，下方展示企业标志和个人赞助者头像。OhMyShot 的全部功能对所有人免费。

<!-- MMFoundation's sponsors, drawn by Open Collective and kept current there (its images are
     cached for up to a day): each company's logo links to its website, and people's avatars to the
     Collective. While no company sponsors, the first logo slot is Open Collective's Contribute button.
     The slots run from the middle out (8 6 4 2 0 1 3 5 7 9), so the first sponsor stands in the
     middle and the row stays centred while slots are empty.
     The same block is in WallpaperMachine's README. -->
<p align="center">
  <a href="https://opencollective.com/mmfoundation/organization/8/website"><img src="https://opencollective.com/mmfoundation/organization/8/avatar.svg" alt="赞助者"></a>
  <a href="https://opencollective.com/mmfoundation/organization/6/website"><img src="https://opencollective.com/mmfoundation/organization/6/avatar.svg" alt="赞助者"></a>
  <a href="https://opencollective.com/mmfoundation/organization/4/website"><img src="https://opencollective.com/mmfoundation/organization/4/avatar.svg" alt="赞助者"></a>
  <a href="https://opencollective.com/mmfoundation/organization/2/website"><img src="https://opencollective.com/mmfoundation/organization/2/avatar.svg" alt="赞助者"></a>
  <a href="https://opencollective.com/mmfoundation/organization/0/website"><img src="https://opencollective.com/mmfoundation/organization/0/avatar.svg" alt="赞助者"></a>
  <a href="https://opencollective.com/mmfoundation/organization/1/website"><img src="https://opencollective.com/mmfoundation/organization/1/avatar.svg" alt="赞助者"></a>
  <a href="https://opencollective.com/mmfoundation/organization/3/website"><img src="https://opencollective.com/mmfoundation/organization/3/avatar.svg" alt="赞助者"></a>
  <a href="https://opencollective.com/mmfoundation/organization/5/website"><img src="https://opencollective.com/mmfoundation/organization/5/avatar.svg" alt="赞助者"></a>
  <a href="https://opencollective.com/mmfoundation/organization/7/website"><img src="https://opencollective.com/mmfoundation/organization/7/avatar.svg" alt="赞助者"></a>
  <a href="https://opencollective.com/mmfoundation/organization/9/website"><img src="https://opencollective.com/mmfoundation/organization/9/avatar.svg" alt="赞助者"></a>
</p>
<p align="center">
  <a href="https://opencollective.com/mmfoundation"><img src="https://opencollective.com/mmfoundation/individuals.svg?width=890&avatarHeight=48&button=false" alt="在 Open Collective 上赞助 MMFoundation 的个人"></a>
</p>

## 致谢

OhMyShot 使用了 [Sparkle](https://sparkle-project.org)、
[KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts)、
[MLX Swift](https://github.com/ml-explore/mlx-swift) 和
[Swift Numerics](https://github.com/apple/swift-numerics)。它们的许可声明见
[App/Acknowledgments.md](App/Acknowledgments.md)。

## 许可证

OhMyShot 是自由软件，以 [GNU 通用公共许可证 第 3 版](LICENSE)发布。
Copyright © 2026 OhMyShot contributors.

---

<a id="友情链接"></a>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Tools/logo/preview/icon-dark.svg">
    <img src="Tools/logo/preview/icon-light.svg" width="48" height="48" alt="">
  </picture>
  <br>
  <sub>OhMyShot 是 <a href="https://mmfoundation.dev/zh/">MMFoundation</a> 的项目&ensp;·&ensp;<a href="#top">回到顶部 ↑</a></sub>
  <br>
  <sub>友情链接 &ensp; <a href="https://linux.do">linux.do</a> · Where possible begins</sub>
</p>
