<!-- Keep both READMEs in sync. The English description also appears on the repository and the
     MMFoundation profile. Keep the #build-and-run link stable for other pages. -->
<a id="top"></a>

<h1 align="center">
  <img src="Docs/assets/readme.svg" width="100%" alt="OhMyShot">
</h1>

<p align="center">
  A native macOS capture tool — screenshots, recordings, annotation, pins, and on-device OCR — built to cost nothing while it waits in the menu bar.
</p>

<p align="center">
  <a href="https://github.com/MMFoundation/OhMyShot/releases/latest"><img src="https://img.shields.io/badge/Download-1467CE?style=flat&amp;logo=apple&amp;logoColor=white" height="30" alt="Download OhMyShot for macOS"></a>&ensp;
  <a href="https://www.ohmyshot.org/#try"><img src="https://img.shields.io/badge/Try_in_browser-106A72?style=flat&amp;logo=safari&amp;logoColor=white" height="30" alt="Try the interactive demo"></a>
</p>

<p align="center">
  <a href="https://github.com/MMFoundation/OhMyShot/releases/latest"><img src="https://img.shields.io/github/v/release/MMFoundation/OhMyShot?style=flat&amp;label=release&amp;color=1467CE" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS_15%2B-Apple_silicon-1D1D1F?style=flat&amp;logo=apple&amp;logoColor=white" alt="macOS 15 or later on Apple silicon">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/MMFoundation/OhMyShot?style=flat&amp;color=10736D" alt="License: GPL-3.0"></a>
  <a href="https://getmac.io"><img src="https://getmac.io/badge.svg" alt="Builds Powered by GetMac"></a>
</p>

<p align="center">
  <a href="README.zh-CN.md"><b>简体中文</b></a>&ensp;·&ensp;
  <a href="#features">Features</a>&ensp;·&ensp;
  <a href="#documentation">Docs</a>&ensp;·&ensp;
  <a href="CHANGELOG.md">Changelog</a>
</p>

<a id="install"></a>

## Getting started

<!-- Regenerate the launcher screenshots with OMS_INTERFACE_SNAPSHOTS="$PWD/build/ui-review" Scripts/test-capture-delivery.sh --interface
     and copy capture-launcher-*.png into Docs/assets. The zh-Hans pair belongs to README.zh-CN.md. -->
**Apple silicon · macOS 15+** &nbsp; [Intel (experimental)](Docs/intel.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/assets/capture-launcher-dark.png">
  <img align="right" width="40%" src="Docs/assets/capture-launcher-light.png" alt="OhMyShot menu bar launcher with eight capture commands and two columns of tools">
</picture>

1. Download the DMG from [ohmyshot.org](https://www.ohmyshot.org/download/) or [GitHub Releases](https://github.com/MMFoundation/OhMyShot/releases/latest).
2. Drag **OhMyShot** to **Applications**. Open it, allow Screen Recording and relaunch when prompted.
3. Choose **Capture Area** from the menu bar and drag. Release to capture. To fine-tune the area, press <kbd>Tab</kbd> before releasing, adjust it and press <kbd>Return</kbd>.

### Default shortcuts

| Shortcut | What it does |
| --- | --- |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>1</kbd> | Translate an area in place. |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>2</kbd> | Copy text from an image. |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>3</kbd> | Capture a whole display. |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>4</kbd> | Capture an area or window. |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>5</kbd> | Open All-In-One. |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>6</kbd> | Annotate the selected area. |

If a shortcut conflicts with macOS, reassign it in **Settings › Shortcuts**. [Keyboard reference →](Docs/keyboard.md)

## Why OhMyShot

- **Find a screenshot by its contents.** Search Capture History for a phrase you remember, including Chinese text. Copy a snippet or translate a label right on the image.
- **Keep captures on your Mac.** By default, screenshots, recordings and OCR results stay local. Release builds send [anonymous usage counts](#optional-usage-data) unless you turn them off in **Settings › General › Usage Data**.
- **Leave it in the menu bar.** Three [idle tests](#power-budget) on an M3 Max recorded **zero wakeups** and **26–27 MB** of memory with the OCR cache ready.
- **Free and open source.** OhMyShot uses SwiftUI and AppKit, supports VoiceOver and ships under [GPL-3.0](LICENSE). Every tool is free, with no subscription or paid upgrades.

## Features

| Tool | What you can do |
| --- | --- |
| [Screenshots](Docs/keyboard.md#capture-overlay) | Select across displays. Press <kbd>Space</kbd> before dragging to pick a window instead. |
| [Scrolling capture](Docs/keyboard.md#scrolling-capture) | Stitch a long page or wide spreadsheet into one image. Scroll manually or set the speed. |
| [Annotation](Docs/keyboard.md#annotation-editor) | Add arrows and numbered steps, highlight text and review suggested redactions. |
| [Quick Access](Docs/keyboard.md#quick-access-card) | Copy, save, annotate, pin or upload from a card, or drag it into another app. |
| [Capture History](Docs/keyboard.md#capture-history) | Filter by date or app, compare two images at the same zoom or make a collage. |
| [OCR and translation](Docs/ocr.md) | Translate text in place, copy code or export an editable table as CSV or TSV. |
| [Recording](Docs/keyboard.md#record-screen) | Record a display, window or area as MP4 or GIF, or capture audio alone as M4A. |
| [Studio](Docs/keyboard.md#studio) | Trim a recording, follow the cursor with a zoom or change the speed of one section. |
| [Pins](Docs/keyboard.md#pins) | Group images, text and wide-gamut colors by project. Reopen up to five closed pins. |

<p align="center">
  <img src="Docs/assets/measurement-snapping.gif" width="520" alt="The Measure tool snaps a loose selection to the pixel edges of a card as the edge tolerance changes">
  <br>
  <sub><a href="Docs/measurement-snapping.md">Measure</a> snaps to UI edges. Press <kbd>Tab</kbd> to switch between pixels and points.</sub>
  <br>
  <a href="https://www.ohmyshot.org/#try">Try Capture Area, OCR, Measure and Pick Color in your browser →</a>
</p>

<details>
<summary><b>Capture controls, markup and Quick Access</b></summary>

- Reuse the previous area, capture a window with or without a shadow, or add a background. Scroll up, down, left or right during a scrolling capture.
- **Self-Timer** lets you adjust the countdown on screen with <kbd>D</kbd> or <kbd>1</kbd>–<kbd>5</kbd>. Press <kbd>Esc</kbd> to cancel. **All-In-One** keeps the selection adjustable by default. Click the keys beside a command in the launcher to change its shortcut.
- Add **Copy Without History** in **Settings › Capture Setup › All-In-One › Customize Toolbar…** for a one-time copy that skips History, file saving, uploads and recovery.
- Draw on the frozen selection or open the editor. Tools include text, rounded shapes, a highlighter that snaps to text, Magnifier, Erase, blur, pixelation, cropping and backgrounds. Lock a tool for repeated use or copy marks between editors. Save an editable `.ohmyshot` project to reopen later.
- Dock cards in any corner. Arrange the buttons in **Settings › Quick Access › Customize Buttons…**. Use **Restore Recently Closed** repeatedly to bring back older cards. In History you have five seconds to undo a move to the Trash.

</details>

<details>
<summary><b>Recognized text, tables and searchable PDFs</b></summary>

Capture Text skips line numbers in narrow code editor gutters. By default it copies the text. Hold <kbd>Option</kbd> as you finish selecting to switch between copying and opening **Recognized Text**.

In that window, zoom in, edit table cells, follow links, inspect QR codes and barcodes or use Translation Lens over the image. Optional on-device packs improve CJK recognition, read tables and charts, and convert formulas to LaTeX. You can customize the delimiters and download mirrors.

In History, **Copy Combined Text** follows grid order. For a PDF, select **Searchable text** to recognize the finished pages on your Mac.

</details>

<details>
<summary><b>Audio, Instant Replay and Studio editing</b></summary>

In All-In-One, frame an area and press <kbd>R</kbd> to record it. Record system audio and microphone input, check levels, mute the microphone or enable Voice Isolation. Add camera video with background blur or removal, show clicks and keys, and set GIF size and frame rate.

Option-click the recording timer to open the menu without stopping. Right-click a video thumbnail and choose [Continue Recording…](Docs/keyboard.md#continue-a-recording) to append a take to a new MP4. [Live captions](Docs/keyboard.md#live-captions) can translate speech on this Mac, appear in the video or be saved as SRT.

Enable **Instant Replay** in **Settings › Recording & Replay** to buffer 15 seconds to 5 minutes. The buffer and Quick Save lengths each default to 30 seconds. With Selected Displays, replay pauses if all selected displays disconnect and resumes when a selected display returns.

Studio shows audio waveforms and supports fades, non-destructive cropping, cuts, speed changes from 0.5× to 4×, and fixed or cursor-following zooms. Save a portable `.omsstudio` project to keep editing on another Mac. Redactions follow the source frames through edits. Review ambiguous masks in older projects before export.

</details>

<details>
<summary><b>Sharing, automation and CleanShot X migration</b></summary>

Print, email, use macOS Share or upload to your own S3-compatible storage (including Cloudflare R2), WebDAV or custom HTTP endpoint. Import ShareX `.sxcu` configurations and manage links in **Settings › Sharing › Recent uploads**. After editing, upload the current version for a matching link.

In Finder, use **Open With** on an image. To annotate, pin or read an image from another app’s Share menu, enable OhMyShot in **System Settings › General › Login Items & Extensions › Sharing**.

Use Shortcuts, Spotlight or [Raycast](Integrations/Raycast), or replace `cleanshot://` with `ohmyshot://` for [supported commands](Docs/automation.md#commands). Fullscreen and timed captures accept display and cursor options. A timer can capture an area after 1–99 seconds. Use `save-replay` to save the available buffer. [More URL commands and examples →](Docs/automation.md)

</details>

### Live Production preview

Combine windows, displays, cameras and images in **Live Production…**. Choose **Cut** or **Dissolve** to send Preview to Program. Only Program goes to a recording, an RTMP or RTMPS stream, or the [virtual camera](Docs/virtual-camera.md).

Official releases since 0.13.1 include the camera extension. Open **Virtual Camera…** in Live Production to install it, then approve it in System Settings. Select audio separately in your meeting app.

Test the encoder locally, then check Program, the audio mix and destination before going live. The menu bar shows stream status. **Streaming Statistics** reports connection and media health. [Setup and remaining hardware checks →](Docs/recording-roadmap.md)

## Privacy and storage

### Capture History

**Settings › General › Keep captures** defaults to **1 Week**. Choose **Forever** to keep screenshots and recordings until you delete them or shorten the retention period. History shows disk usage at the bottom of the window.

> [!WARNING]
> Before opening OhMyShot 0.12.2 or earlier, quit the app and back up `~/Library/Application Support/io.github.fzlzjerry.ohmyshot/`.
> Those versions read **Forever** as **1 Week** and may permanently delete older captures on launch.

<details>
<summary><b>Recover a failed copy or interrupted recording</b></summary>

If a manual copy fails with History and Quick Access off and no other copy exists, OhMyShot keeps the image in memory. Choose **Copy Again** or **Save As…**, or reopen it from **Unsaved Screenshots…**. **Copy Without History** skips this recovery.

Practice captures skip automatic upload. Your copy and save settings still apply. Interrupted recordings and recovered clips stay on your Mac for review. If zoom or pointer tracking fails, retry in Studio or save the original. A GIF made from an older recording stays local when OhMyShot cannot verify how the recording finished. You can still choose **Upload** after review.

</details>

### Optional usage data

Captures, recognized text, file and window names, and clipboard contents never go to MMFoundation. You control when content leaves the Mac through sharing, uploads, streaming or a cloud OCR or translation service you enable with your own API key.

Release builds have sent anonymous usage counts by default since v0.3.0. Turn off **Settings › General › Usage Data** to stop reporting and clear the local report and usage dates. Resetting settings preserves your choice. Debug builds do not report usage. [Privacy Notice →](https://www.ohmyshot.org/privacy/)

<details>
<summary><b>What the daily report contains</b></summary>

OhMyShot updates one report per UTC day at `www.ohmyshot.org`, using a random ID that changes each day. It records the following information.

- counts by feature (such as `captureArea`) and trigger (shortcut, menu bar or automation)
- screenshots, recordings and text recognitions kept, upload results, failed saves or copies, and captures blocked by missing permission
- app and macOS versions, chip, display count and app language
- Quick Access, copy, save and upload preferences, screenshot format and retention period
- approximate time since first use, based on the age of the Application Support folder
- number of active days in the previous 28 days, counted locally while reporting was on

The report excludes persistent device identifiers. The website aggregates each field separately and uses the daily ID only to merge retries. While running, OhMyShot retries unsent reports from the last seven UTC days and drops older ones.

</details>

## Power budget

On an M3 Max running macOS 27.3, the isolated Release app used **26–27 MB** with the OCR cache ready and **27 MB** after a cold warmup. The [measurement log](Docs/perf.md) identifies the builds and test conditions.

<details>
<summary><b>Targets and measurements from the December 2026 builds</b></summary>

| Metric | Target | Measured |
| --- | --- | --- |
| Idle CPU and wakeups | 0.0% and < 1/s | 0.000–0.025% CPU and zero wakeups over 60 intervals per run |
| Memory on launch | < 30 MB | 26–27 MB with models cached |
| Memory after cold OCR preparation | < 60 MB | 27 MB after both workers exited |
| Shortcut to selection / frozen image | p95 < 50 / 150 ms | Physical shortcut timing pending |
| On-device OCR | < 300 ms for a typical 1000 × 600 region | p50 297–303 ms, p95 494–541 ms across 34 mixed-size images |
| 1080p60 scrolling window | < 15% CPU | 8.80% independent, 9.18% tracked, no writer drops |
| App without model packs | < 30 MB | 29.26–29.44 MB before distribution signing in 0.12.0 |

The [idle tests](Docs/perf.md#ocr-warmup-and-memory) used cached models. The [0.12.0 recording tests](Docs/perf.md#recording-cost) used silent synthetic motion and included shared system services. The OCR images included code, multiple languages and a long page. Run `Scripts/power-sample.sh` and `Scripts/latency.sh` to check your Mac.

</details>

## Build and run

<p>
  <img src="https://img.shields.io/badge/Swift_6-SwiftUI_%2B_AppKit-F05138?style=flat&amp;logo=swift&amp;logoColor=white" alt="Swift 6, SwiftUI and AppKit">
</p>

### Requirements

The installer `OhMyShot-<version>.dmg` is signed with Developer ID and notarized by Apple. It requires Apple silicon and macOS 15 or later. Liquid Glass, HDR dual capture and Vision document table recognition require macOS 26+.

Use Xcode 27 or later with the macOS 27 SDK. Install [XcodeGen](https://github.com/yonaskolb/XcodeGen) and the Metal Toolchain for the VLM pack’s MLX kernels.

```sh
brew install xcodegen
xcodebuild -downloadComponent MetalToolchain

git clone https://github.com/MMFoundation/OhMyShot.git
cd OhMyShot
Scripts/bootstrap.sh
Scripts/run.sh
Scripts/test.sh
```

Bootstrap prepares the pinned MLX sources and generates `OhMyShot.xcodeproj`. Open it in Xcode or use `Scripts/run.sh` to launch **OhMyShot Dev**. The test script runs OhMyShotKit, OhMyShotLive and OhMyShotVLM.

<details>
<summary><b>Debug builds and experimental Intel support</b></summary>

`Scripts/build.sh` and `Scripts/run.sh` regenerate the project when `project.yml` changes. Debug builds use a separate bundle ID, the `ohmyshot-dev://` scheme and <kbd>⌃⌥⌘</kbd> plus a digit, so they can run alongside a release.

For the [experimental Intel build](Docs/intel.md), run `Scripts/build-intel.sh Release`. It targets macOS 15+ without MLX or automatic updates. Under Rosetta, the fallback OCR read English correctly but misread a Chinese sample. Physical Intel hardware remains unverified.

</details>

### Signing and Screen Recording permission

macOS ties Screen Recording permission to the app’s signature. To keep permission across rebuilds, copy `Config/Signing.local.xcconfig.example` to `Config/Signing.local.xcconfig` and set your Apple Development team. A free personal team works.

Relaunch after granting permission. To clear the Debug build’s permissions, run `Scripts/reset-tcc.sh`.

### Updates

Release builds use [Sparkle](https://sparkle-project.org) to check about every six hours. Turn automatic checks on or off in **Settings › General › Updates**. Downloads and installation require confirmation. Debug builds skip updates.

The EdDSA-signed GitHub appcast passes unchanged through `www.ohmyshot.org`, with a direct GitHub fallback on transport failure. [Building, signing and notarizing releases →](Docs/release.md)

## Documentation

| Topic | Guides |
| --- | --- |
| Capture | [Keyboard reference](Docs/keyboard.md) · [Magnifier](Docs/capture-picker.md) · [Pixel ruler](Docs/measurement-snapping.md) |
| Text and automation | [OCR and translation](Docs/ocr.md) · [URL commands, Shortcuts, Spotlight and Raycast](Docs/automation.md) |
| Video | [Studio controls](Docs/keyboard.md#studio) · [Live Production](Docs/recording-roadmap.md) · [Virtual camera](Docs/virtual-camera.md) |
| Development | [Build and run](#build-and-run) · [Performance log](Docs/perf.md) · [Release process](Docs/release.md) · [Localization](Docs/localization.md) |
| Design | [Product goals](PRODUCT.md) · [Interface guidelines](DESIGN.md) |

## Contributing

<p>
  <a href="https://github.com/MMFoundation/OhMyShot/pulls"><img src="https://img.shields.io/badge/PRs-welcome-10736D?style=flat" alt="Pull requests welcome"></a>
  <a href="https://mmfoundation.dev/discord"><img src="https://img.shields.io/badge/Discord-join_us-5865F2?style=flat&amp;logo=discord&amp;logoColor=white" alt="Join MMFoundation’s Discord"></a>
</p>

- [Report a bug or request a feature](https://github.com/MMFoundation/OhMyShot/issues) in English or Chinese. Include your macOS version, display setup and steps to reproduce. Please [report security issues privately](SECURITY.md).
- [Improve a translation](Docs/localization.md) without Xcode. The app supports English, Simplified and Traditional Chinese, Japanese, Spanish and French.
- **Send a pull request.** Read [PRODUCT.md](PRODUCT.md) and [DESIGN.md](DESIGN.md) before larger changes. Use [Conventional Commits](https://www.conventionalcommits.org) and run `Scripts/test.sh` before pushing. Include power or latency measurements for changes that affect either.

### Contributors

<a href="https://github.com/MMFoundation/OhMyShot/graphs/contributors">
  <img src="https://contrib.rocks/image?repo=MMFoundation/OhMyShot" alt="Contributors">
</a>

## Sponsors

Support [MMFoundation](https://mmfoundation.dev/) on [Open Collective](https://opencollective.com/mmfoundation). Contributions and expenses are public. We feature company logos and individual sponsors below. OhMyShot stays free for everyone.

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

---

<a id="friend-link"></a>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Tools/logo/preview/icon-dark.svg">
    <img src="Tools/logo/preview/icon-light.svg" width="48" height="48" alt="">
  </picture>
  <br>
  <sub>OhMyShot is a project of <a href="https://mmfoundation.dev/">MMFoundation</a>&ensp;·&ensp;<a href="#top">Back to top ↑</a></sub>
  <br>
  <sub>Friend link &ensp; <a href="https://linux.do">linux.do</a> · Where possible begins</sub>
</p>
