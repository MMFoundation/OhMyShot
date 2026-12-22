# Experimental Intel build

[Issue #159](https://github.com/MMFoundation/OhMyShot/issues/159) tracks the Intel request.
The Intel build targets macOS 15 or later. The published DMG and the automatic update feed still target Apple silicon.

## Build on an Apple silicon Mac

Use Xcode 27 with its macOS SDK and [XcodeGen](https://github.com/yonaskolb/XcodeGen).
The Intel build skips MLX and does not require the Metal Toolchain. From the repository root, run

```sh
Scripts/build-intel.sh Release
```

The script generates a separate `OhMyShotIntel.xcodeproj` from `project.yml` and builds
`build/Intel/Build/Products/Release/OhMyShot.app`. It checks the x86_64 architecture of the app, both helpers,
the Share extension and the embedded frameworks, then verifies the local signature. To move the app to a test
Mac, preserve the app bundle and its framework links with

```sh
ditto -c -k --keepParent build/Intel/Build/Products/Release/OhMyShot.app build/Intel/OhMyShot-Intel.zip
```

This local build normally uses an ad hoc signature and has no notarization. Use `Scripts/build-intel.sh Debug`
to generate **OhMyShot Dev** with its own app identifier and permissions. Use the Debug build for testing beside
the installed app. The Release build shares its identifier and data with the regular app.

## Differences

- The optional PaddleOCR-VL pack requires MLX. Intel builds hide the pack and leave existing pack files intact.
  Vision and the Core ML text and formula packs remain available. Neural Engine requests use the CPU.
- Vision tries accurate text recognition first. On x86_64 it can retry with fast recognition when the accurate
  model fails. The fast model can lose detail or misread text, especially for non-Latin scripts.
- Intel builds do not check for updates. Rebuild from source to pick up fixes.

## Validation

Both Debug and Release were cross-compiled with Xcode 27.2 on Apple silicon. Under Rosetta on macOS 27.4,
the local Studio helper answered an initialization request. The Debug delivery check exercised audio source
selection and screenshot delivery with a private pasteboard. Run it with

```sh
Scripts/test-capture-delivery.sh --intel
```

The x86_64 reader running under Rosetta could not load Vision’s accurate model. The fast model read
`Hello from OhMyShot 7421` exactly but returned garbled text for a Simplified Chinese Settings screenshot.
The native arm64 reader recognized the Chinese labels. Check the result before relying on extracted text.
The optional Core ML packs were not tested on Intel hardware.

**Physical Intel hardware has not been tested.** On an Intel Mac, check first launch and permissions, capture
an area and a window, annotate and copy, read a mixed-language screenshot, record audio and a short video,
then play the files back. Include the Mac model, macOS version and any failed step in feedback on #159.
