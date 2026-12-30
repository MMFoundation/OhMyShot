# OhMyShot Camera

The optional macOS camera sends the live **program** to apps such as Zoom and Google Meet. It carries
video only. Choose a microphone separately in the call app. The private scene preview stays in OhMyShot.

The **official 0.13.1 release and later** include the signed camera system extension in both the disk
image and the automatic update. Version 0.13.0 was signed and notarized but shipped without the extension.
Update the app if you have that version. Changing physical camera permissions cannot install a missing extension.

1. Open OhMyShot from **Applications** and choose **Live Production…** in the menu bar.
2. Choose **Virtual Camera… → Install Camera…**. Approve the extension when macOS prompts you.
3. Add a source, send it to Program with **Cut**, then choose **Virtual Camera… → Start Virtual Camera**.
4. In the meeting app select **OhMyShot Camera**. Use **Stop Virtual Camera** to end output.

Installing OhMyShot alone never activates the extension or sends video. Ordinary local source builds omit the
extension. A separate camera source build for Apple silicon on macOS 15 or later requires developer signing.

## Check the code without installing a camera

With Xcode and XcodeGen available, run the following from the repository root.

```sh
swift test --package-path Packages/OhMyShotLive --jobs 2 --filter LiveCameraTests
python3 -I -B -m unittest discover -s Scripts/tests -p 'test_camera_project.py' -v
Scripts/build-camera.sh --check Debug
Scripts/build-camera.sh --check Release
```

The last two commands build just the standalone extension in `build/Camera/Check` and verify an ad hoc
signature. They use no signing account, install nothing and start no camera service. These products cannot
be activated. Synthetic tests cover aspect fitting, frame ownership, queue pressure, stale frames, restarts,
identity checks and ordinary-build behavior.

## Build a signed variant from source

1. Prepare the [normal source build](../README.md) and a signing identity in
   `Config/Signing.local.xcconfig`. Use a bundle identifier prefix owned by your team.
2. Provision the host for System Extension installation and App Groups. Sign the camera extension with
   the same team, App Sandbox and the same group. The camera bundle identifier is the host identifier
   followed by `.camera`. The group and CMIO Mach service use the team prefix followed by that camera
   identifier. The extension has no microphone or physical camera entitlement.
3. Run `Scripts/build-camera.sh Debug` or `Scripts/build-camera.sh Release`. Regenerate with the script
   each time you change configuration. Debug has a distinct `.dev` host, extension and device ID.
   Output goes under `build/Camera/Host`. The script checks the embedding path, entitlements and
   signatures. It makes no provisioning updates and does not publish, notarize or launch the app.

Apple describes the [camera-extension capabilities and activation flow](https://developer.apple.com/documentation/coremediaio/creating-a-camera-extension-with-core-media-i-o)
and the [signing requirements for system extensions](https://developer.apple.com/documentation/systemextensions/).
Keep the signed host available while its extension is installed.

## Use and remove the camera

Move the signed camera build to `/Applications`, open OhMyShot and use the virtual camera controls in
the live production window to request installation. Follow the macOS prompt and allow the extension in
System Settings. Approval can take time or require a restart. Then choose **OhMyShot Camera** in a
call app, or **OhMyShot Camera Dev** for a Debug build. Start camera output explicitly in OhMyShot
when the program is ready. Stop it before closing the project. Use the host's uninstall control before
removing the signed app. Follow any restart request from macOS.

The host sends dedicated 1280 × 720 BGRA surfaces at up to 30 frames per second through a
[Core Media I/O sink stream](https://developer.apple.com/videos/play/wwdc2022/10022/).
The extension checks the sender's signing ID, process signature and team. A separate source stream
delivers the program at 30 fps with black bars as needed. It emits black before output starts and after
the sender stops or disconnects. A stall longer than 1.2 seconds also produces black, allowing a 1 fps
program to keep its last frame between updates. An earlier sender's callbacks cannot update a new session.

## Signed-device acceptance checks

If you already installed and approved the signed extension, run this read-only check to verify that the
host and its embedded extension share a signing team. It checks the 1280 × 720 BGRA output endpoint and
verifies that AVFoundation can find the matching camera as a 30 fps source. The check does not install,
start, capture from or send frames to a camera.

```sh
OMS_LIVE_CAMERA_HOST="/Applications/OhMyShot.app" swift test --package-path Packages/OhMyShotLive --filter installedCameraHasTheSignedHostsOutputEndpoint
```

The standalone build and synthetic tests cannot verify installation, a real app's camera permission,
the system's client identity under the extension sandbox, or interoperability with a call app.
Before distributing a signed variant, test these on a Mac using a non-sensitive test pattern.

- Decline approval and confirm the app stays usable. Approve, restart if requested, and verify the
  camera appears in Zoom and Google Meet.
- Open both clients. Check black before starting, the correct program after starting, a private preview
  change with no visible effect and a deliberate scene switch visible in both clients.
- Hide or remove a source and verify its pixels disappear. Stop, quit and interrupt the sender separately.
  Confirm a viewer sees black and cannot recover a previous session's frame on restart.
- Close one viewer and confirm the other keeps working. Close the last viewer and stop output. Check
  that the extension's frame clock is idle. Uninstall and verify the device is absent after any required restart.
