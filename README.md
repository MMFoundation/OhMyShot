<!-- The icon is Tools/logo/make_icon.py's preview and the wordmark Tools/logo/make_wordmark.py's output: outlined
     paths, so both render on GitHub without fonts.
     The English line under it is also the repository description and OhMyShot's card on the MMFoundation profile
     (MMFoundation/.github, profile/README.md and README.zh-CN.md): change them together. Other pages link to
     #build-and-run, so keep that heading. README.zh-CN.md is the Chinese translation: change it in the same commit. -->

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
  <b>A native macOS capture tool — screenshots, recordings, annotation, pins, and on-device OCR — built to cost nothing while it waits in the menu bar.</b>
</p>

<p align="center">
  一个原生 macOS 截图工具：截图、录屏、标注、贴图和端侧 OCR，常驻菜单栏时几乎不耗电。
</p>

<p align="center">
  <a href="https://github.com/MMFoundation/OhMyShot/releases/latest"><img src="https://img.shields.io/badge/Download_for_macOS-3D7FEA?style=flat-square&logo=apple&logoColor=white" height="34" alt="Download OhMyShot for macOS"></a>&ensp;
  <a href="https://www.ohmyshot.org/"><img src="https://img.shields.io/badge/Try_Interactive_Browser_Demo-185368?style=flat-square&logo=safari&logoColor=white" height="34" alt="Try the interactive browser demo on ohmyshot.org"></a>
</p>

<p align="center">
  <a href="https://github.com/MMFoundation/OhMyShot/releases/latest"><img src="https://img.shields.io/github/v/release/MMFoundation/OhMyShot?style=flat-square&label=release&color=3D7FEA" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS_15%2B-Apple_silicon-1D1D1F?style=flat-square&logo=apple&logoColor=white" alt="macOS 15 or later on Apple silicon">
  <img src="https://img.shields.io/badge/Swift_6-SwiftUI_%2B_AppKit-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6, SwiftUI and AppKit">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/MMFoundation/OhMyShot?style=flat-square&color=37CDBE" alt="License: GPL-3.0"></a>
  <br>
  <a href="#contributing"><img src="https://img.shields.io/badge/PRs-welcome-37CDBE?style=flat-square" alt="Pull requests welcome"></a>
  <a href="https://mmfoundation.dev/discord"><img src="https://img.shields.io/badge/Discord-join_us-5865F2?style=flat-square&logo=discord&logoColor=white" alt="Join MMFoundation's Discord"></a>
  <a href="https://getmac.io"><img src="https://getmac.io/badge.svg" alt="Builds Powered by GetMac"></a>
</p>

<p align="center">
  <b>English</b>&ensp;|&ensp;<a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <a href="https://www.ohmyshot.org/">Website &amp; Demo</a>&ensp;·&ensp;
  <a href="#why-ohmyshot">Why OhMyShot</a>&ensp;·&ensp;
  <a href="#features">Features</a>&ensp;·&ensp;
  <a href="#power-budget">Power budget</a>&ensp;·&ensp;
  <a href="#getting-started">Getting started</a>&ensp;·&ensp;
  <a href="#contributing">Contributing</a>&ensp;·&ensp;
  <a href="CHANGELOG.md">Changelog</a>
</p>

<!-- Render both sections using OMS_INTERFACE_SNAPSHOTS="$PWD/build/ui-review" Scripts/test-capture-delivery.sh --interface.
     Copy the two capture-launcher-*.png files to Docs/assets. README.zh-CN.md uses the same pictures. -->
<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Docs/assets/capture-launcher-dark.png">
    <img src="Docs/assets/capture-launcher-light.png" width="420" alt="Eight capture cards above two columns of tools, with a separate shortcut button for each command">
  </picture>
  <br>
  <sub>Click the menu bar icon to capture, open a tool or go straight to Capture History.</sub>
</p>

## Why OhMyShot

<table>
  <tr>
    <td width="50%" valign="top">
      <h3>🪶 Idle means idle</h3>
      In the menu bar it runs no timers, polls nothing, and holds no capture streams or event taps:
      <b>0 idle wakeups</b> and <b>26–27 MB</b> across three samples with OCR models cached. See the <a href="#power-budget">measurements and targets</a>.
    </td>
    <td width="50%" valign="top">
      <h3>🔤 Text in pixels is data</h3>
      Copy the text from any part of the screen, search your capture history by it (Chinese included), translate it
      in place, and read tables, formulas, and charts with optional on-device model packs.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>🔒 Local-first &amp; transparent</h3>
      Captures, recognized text, file names, and clipboard contents stay on your Mac by default — they leave your Mac
      only when you explicitly share them (via email, macOS Share, or uploads to storage you own), start streaming, or enable cloud OCR
      with your own API key, and are never sent to MMFoundation. Release builds send <a href="#optional-usage-data">anonymous daily usage counts</a> (on by default
      since v0.3.0, one-click opt-out in Settings › General › Usage Data;
      <a href="https://www.ohmyshot.org/privacy/">Privacy Notice</a>).
    </td>
    <td width="50%" valign="top">
      <h3>🍎 Native, free, and open</h3>
      Swift 6, SwiftUI, and AppKit, following macOS conventions down to permissions and VoiceOver. GPL-3.0, with no
      subscription and no paid upgrades.
    </td>
  </tr>
</table>

## Features

<table>
  <tr>
    <td width="50%" valign="top">
      <h3>📸 Screenshots</h3>
      Area, window (with or without its shadow, on a background), full display, the previous area, and an interactive
      self-timer (<code>D</code> or <code>1</code>–<code>5</code> on screen, <code>Esc</code> to cancel). Areas can
      cross displays, and the screen freezes while you choose. Capture Area takes the shot when you release the mouse.
      For a closer fit, press <code>Tab</code> before releasing, adjust the selection, then press <code>Return</code>.
      All-In-One keeps the selection adjustable by default. Add <b>Copy Without History</b> in Customize Toolbar
      for a one-time image copy that skips History, saving and uploads.
    </td>
    <td width="50%" valign="top">
      <h3>🗂️ Quick Access and Capture History</h3>
      A card for each capture (dockable to any of the four screen corners) to copy, save, mark up, pin, upload, or drag
      out, plus a searchable history with text-in-image search, date and app filters, multi-select, 5-second Undo Trash,
      and multi-column collages. Select multiple screenshots to <b>Copy Combined Text</b> in grid order, or two to
      <b>Compare Selected Screenshots</b> with a shared zoom level. Enable <b>Searchable text</b> when exporting a PDF
      to recognize the rendered pages on this Mac.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>✏️ Annotation</h3>
      An editor, or drawing straight on the frozen selection: arrows, shapes with adjustable corner radius, text, a
      highlighter that snaps to text, counters, Magnifier, Erase, blur and pixelation (with redaction suggestions from
      recognized text), tool locking, cross-editor copy/paste, crops, backgrounds, and <code>.ohmyshot</code> project
      files you can open again.
    </td>
    <td width="50%" valign="top">
      <h3>🔤 Text from pixels</h3>
      Capture Text copies text from any area (stripping narrow code-editor gutter line numbers); the zoomable Recognized
      Text window supports inline table editing with CSV/TSV export, link and QR/barcode actions, and Translation Lens
      over the original image. Optional on-device model packs improve CJK accuracy, convert formulas to LaTeX with
      configurable delimiters, and read tables and charts (with custom download mirror support).
      <a href="Docs/ocr.md">How it works →</a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>🎬 Recording and Studio</h3>
      Screen, window, or area to MP4 or GIF (with frame-rate and size presets), with system audio, live microphone meter
      and mute, camera (with background blur or removal), clicks, and keys. Record Audio keeps the sound alone as an M4A, and
      Voice Isolation can take the background noise out of the microphone. Studio edits recordings with timeline audio
      waveforms, master fades, non-destructive crop, draggable speed stretches (0.5×–4×) and cuts, cursor-following or
      fixed zooms, and portable <code>.omsstudio</code> project packages. On macOS 15 or later, turn on Instant Replay
      to buffer the last 15 seconds to 5 minutes. Set the Quick Save length separately in Settings › Recording.
      Both lengths default to 30 seconds. With Selected Displays, replay pauses if every selected display disconnects
      and resumes only when it recognizes a selected display. Studio redactions follow the same source frames through
      edits. Review ambiguous masks in older projects before export.
    </td>
    <td width="50%" valign="top">
      <h3>📌 Pins, color, and measuring</h3>
      Group pinned pictures, text and wide-gamut colors by project, hide or show each group, and restore up to
      five recently closed pins. Tools include a screen color picker
      and a pixel ruler that snaps to edges. <a href="Docs/measurement-snapping.md">Edge snapping →</a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>📜 Scrolling capture</h3>
      Four-direction scrolling (down, up, left, or right) by hand or with adjustable-speed Auto-scroll, stitched into
      one long picture.
    </td>
    <td width="50%" valign="top">
      <h3>☁️ Sharing</h3>
      Uploads to your own S3-compatible (including Cloudflare R2), WebDAV, or custom HTTP storage (ShareX
      <code>.sxcu</code> import supported), printing, email, and the Share menu. After editing, upload the current
      version to get a matching link. Manage earlier uploads in Settings › Sharing › Recent uploads.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>⚙️ Automation &amp; CleanShot X migration</h3>
      Replace <code>cleanshot://</code> with <code>ohmyshot://</code> for supported commands. Fullscreen and
      timed captures accept a display number and a cursor setting. A timer can also capture a specific area
      after 1–99 seconds. Use <code>save-replay</code> to save the full available buffer. Other OhMyShot commands
      include <code>capture-formula</code>, <code>annotate-area</code>, <code>translate-area</code>, <code>pick-color</code>,
      <code>measure</code>, <code>draw-on-screen</code>, <code>pin-from-clipboard</code>, and <code>toggle-pins</code>.
      OhMyShot also offers Shortcuts and Spotlight actions and a Raycast extension.
      <a href="Docs/automation.md">URL commands and examples →</a>
    </td>
    <td width="50%" valign="top">
      <h3>🌐 Languages</h3>
      English, Simplified and Traditional Chinese, Japanese, Spanish, and French.
      <a href="Docs/localization.md">Add a translation →</a>
    </td>
  </tr>
</table>

OhMyShot also appears in other apps' Share menu (to mark up, pin, or recognize text in a picture; switch it on in
System Settings › General › Login Items & Extensions › Sharing) and in Finder's Open With for images.

<p align="center">
  <img src="Docs/assets/measurement-snapping.gif" width="560" alt="OhMyShot's Measure tool snapping pixel measurements to UI element edges">
  <br>
  <sub>Measure snaps to UI edges in real pixels — <a href="https://www.ohmyshot.org/#try">try Capture Area, OCR, Measure, and Pick Color live in your browser →</a></sub>
</p>

### Live Production preview

Open **Live Production…** from the menu bar to prepare a scene with images, windows, displays and cameras.
Use **Cut** or **Dissolve** to put the preview on program, mix computer audio and microphone input,
and record locally or broadcast to an RTMP or RTMPS server. Test the encoder locally with generated media
before you go live. Review Program, audio and the destination in the confirmation sheet. The menu bar
shows the stream state and **Streaming Statistics** in the desk reports connection and media health.
The [walkthrough and test status](Docs/recording-roadmap.md) cover the remaining hardware and service checks.
Official releases from 0.13.1 include the [virtual camera](Docs/virtual-camera.md). Open **Virtual Camera…** in Live Production to install it, then approve the extension in System Settings. Only Program video goes to the camera.

## Power budget

On an M3 Max running macOS 27.3, an isolated Release copy used 26–27 MB after launch with the Vision cache ready.
After the first OCR warmup, the app settled at 27 MB. The [measurement log](Docs/perf.md) gives each workload, build and limitation.

| Metric | Target | 2026-12-20 checks |
| --- | --- | --- |
| Idle CPU and wakeups, 60 intervals | 0.0% and < 1/s | 0.000–0.025% and 0 with models cached |
| Memory after launch | < 30 MB | 26–27 MB with models cached |
| Memory after cold OCR preparation | < 60 MB | 27 MB after both workers exited |
| Shortcut to selection / frozen image | p95 < 50 / 150 ms | Real shortcut timing pending |
| Local OCR on 34 generated images | < 300 ms for a typical 1000 × 600 region | Per-run p50 297–303 ms, p95 494–541 ms across mixed sizes |
| 1080p60 scrolling test window | < 15% CPU | 8.80% independent, 9.18% tracked, no writer drops |
| Application without model packs | < 30 MB | 29.26–29.44 MB before distribution signing |

Use `Scripts/power-sample.sh` and `Scripts/latency.sh` to check your own Mac. The recording totals include shared system services. The fixture uses a
synthetic moving pattern and no audio. The OCR corpus includes code, multiple languages and a tall page.

## Getting started

### Install

1. Download `OhMyShot-<version>.dmg` from [ohmyshot.org](https://www.ohmyshot.org/download/) or the [latest GitHub release](https://github.com/MMFoundation/OhMyShot/releases/latest).
2. Open it and drag OhMyShot onto Applications.
3. Open OhMyShot. A getting-started guide walks you through allowing Screen Recording and your first capture.

Releases are signed with a Developer ID and notarized by Apple, and the app keeps itself up to date from then on
(Settings › General › Updates).

### Requirements

**Intel Macs** have an [experimental x86_64 source build](Docs/intel.md) for macOS 15 or later.
Run `Scripts/build-intel.sh Release` on a build Mac with Xcode 27. The Intel build omits MLX and automatic
updates. Under Rosetta, the OCR fallback read an English sample correctly but misread Chinese text.
Physical Intel hardware remains unverified.

- The published DMG requires macOS 15 Sequoia or later on Apple silicon, including Instant Replay. Liquid Glass, HDR dual-capture, and Vision document table recognition use macOS 26+ APIs.
- Xcode 27 or later (the app is built with the macOS 27 SDK), with its Metal Toolchain (the VLM pack's MLX kernels
  need it): `xcodebuild -downloadComponent MetalToolchain`
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`

### Build and run

```sh
git clone https://github.com/MMFoundation/OhMyShot.git
cd OhMyShot
Scripts/bootstrap.sh   # prepare pinned MLX sources and generate OhMyShot.xcodeproj
Scripts/run.sh         # build the Debug app ("OhMyShot Dev") and launch it
Scripts/test.sh        # run both packages' unit tests (OhMyShotKit, OhMyShotVLM)
```

After bootstrap, open `OhMyShot.xcodeproj` to build directly in Xcode. Bootstrap prepares an ignored local
copy of the pinned MLX sources for the IDE and the release build. See [Build details](Docs/release.md).
`build.sh` and `run.sh` regenerate the project when `project.yml` changes. Debug builds use their own bundle
identifier (`….ohmyshot.dev`), URL scheme (`ohmyshot-dev://`), and default shortcuts (⌃⌥⌘ plus a digit), so they
can run next to a release build without fighting over permissions or shortcuts.

### Signing and Screen Recording permission

macOS ties the Screen Recording permission to the app's code signature, so an ad-hoc signed build looks like a new
app after every rebuild and loses it. To keep it, copy `Config/Signing.local.xcconfig.example` to
`Config/Signing.local.xcconfig` and fill in your Apple Development team (a free personal team works).

> [!TIP]
> After you grant Screen Recording, relaunch the app: macOS applies the permission only to new processes.
> `Scripts/reset-tcc.sh` clears the Debug build's permissions when you want to start over.

### Updates

Release builds check for updates with [Sparkle](https://sparkle-project.org) about every six hours (Settings › General ›
Updates), fetching the EdDSA-signed appcast via `www.ohmyshot.org` (which streams the GitHub release appcast
unchanged, with a direct GitHub fallback on transport failure). Nothing downloads or installs before you confirm it;
Debug builds never check. How releases are made, signed, and notarized is in [Docs/release.md](Docs/release.md).

### Capture History

**Settings › General › Keep captures** defaults to **1 Week**. Choose **Forever** to keep screenshots and recordings
until you delete them or shorten the retention period. Check disk usage at the bottom of Capture History.

With History and Quick Access off, a failed manual copy can leave you without a screenshot. In that case
OhMyShot keeps the rendered image in memory and offers **Copy Again** and **Save As…** without taking focus.
You can return to it from **Unsaved Screenshots…**. The separate **Copy Without History** action skips this recovery.

OhMyShot skips automatic upload for practice screenshots. Your Copy and Save settings still apply.

Interrupted recordings and recovered clips stay on your Mac for review. If a zoom or pointer-follow
effect fails, you can retry in Studio or save the original. A GIF made from an older recording stays
local when OhMyShot can’t verify that the original recording finished as requested. You can still
choose **Upload** after reviewing the result.

Before opening an older version of OhMyShot, quit the app and back up
`~/Library/Application Support/io.github.fzlzjerry.ohmyshot/`. Versions up to 0.12.2 read **Forever** as **1 Week**
and can permanently delete older captures on startup.

### Optional usage data

Settings › General › Usage Data is on by default since v0.3.0 and can be turned off there at any time; Reset to Default Settings keeps that choice. See the full [Privacy Notice](https://www.ohmyshot.org/privacy/) for retention details. While it is on, OhMyShot sends `www.ohmyshot.org`
one report for each UTC day, updated as the day goes on, under a random ID that changes each UTC day. It says:

- how many times each feature was used (named as its keyboard shortcut is, `captureArea`), and whether from a shortcut, the
  menu bar, or automation (the URL API and Shortcuts);
- what came of it: screenshots, recordings, and text recognitions kept, uploads finished or failed, saves and copies that
  failed, and captures stopped for want of Screen Recording permission;
- the app version, macOS version (`26.4`), chip (`M3 Pro`), number of displays, and the app's language;
- whether Quick Access, copying, saving, and uploading after a capture are on, the screenshot format, and how long captures
  are kept;
- how long ago OhMyShot first ran, in spans (its first day, a week, a month, three months, a year), from the age of its
  Application Support folder;
- on how many of the 28 days before it something was used, counted on the Mac from the days it has seen while the setting
  was on.

Reports exclude captures, recognized text, file and window names, clipboard contents, and persistent device identifiers. The website merges
each report into daily totals, every detail counted on its own, and keeps the daily ID only to merge retries.
When the app runs, it retries unsent counts from the last seven UTC days and drops older reports. Turning the setting off stops sending
and clears the local report file, with the days it was used. Debug builds leave the reporting service inactive.

## Documentation

| Document | What it covers |
| --- | --- |
| [Docs/keyboard.md](Docs/keyboard.md) | Every key, from the capture overlay to the editor, pins, and History |
| [Docs/automation.md](Docs/automation.md) | URL commands, Shortcuts, Spotlight, and the Raycast extension |
| [Docs/ocr.md](Docs/ocr.md) | How text recognition is layered, and its benchmark |
| [Docs/capture-picker.md](Docs/capture-picker.md) | The magnifier at the pointer while you choose an area |
| [Docs/recording-roadmap.md](Docs/recording-roadmap.md) | Live Production setup, verification and remaining work |
| [Docs/measurement-snapping.md](Docs/measurement-snapping.md) | The pixel ruler's edge snapping |
| [Docs/localization.md](Docs/localization.md) | Adding or improving a translation |
| [Docs/perf.md](Docs/perf.md) | Every performance and power measurement |
| [Docs/release.md](Docs/release.md) | Building, signing, and notarizing a release |
| [PRODUCT.md](PRODUCT.md) and [DESIGN.md](DESIGN.md) | What OhMyShot is for, and how it should look and feel |

## Contributing

Contributions are welcome, whether code, translations, bug reports, or measurements from a Mac other than ours.

- **Report a bug or ask for a feature** in [Issues](https://github.com/MMFoundation/OhMyShot/issues). Include
  your macOS version, your displays, and the steps that lead to the problem. For security vulnerabilities, please
  follow [SECURITY.md](SECURITY.md) instead of opening a public issue.
- **Ask a question or talk with us** on MMFoundation's [Discord](https://mmfoundation.dev/discord).
- **Translate.** You don't need Xcode: [Docs/localization.md](Docs/localization.md) explains how.
- **Send a pull request.** Run `Scripts/test.sh` before you push, and write commit messages as
  [Conventional Commits](https://www.conventionalcommits.org) (`feat(ocr): …`, `fix(studio): …`). Changes that
  could affect idle cost or latency should come with numbers from `Scripts/power-sample.sh` or `Scripts/latency.sh`.
  Read [PRODUCT.md](PRODUCT.md) and [DESIGN.md](DESIGN.md) before larger changes.

### Contributors

<a href="https://github.com/MMFoundation/OhMyShot/graphs/contributors">
  <img src="https://contrib.rocks/image?repo=MMFoundation/OhMyShot" alt="Contributors">
</a>

## Sponsors

OhMyShot is a project of [MMFoundation](https://mmfoundation.dev/), which takes sponsorship on
[Open Collective](https://opencollective.com/mmfoundation), where every contribution and every expense is
public. Sponsors appear here: a company with its logo and a link, a person with their avatar. Sponsoring
unlocks nothing; OhMyShot is free and complete for everyone.

<!-- MMFoundation's sponsors, drawn by Open Collective and kept current there (its images are
     cached for up to a day): each company's logo links to its website, and people's avatars to the
     Collective. While no company sponsors, the first logo slot is Open Collective's Contribute button.
     The slots run from the middle out (8 6 4 2 0 1 3 5 7 9), so the first sponsor stands in the
     middle and the row stays centred while slots are empty.
     The same block is in WallpaperMachine's README. -->
<p align="center">
  <a href="https://opencollective.com/mmfoundation/organization/8/website"><img src="https://opencollective.com/mmfoundation/organization/8/avatar.svg" alt="Sponsor"></a>
  <a href="https://opencollective.com/mmfoundation/organization/6/website"><img src="https://opencollective.com/mmfoundation/organization/6/avatar.svg" alt="Sponsor"></a>
  <a href="https://opencollective.com/mmfoundation/organization/4/website"><img src="https://opencollective.com/mmfoundation/organization/4/avatar.svg" alt="Sponsor"></a>
  <a href="https://opencollective.com/mmfoundation/organization/2/website"><img src="https://opencollective.com/mmfoundation/organization/2/avatar.svg" alt="Sponsor"></a>
  <a href="https://opencollective.com/mmfoundation/organization/0/website"><img src="https://opencollective.com/mmfoundation/organization/0/avatar.svg" alt="Sponsor"></a>
  <a href="https://opencollective.com/mmfoundation/organization/1/website"><img src="https://opencollective.com/mmfoundation/organization/1/avatar.svg" alt="Sponsor"></a>
  <a href="https://opencollective.com/mmfoundation/organization/3/website"><img src="https://opencollective.com/mmfoundation/organization/3/avatar.svg" alt="Sponsor"></a>
  <a href="https://opencollective.com/mmfoundation/organization/5/website"><img src="https://opencollective.com/mmfoundation/organization/5/avatar.svg" alt="Sponsor"></a>
  <a href="https://opencollective.com/mmfoundation/organization/7/website"><img src="https://opencollective.com/mmfoundation/organization/7/avatar.svg" alt="Sponsor"></a>
  <a href="https://opencollective.com/mmfoundation/organization/9/website"><img src="https://opencollective.com/mmfoundation/organization/9/avatar.svg" alt="Sponsor"></a>
</p>
<p align="center">
  <a href="https://opencollective.com/mmfoundation"><img src="https://opencollective.com/mmfoundation/individuals.svg?width=890&avatarHeight=48&button=false" alt="People who sponsor MMFoundation on Open Collective"></a>
</p>

## Acknowledgments

OhMyShot is built with [Sparkle](https://sparkle-project.org),
[KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts),
[MLX Swift](https://github.com/ml-explore/mlx-swift), and
[Swift Numerics](https://github.com/apple/swift-numerics). Their notices are in
[App/Acknowledgments.md](App/Acknowledgments.md).

## License

OhMyShot is free software, licensed under the [GNU General Public License v3.0](LICENSE).
Copyright © 2026 OhMyShot contributors.

## Friend Link

- [linux.do](https://linux.do) —— Where possible begins

<br>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Tools/logo/preview/icon-dark.svg">
    <img src="Tools/logo/preview/icon-light.svg" width="48" height="48" alt="">
  </picture>
  <br>
  <sub>OhMyShot is a project of <a href="https://mmfoundation.dev/">MMFoundation</a>&ensp;·&ensp;<a href="#top">Back to top ↑</a></sub>
</p>

