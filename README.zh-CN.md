<!-- The Chinese translation of README.md. Change both in the same commit; README.md is authoritative.
     Feature names follow the app's own zh-Hans strings (快速访问, 截图历史, 贴图, 截取文字, 多合一…). -->

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Tools/logo/preview/icon-dark.svg">
    <img src="Tools/logo/preview/icon-light.svg" width="128" height="128" alt="">
  </picture>
</p>

<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Tools/logo/preview/wordmark-dark.svg">
    <img src="Tools/logo/preview/wordmark-light.svg" width="340" alt="OhMyShot">
  </picture>
</h1>

<p align="center">
  <b>一个原生 macOS 截图工具：截图、录屏、标注、贴图和端侧 OCR，常驻菜单栏时几乎不耗电。</b>
</p>

<p align="center">
  <a href="https://github.com/MMFoundation/OhMyShot/releases/latest"><img src="https://img.shields.io/badge/%E4%B8%8B%E8%BD%BD_macOS_%E7%89%88-3D7FEA?style=flat-square&logo=apple&logoColor=white" height="34" alt="下载 macOS 版 OhMyShot"></a>&ensp;
  <a href="https://www.ohmyshot.org/zh/"><img src="https://img.shields.io/badge/%E5%AE%98%E7%BD%91%E5%9C%A8%E7%BA%BF%E4%BD%93%E9%AA%8C-185368?style=flat-square&logo=safari&logoColor=white" height="34" alt="在 ohmyshot.org 在线体验交互演示"></a>
</p>

<p align="center">
  <a href="https://github.com/MMFoundation/OhMyShot/releases/latest"><img src="https://img.shields.io/github/v/release/MMFoundation/OhMyShot?style=flat-square&label=%E7%89%88%E6%9C%AC&color=3D7FEA" alt="最新版本"></a>
  <img src="https://img.shields.io/badge/macOS_15%2B-Apple_%E8%8A%AF%E7%89%87-1D1D1F?style=flat-square&logo=apple&logoColor=white" alt="macOS 15 或更高版本，Apple 芯片">
  <img src="https://img.shields.io/badge/Swift_6-SwiftUI_%2B_AppKit-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6、SwiftUI 与 AppKit">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/MMFoundation/OhMyShot?style=flat-square&color=37CDBE" alt="许可证：GPL-3.0"></a>
  <br>
  <a href="#contributing"><img src="https://img.shields.io/badge/PRs-welcome-37CDBE?style=flat-square" alt="欢迎提交 PR"></a>
  <a href="https://mmfoundation.dev/discord"><img src="https://img.shields.io/badge/Discord-%E5%8A%A0%E5%85%A5%E6%88%91%E4%BB%AC-5865F2?style=flat-square&logo=discord&logoColor=white" alt="加入 MMFoundation 的 Discord"></a>
  <a href="https://getmac.io"><img src="https://getmac.io/badge.svg" alt="GetMac 提供 macOS 测试环境"></a>
</p>

<p align="center">
  <a href="README.md">English</a>&ensp;|&ensp;<b>简体中文</b>
</p>

<p align="center">
  <a href="https://www.ohmyshot.org/zh/">官网与在线演示</a>&ensp;·&ensp;
  <a href="#why-ohmyshot">为什么选择 OhMyShot</a>&ensp;·&ensp;
  <a href="#features">功能</a>&ensp;·&ensp;
  <a href="#power-budget">功耗预算</a>&ensp;·&ensp;
  <a href="#getting-started">快速开始</a>&ensp;·&ensp;
  <a href="#contributing">参与贡献</a>&ensp;·&ensp;
  <a href="CHANGELOG.md">更新日志</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Docs/assets/capture-launcher-dark.png">
    <img src="Docs/assets/capture-launcher-light.png" width="420" alt="截图启动器上方是八张截取卡片，下方是两列工具，每个操作都有独立的快捷键按钮">
  </picture>
  <br>
  <sub>单击菜单栏图标即可截图、打开工具或直接查看截图历史。</sub>
</p>

<a id="why-ohmyshot"></a>

## 为什么选择 OhMyShot

<table>
  <tr>
    <td width="50%" valign="top">
      <h3>🪶 闲置就是真的闲置</h3>
      本机文字识别模型缓存就绪后，三轮菜单栏闲置测试均记录到 <b>0 次唤醒</b>，内存占用为 <b>26–27 MB</b>。
      每一项数据都经过<a href="#power-budget">实测并公开</a>，没达标的也照实列出。
    </td>
    <td width="50%" valign="top">
      <h3>🔤 图里的文字也是数据</h3>
      屏幕上任何区域的文字都能直接复制；截图历史可以按图中文字搜索（支持中文）；可以原地翻译；
      装上可选的端侧模型包，还能识别表格、公式和图表。
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>🔒 本地优先，数据透明</h3>
      截图、录屏、识别出的文字、文件名和剪贴板内容默认留在你的 Mac 上，绝不发送给 MMFoundation——只有当你主动分享（如通过邮件、macOS 系统共享或上传到你自己的存储）、主动开始直播，或主动开启填写了个人
      API Key 的云端 OCR 模型时才会离开本机。正式版默认发送<a href="#optional-usage-data">匿名每日使用计数</a>（自 v0.3.0 起默认开启，可在「设置 › 通用 › 使用数据」一键关闭，详见<a href="https://www.ohmyshot.org/zh/privacy/">隐私声明</a>）。
    </td>
    <td width="50%" valign="top">
      <h3>🍎 原生、免费、开源</h3>
      基于 Swift 6、SwiftUI 和 AppKit，从权限申请到 VoiceOver 都遵循 macOS 的规范。以 GPL-3.0 开源，
      没有订阅，也没有付费升级。
    </td>
  </tr>
</table>

<a id="features"></a>

## 功能

<table>
  <tr>
    <td width="50%" valign="top">
      <h3>📸 截图</h3>
      区域、窗口（可带或不带阴影，可加背景）、全屏、上次区域，以及可在屏幕上直接调整倒计时（按 <code>D</code> 或 <code>1</code>–<code>5</code>，<code>Esc</code> 取消）的定时截图。区域可以跨显示器，选择时屏幕会冻结。「截取区域」松手即截。想微调时，在松手前按 <code>Tab</code>，调好选区后按 <code>Return</code> 确认。「多合一」默认在松手后保留可调整的选区。还可以在「设置 › 截取 › 多合一 › 自定工具栏」中添加「仅拷贝，不存历史」，本次只拷贝图片，不保存文件或上传。
    </td>
    <td width="50%" valign="top">
      <h3>🗂️ 快速访问与截图历史</h3>
      快速访问卡片支持拷贝、保存、标注、贴图、上传和拖出。截图历史可以按图中文字搜索、按日期与应用筛选、撤销删除和拼图。多选截图后可按网格顺序「合并拷贝文字」，选中两张可「对比截图」。导出 PDF 时勾选「可搜索文字」，即可在本机识别最终页面。
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>✏️ 标注</h3>
      在编辑器里标注，或直接在冻结的选区上绘制：箭头、可调圆角的形状、文字、自动对齐文字的荧光笔、步骤编号、放大镜、擦除、模糊和像素化（会根据识别出的文字给出打码建议）、双击锁定工具、跨编辑器拷贝粘贴标注、裁剪、背景，以及可再次打开的 <code>.ohmyshot</code> 项目文件。
    </td>
    <td width="50%" valign="top">
      <h3>🔤 文字识别</h3>
      「截取文字」复制区域内的文字（自动剔除代码截图窄边栏行号）；可缩放的「识别的文字」窗口支持内联编辑表格并导出标准 CSV/TSV、识别链接与条码/二维码，以及在原图上直接覆盖译文的翻译透镜。可选端侧模型包能对中文做二次识别、按自定义分隔符把公式转成 LaTeX 并读取表格和图表（支持自定义下载镜像）。
      <a href="Docs/ocr.md">工作原理 →</a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>🎬 录屏与 Studio</h3>
      录制屏幕、窗口或区域，导出 MP4 或自定义帧率/尺寸的 GIF，可录系统声音、录前测音并实时静音的麦克风、支持背景模糊/抠像的摄像头，并显示点击和按键。Studio 剪辑支持时间轴音频波形、主音量淡入淡出、无损裁切、直接拖移的变速段（0.5×–4×）与剪辑点、光标跟随或定点缩放，以及可迁移的 <code>.omsstudio</code> 项目包。macOS 15 起可开启「即时回放」，缓冲最近 15 秒至 5 分钟的画面。「设置 › 录制」可分别设置缓冲时长和快速保存时长，默认均为 30 秒。「所选显示器」全部断开时暂停回放，确认原屏重连才自动恢复。Studio 打码会跟随素材中的原始画面，旧项目如有歧义，需要在首次导出前复核。
    </td>
    <td width="50%" valign="top">
      <h3>📌 贴图、取色与测量</h3>
      把图片、文字和广色域颜色置顶贴在屏幕上，按项目分组显示或隐藏，还能恢复最近关闭的 5 张贴图。支持屏幕取色和自动吸附边缘的像素标尺。
      <a href="Docs/measurement-snapping.md">边缘吸附 →</a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>📜 滚动截图</h3>
      支持向下、向上、向左、向右四方向滚动截图，手动滚动或交给可调速的「自动滚动」，拼成一张长图。
    </td>
    <td width="50%" valign="top">
      <h3>☁️ 分享</h3>
      上传到你自己的 S3 兼容存储（含 Cloudflare R2）、WebDAV 或自定义 HTTP 接口（支持导入 ShareX <code>.sxcu</code> 配置）；也支持打印、邮件和系统分享菜单。修改截图后可上传当前版本取得新链接，旧记录在「设置 › 共享 › 最近上传」中管理。
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>⚙️ 自动化与 CleanShot X 迁移</h3>
      对于支持的命令，把脚本中的 <code>cleanshot://</code> 换成 <code>ohmyshot://</code> 即可。全屏和定时截图可指定显示器编号及是否包含光标。定时截图还可指定区域和 1 至 99 秒的倒计时。使用 <code>save-replay</code> 可保存当前全部可用的回放缓冲。OhMyShot 还提供 <code>capture-formula</code>、<code>annotate-area</code>、<code>translate-area</code>、<code>pick-color</code>、<code>measure</code>、<code>draw-on-screen</code>、<code>pin-from-clipboard</code> 和 <code>toggle-pins</code> 等命令，支持快捷指令、聚焦搜索和 Raycast 扩展。
      <a href="Docs/automation.md">URL 命令与示例 →</a>
    </td>
    <td width="50%" valign="top">
      <h3>🌐 多语言</h3>
      英文、简体中文、繁体中文、日文、西班牙文和法文。
      <a href="Docs/localization.md">参与翻译 →</a>
    </td>
  </tr>
</table>

OhMyShot 还会出现在其他 App 的分享菜单中（用来标注、贴图或直接识别文字；在「系统设置 › 通用 › 登录项与扩展 › 共享」中开启），
以及访达中图片的「打开方式」里。

<p align="center">
  <img src="Docs/assets/measurement-snapping.gif" width="560" alt="OhMyShot 测量工具自动吸附界面元素边缘的像素标尺演示">
  <br>
  <sub>像素标尺自动吸附界面边缘 —— <a href="https://www.ohmyshot.org/zh/#try">前往官网在浏览器中直接体验截图、OCR、测量与取色 →</a></sub>
</p>

### 直播制作（预览版）

从菜单栏打开「直播制作…」，把图片、窗口、显示器和摄像头放进同一场景。用「直切」或「叠化」把预览切换为播出画面，分别调整电脑音频和麦克风音量，然后录制到本地或推流到 RTMP、RTMPS 服务器。开播前可用生成的音视频在本机测试编码器，再在确认页核对播出画面、音频和服务器地址。菜单栏会显示直播状态，制作台的「直播统计」可查看连接情况和音视频丢失数据。
[使用说明和验证进度](Docs/recording-roadmap.md)列出了还需实测的设备与平台。自 0.13.1 起，正式版已包含[虚拟摄像头](Docs/virtual-camera.md)。在「直播制作」中打开「虚拟摄像头…」并安装，然后按 macOS 提示在系统设置中允许扩展。虚拟摄像头只输出播出画面，音频请在会议软件中另选。

<a id="power-budget"></a>

## 功耗预算

使用 M3 Max 和 macOS 27.3 测量。独立 Release 副本在 Vision 缓存就绪后占用 26–27 MB，首次 OCR 预热完成后为 27 MB。[测量记录](Docs/perf.md)列出了各项的环境、方法和限制。

| 指标 | 目标 | 2026 年 12 月 20 日的验证结果 |
| --- | --- | --- |
| 闲置 CPU 和唤醒次数，60 个采样间隔 | 0.0%，每秒 < 1 次 | 模型缓存就绪后为 0.000–0.025%，0 次唤醒 |
| 启动后内存 | < 30 MB | 模型缓存就绪后为 26–27 MB |
| 首次 OCR 预热后的内存 | < 60 MB | 两个工作进程退出后，三轮均为 27 MB |
| 快捷键到选区显示 / 冻结画面 | p95 < 50 / 150 毫秒 | 待用真实快捷键复测 |
| 本机文字识别，34 张合成图 | 约 1000 × 600 像素时 < 300 毫秒 | 混合尺寸样本各轮 p50 为 297–303 毫秒，p95 为 494–541 毫秒 |
| 1080p60 滚动测试窗口录屏 | CPU < 15% | 独立窗口合计 8.80%，跟踪窗口合计 9.18%，写入器未丢帧 |
| 应用体积，不含模型包 | < 30 MB | 分发签名前 29.26–29.44 MB |

可用 `Scripts/power-sample.sh` 和 `Scripts/latency.sh` 在自己的 Mac 上测量。录屏合计包含共享系统服务的占用。测试使用无声合成动画窗口，文字识别样本包含代码、多语种和长图。

<a id="getting-started"></a>

## 快速开始

### 安装

1. 从[官网](https://www.ohmyshot.org/zh/download/)或 [GitHub 最新版本](https://github.com/MMFoundation/OhMyShot/releases/latest)下载 `OhMyShot-<版本号>.dmg`。
2. 打开后把 OhMyShot 拖到「应用程序」文件夹。
3. 打开 OhMyShot，新手引导会带你开启屏幕录制权限，并完成第一次截图。

发布的版本都用 Developer ID 签名并经过 Apple 公证，之后会自动更新（「设置 › 通用 › 更新」）。

### 环境要求

**Intel Mac** 可使用[实验性 x86_64 源码构建](Docs/intel.md)，目标系统为 macOS 15 及以上。
在装有 Xcode 27 的构建机上运行 `Scripts/build-intel.sh Release`。Intel 版不含 MLX 模型包和自动更新。
在 Apple 芯片 Mac 上通过 Rosetta 测试时，OCR 回退到快速识别，英文样例通过，中文截图出现乱码。尚未在 Intel 实机上验证。

- 正式发布的 DMG 适用于运行 macOS 15 Sequoia 或更高版本的 Apple 芯片 Mac，支持即时回放。Liquid Glass、HDR 双路截屏、Vision 文档表格识别与直接覆盖翻译依赖 macOS 26+。
- Xcode 27 或更高版本（应用用 macOS 27 SDK 构建），并安装 Metal Toolchain（VLM 模型包使用的 MLX 需要编译 Metal 内核）：
  `xcodebuild -downloadComponent MetalToolchain`
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)：`brew install xcodegen`

<a id="build-and-run"></a>

### 构建与运行

```sh
git clone https://github.com/MMFoundation/OhMyShot.git
cd OhMyShot
Scripts/bootstrap.sh   # 准备锁定版本的 MLX 源码并生成 OhMyShot.xcodeproj
Scripts/run.sh         # 构建 Debug 版（"OhMyShot Dev"）并启动
Scripts/test.sh        # 运行两个包的单元测试（OhMyShotKit、OhMyShotVLM）
```

运行 `Scripts/bootstrap.sh` 后，可以直接在 Xcode 中打开 `OhMyShot.xcodeproj` 构建。
脚本为 Xcode 和发布构建准备同一份本地 MLX 源码副本，详情见[构建说明](Docs/release.md)。

`project.yml` 有改动时，`build.sh` 和 `run.sh` 会自动重新生成项目。Debug 版使用独立的 Bundle ID（`….ohmyshot.dev`）、
URL scheme（`ohmyshot-dev://`）和默认快捷键（⌃⌥⌘ 加数字），可以和正式版同时运行，权限和快捷键互不冲突。

### 签名与屏幕录制权限

macOS 把屏幕录制权限绑定在 App 的代码签名上。使用 ad-hoc 签名时，每次重新构建都会被当成一个新 App，权限随之丢失。
要保留权限，请把 `Config/Signing.local.xcconfig.example` 复制为 `Config/Signing.local.xcconfig`，并填入你的 Apple
Development 团队（免费的个人团队即可）。

> [!TIP]
> 授予屏幕录制权限后，请重新启动 App：macOS 只会把权限应用到新启动的进程。
> 想从头再来时，`Scripts/reset-tcc.sh` 可以清除 Debug 版的权限。

### 更新

正式版通过 [Sparkle](https://sparkle-project.org) 大约每 6 小时检查一次更新（「设置 › 通用 › 更新」），经由
`www.ohmyshot.org` 获取附在 GitHub Releases 上未经修改的 EdDSA 签名 appcast（传输失败时自动回退直连 GitHub）。
在你确认前绝不会下载或安装任何更新；Debug 版从不检查更新。发布、签名和公证的流程见 [Docs/release.md](Docs/release.md)。

### 截图历史

「设置 › 通用 › 保留截图」默认为「1 周」。选择「永久」后，截图和录屏会一直保留，直到你手动删除或缩短保留时间。
「截图历史」窗口底部会显示磁盘占用。

关闭截图历史和快速访问后，如果手动截图未能复制且没有其他副本，OhMyShot 会在内存中暂存已渲染的图片，并显示「重新复制」和「存储为…」两个选项，不打断当前操作。你也可以从「未存储的截图…」找回图片。单独使用「仅拷贝，不存历史」时不会保留恢复副本。

OhMyShot 不会自动上传新手引导中的练习截图，拷贝和存储仍按你的设置执行。

录制中断或从草稿恢复的片段会留在本机，方便你先检查。缩放或跟随鼠标的效果渲染失败时，可以在 Studio 中重试，也可以存储原片。如果无法确认旧录屏是否按原设置完成，基于它制作的 GIF 也会留在本机。检查后仍可手动选择「上传」。

打开旧版 OhMyShot 前，请先退出应用并备份 `~/Library/Application Support/io.github.fzlzjerry.ohmyshot/`。
0.12.2 及更早版本会把「永久」当成「1 周」，启动时可能会永久删除超过一周的截图和录屏。

<a id="optional-usage-data"></a>

### 可选的使用数据

「设置 › 通用 › 使用数据」自 v0.3.0 起默认开启，随时可以在那里关闭，「重置为默认设置」也不会改动这个选择。数据保留周期等详情见完整[隐私声明](https://www.ohmyshot.org/zh/privacy/)。开启时，OhMyShot 每个 UTC 日向 `www.ohmyshot.org`
发送一份报告，当天内随使用更新，并带有每个 UTC 日更换的随机 ID。报告包含：

- 各功能的使用次数（以其快捷键的名称命名，如 `captureArea`），以及是通过快捷键、菜单栏还是自动化（URL API 与快捷指令）启动；
- 结果：保存的截图、录屏和文字识别次数，上传成功或失败、存储或拷贝失败的次数，以及因缺少屏幕录制权限而中止的截取次数；
- 应用版本、macOS 版本（如 `26.4`）、芯片（如 `M3 Pro`）、显示器数量和应用语言；
- 截图后是否显示快速访问、拷贝、存储和上传，截图格式，以及截图保留时长；
- 首次运行 OhMyShot 大约在多久以前（首日、一周、一个月、三个月、一年），依据其「应用程序支持」文件夹的创建时间；
- 此前 28 天中有几天使用过，由 Mac 根据设置开启期间记下的日期统计。

报告不包含捕捉内容、识别出的文字、文件名、窗口标题、剪贴板内容或持久的设备标识符。网站会把每份报告计入每日汇总，每项信息分别单独计数，
每日 ID 只用于合并重试。应用运行时会重试最近七个 UTC 日内未发送的报告，并清除更早的报告。关闭此设置会停止发送，并清除本地报告文件及其中的使用日期。
Debug 版不会启用报告服务。

## 文档

以下文档均为英文。

| 文档 | 内容 |
| --- | --- |
| [Docs/keyboard.md](Docs/keyboard.md) | 全部按键，从选取区域到编辑器、贴图和截图历史 |
| [Docs/automation.md](Docs/automation.md) | URL 命令、快捷指令、聚焦搜索和 Raycast 扩展 |
| [Docs/ocr.md](Docs/ocr.md) | 文字识别的分层设计与基准测试 |
| [Docs/capture-picker.md](Docs/capture-picker.md) | 选择区域时光标处的放大镜 |
| [Docs/recording-roadmap.md](Docs/recording-roadmap.md) | 直播制作的使用说明、验证进度和待办事项 |
| [Docs/measurement-snapping.md](Docs/measurement-snapping.md) | 像素标尺的边缘吸附 |
| [Docs/localization.md](Docs/localization.md) | 新增或改进翻译 |
| [Docs/perf.md](Docs/perf.md) | 全部性能与功耗测量记录 |
| [Docs/release.md](Docs/release.md) | 构建、签名和公证正式版 |
| [PRODUCT.md](PRODUCT.md) 与 [DESIGN.md](DESIGN.md) | OhMyShot 的定位，以及它的外观与交互设计 |

<a id="contributing"></a>

## 参与贡献

欢迎任何形式的贡献：代码、翻译、Bug 反馈，或者在你的 Mac 上测得的性能数据。

- **反馈 Bug 或提出功能建议**：请到 [Issues](https://github.com/MMFoundation/OhMyShot/issues)，中文或英文均可。
  请写明 macOS 版本、显示器配置和复现步骤。如果涉及安全漏洞，请按 [SECURITY.md](SECURITY.md) 私下报告，不要直接提交公开 Issue。
- **提问或交流**：请到 MMFoundation 的 [Discord](https://mmfoundation.dev/discord)。
- **参与翻译**：不需要 Xcode，详见 [Docs/localization.md](Docs/localization.md)。
- **提交 Pull Request**：推送前请运行 `Scripts/test.sh`，提交信息遵循
  [Conventional Commits](https://www.conventionalcommits.org/zh-hans/)（如 `feat(ocr): …`、`fix(studio): …`）。
  可能影响闲置功耗或响应速度的改动，请附上 `Scripts/power-sample.sh` 或 `Scripts/latency.sh` 的测量结果。
  较大的改动请先阅读 [PRODUCT.md](PRODUCT.md) 和 [DESIGN.md](DESIGN.md)。

### 贡献者

<a href="https://github.com/MMFoundation/OhMyShot/graphs/contributors">
  <img src="https://contrib.rocks/image?repo=MMFoundation/OhMyShot" alt="贡献者">
</a>

<a id="sponsors"></a>

## 赞助者

OhMyShot 是 [MMFoundation](https://mmfoundation.dev/zh/) 的项目。MMFoundation 在
[Open Collective](https://opencollective.com/mmfoundation) 上接受赞助，每一笔赞助和每一笔开销都在那里公开。
赞助者会出现在这里：公司展示标志和链接，个人展示头像。赞助不会解锁任何功能，OhMyShot 对每个人都免费且完整。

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

## 友情链接

- [linux.do](https://linux.do) —— Where possible begins

<br>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Tools/logo/preview/icon-dark.svg">
    <img src="Tools/logo/preview/icon-light.svg" width="48" height="48" alt="">
  </picture>
  <br>
  <sub>OhMyShot 是 <a href="https://mmfoundation.dev/zh/">MMFoundation</a> 的项目&ensp;·&ensp;<a href="#top">回到顶部 ↑</a></sub>
</p>
