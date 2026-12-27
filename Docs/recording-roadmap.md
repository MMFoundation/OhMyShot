# Live Production

[Issue #158](https://github.com/MMFoundation/OhMyShot/issues/158) tracks eleven requests for recording and broadcasting.
OhMyShot 0.13.0 adds **Live Production…** to the menu bar as a preview. The existing **Record Screen**,
**Record Audio** and post-production Studio editor keep their usual workflows.

## Try it without going live

1. Open **Live Production…** and use **Add Source › Image…**. Choose a test image.
2. Click **Cut** or press Command-Return. The image moves from **Preview** to **Program**. Only Program
   goes to a file, a stream or a virtual camera.
3. Click **Duplicate Scene**, then select a layer and use **Replace** to choose a different picture.
   Use **Position and Crop** to set the layer's size, position, opacity and crop. The upper layer in the
   list appears over lower layers. Eye buttons hide individual layers.
4. Turn on computer audio or microphone input if needed. Click **Record…** and choose a new MOV file.
   Click **Dissolve** to change the program gradually. The transition duration is adjustable.
5. Stop the recording and use **Show Recording** to locate it. Reopen the window to confirm your
   layouts and profiles were saved. Sources need to be selected again. Nothing goes live on launch.

## Inputs, privacy and audio

- The source picker lists displays, eligible windows and cameras. Display inputs exclude OhMyShot. A missing,
  hidden or closed window clears that input. Use **Replace** to reconnect it.
- In 0.13.1, manual screenshots can show the live desk and its Virtual Camera instructions. Keep private
  sources out of a screenshot you plan to share. The stream key and server sheets stay excluded, as do the
  desk and all its sheets in recordings, Instant Replay and automated screenshots.
- Layouts save layer geometry and opaque source IDs. They never restore a window by title or reuse a previous
  process ID. The captured media, window titles, file paths and selected devices stay out of the layout.
- To reuse a source in multiple scenes, choose it under **Add Source** or duplicate the scene. Hiding a layer
  keeps the input connected. Remove every reference, including the current program, to release it. Closing
  Live Production stops all sources and outputs. Sleep, screen lock and user switching also stop output.
- Audio is shared across scenes. Select inputs before starting output. Gain, stereo balance, mute and effects
  change the live mix immediately. A disconnected input can be reconnected. The meter next to **Audio Mixer**
  shows the combined level. Reduce gain if the mix clips even though the individual meters look safe.
- Each input has a noise gate, 4:1 compressor and three EQ bands at 160 Hz, 1.2 kHz and 5 kHz. **Bypass effects**
  leaves the gain, balance and mute controls in effect. The MOV contains the stereo mix. Use the existing
  Studio workflow if you need separate tracks for editing.

## Streaming

Open **Manage Profiles**. Choose the resolution, frame rate, video bitrate and H.264 encoder.
Use the [YouTube RTMPS](https://developers.google.com/youtube/data/live/guides/rtmps-ingestion) or
[Twitch](https://dev.twitch.tv/docs/video-broadcast/reference/ingest) preset, or enter a custom
URL such as `rtmps://example.org/live`. The server field accepts one application path component, with an
optional port. Leave it blank for local use. If recording is already running, **Go Live…** lets you set a server
without changing the current video format. Save the profile and choose **Go Live…** again to confirm.

Check the program, all enabled audio and the destination. **Go Live…** opens a confirmation sheet.
Enter the stream key there. Saving it is optional. Saved keys live in Keychain and are bound to both
the profile and the exact server. Duplicating a profile does not copy its key. **Forget Stream Key**
removes the saved credential. Use RTMPS when possible. Plain RTMP sends the key and media unencrypted
and requires an extra acknowledgement.

Local recording and streaming can start and stop independently. The footer shows connection state,
elapsed time, measured payload bitrate, reconnects and separate counters for missed render slots,
encoder drops and network drops. Stop the stream in the window or from the menu bar. A transient
connection failure triggers bounded retries. A rejected stream requires checking the destination and key.

Recordings use two-second movie fragments. A failed write is reported even if the stream is healthy.
An interruption before the first fragment finishes can leave an unplayable file. Never rely on an
incomplete movie as the only copy.

## Verification and remaining work

The following checks describe the implementation in source. Hardware, live accounts and system
extension approval have separate acceptance steps.

| Request | Verified locally | Still to check |
| --- | --- | --- |
| Live audio mixer | Independent levels, gain, balance, mute, clipping, clock drift and output timing with generated samples | Real devices and permission changes |
| Audio effects | Gate, compression, EQ response, bypass and per-input isolation | Listening test with real inputs |
| Multiple video sources | Layer order, crops, transparency, missing sources, two images and an isolated ScreenCaptureKit window at two sizes | Live camera and mixed-scale displays |
| Scene management | Create, rename, duplicate, switch, remove, persist and reopen without reconnecting | Physical display removal during capture |
| Studio Mode | Private preview and separate program verified in the monitor and a decoded MOV | Extended live operation |
| Scene transitions | Cuts, timed dissolves, shared sources and transitions in a saved movie | Drift during a long real-device session |
| Streaming profiles | Format, encoder, destination, duplicate isolation and credential binding with an in-memory secret store | Login Keychain prompts on a signed build |
| RTMP and RTMPS | Local receiver, authentication rejection, reconnection, cancellation, valid and invalid TLS chains in isolated tests | Private YouTube and Twitch sessions |
| Streaming statistics | Throughput measurement, connection state, queue pressure, drops and reconnects | Throttled real uplink |
| Simultaneous recording and streaming | Independent start and stop, decodable MOV and FLV, isolated file write failures | Long combined capture and network changes on hardware |
| Virtual camera | Bundled extension, signing and provisioning, source and sink, generated frames and stale-frame handling | Signed installation, approval, Zoom and Meet interoperability, sharing and removal |

The official app includes the camera from 0.13.1. It requires explicit installation, macOS approval and a separate start.
See [Virtual camera setup](virtual-camera.md) for the controls and acceptance checks. The [performance measurements](perf.md) for
ordinary recording do not establish the cost of Live Production.

## End-to-end checks on Apple silicon

On macOS 27.4, a test process captured one generated AppKit window with ScreenCaptureKit and combined
it with a still image. The filter was checked against the child process, window ID and unique test title.
All 129 frames of the 640 × 360, 24 fps MOV decoded. No private-preview color appeared in the 25 frames
before the cut. The dissolve produced 22 distinct intermediate levels. All 30 frames after source loss
showed a placeholder with no retained window pixels. This test covered one window and a still image on
one Mac. It bypassed the general source picker.

A local RTMP receiver decoded simultaneous video and stereo audio. Interrupting its connection left
a playable movie. Separate tests limited the writer process's file size to trigger a real write failure
without filling a disk. The stream encoder continued to produce decodable media. Under sustained load the
bounded queues can discard frames. Look at the drop counters during rehearsal.

The system TLS client established encrypted connections to the YouTube and Twitch presets without
sending application data. This only checks transport. Neither service received a stream key or media,
and authenticated end-to-end broadcasts remain unverified.

## Reproduce the offline checks

Run these from the repository root. The application check uses a temporary home, generated images and
an in-memory credential store. It never needs a stream key or a physical device.

```sh
swift test --package-path Packages/OhMyShotLive --jobs 2
Scripts/test-capture-delivery.sh --live-production
Scripts/build-camera.sh --check Debug
Scripts/build-camera.sh --check Release
```

To exercise the local RTMP receiver and the TLS rejection test, install FFmpeg with libx264 and
OpenSSL 3, then run the following in a terminal where both are on PATH.

```sh
OMSLIVE_TEST_INTEROP=1 swift test --package-path Packages/OhMyShotLive --jobs 2
```

The positive RTMPS integration check used a test-only loopback relay and a temporary trust anchor
limited to the test connection. Production connections use system certificate and host validation.
