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

The eye marks the scene in **Preview**. The **Program** mark stays on the exact scene that was taken.
Editing that scene changes only Preview until the next **Cut** or **Dissolve**. When starting an output
after a dissolve, wait for the first fully switched picture. The record, camera and broadcast symbols
above Program show which outputs are active. The broadcast symbol appears only while video is being sent.

Minimizing the desk pauses monitor drawing. Inputs, recording, streaming and the virtual camera keep
running. Use **Live Production…** in the menu bar to bring the desk back, including while a stream
is starting. Use the separate stop commands to end only the output you choose.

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
  shows the combined peak in dBFS. Reduce gain if the mix clips even though the individual meters look safe.
- Each input has a noise gate, 4:1 compressor and three EQ bands at 160 Hz, 1.2 kHz and 5 kHz. **Bypass effects**
  leaves the gain, balance and mute controls in effect. The MOV contains the stereo mix. Use the existing
  Studio workflow if you need separate tracks for editing.

## Streaming

### Prepare the output

1. Open **Manage Profiles** and choose a resolution, frame rate, video bitrate and H.264 encoder.
   **Test Encoder** runs the selected format for two seconds using moving test pixels and silent stereo
   audio. It uses no capture devices, server, credential or file. The result measures local encoding.
   Rehearse with representative motion and check your uplink separately.
2. Choose [YouTube RTMPS](https://developers.google.com/youtube/data/live/guides/rtmps-ingestion),
   [Twitch](https://dev.twitch.tv/docs/video-broadcast/reference/ingest/) or a custom server such as
   `rtmps://example.org/live`. The address accepts a single application path and an optional port
   from 1 to 65535. Leave it blank for local recording. Put the key in the separate Go Live sheet.
3. Review **Program**, the microphone name, enabled audio and mute states, and the exact destination.
   A missing layer stays covered. If part of Program is missing, restore the source or explicitly
   acknowledge the covered picture. If an approved input changes before the first transmission,
   review the current inputs and confirm again. Losing a private Preview input does not change Program.
4. Enter the stream key or leave it blank to use a saved one. Use RTMPS when possible. Plain RTMP
   sends the key and media unencrypted and requires additional consent. **Cancel Stream Start** stops
   pending preparation, even if a Keychain dialog is still open.

The [YouTube H.264 table](https://support.google.com/youtube/answer/2853702?hl=en) and
[Twitch broadcasting guidelines](https://help.twitch.tv/s/article/broadcasting-guidelines?language=en_US)
inform the optional rate hints. Neither preset silently replaces your format or bitrate. The stream uses
an average video bitrate with a peak limit where supported, a two-second keyframe interval and explicit
SDR color information. Large or rapidly changing scenes can still exceed the selected average. Lower
the resolution or frame rate if the test loses frames, especially with a software encoder at 4K.

### Change a server or key

With a local movie or virtual camera running and the stream stopped, use **Manage Profiles › Edit Server…**
or **Edit Server…** in the confirmation sheet. This keeps the format and other outputs running. Confirm
the new destination with a fresh key or one already saved for that exact profile and server.

Saving the key is optional. The app waits for the server to accept publication before replacing a saved
value. A canceled or rejected start preserves the previous key. A Keychain write failure leaves the stream
running. **Forget Stream Key** waits for an earlier save and then removes the credential. Duplicating a
profile never copies its key.

### Monitor and stop

The desk and menu bar distinguish preparation, connection, waiting for video, live transmission,
recovery and stopping. **Live** requires the local transport to process a complete sync picture on
the current connection. Check the service's own dashboard for playback and ingest health.

Open **Streaming Statistics** in the footer for session and sending times, time to first video, local
payload bitrate, queue age, reconnects, server acknowledgements and separate audio and video loss.
**Copy Summary** includes technical counters only. The byte count acknowledged by the server can
include RTMP headers and control messages. A receiver that sends no acknowledgements shows a dash.

- A transient outage uses retry delays of 1, 2 and 4 seconds. After 60 seconds of steady media
  progress, a later outage gets a fresh retry budget. A receiver that keeps reading can be quiet.
  A stalled writer, lost connection or exhausted acknowledgement window has a bounded timeout.
- A new connection sends technical metadata, codec headers and a fresh keyframe. After a video drop
  on an existing connection, valid audio can continue while the video waits for a new keyframe.
- Select **Stop Streaming** in the window or menu bar. If the separate screen or audio recorder is
  running, right-click the recording timer for both Stop actions. The item stays accessible during
  output even if Settings normally hides it. The previous visibility preference returns afterward.
- Stop cuts off new capture for that output immediately. Already eligible media may finish sending
  on the accepted connection. No new connection is made during this drain. Closing, locking and sleep
  use the immediate privacy shutdown. Mute also drops late blocks captured before Unmute.
- Local recording and streaming stop independently. A busy recording writer has its own limited buffer
  pool. The desk distinguishes resource pressure from a source that needs to be reconnected.

Recordings use two-second movie fragments. A failed write is reported even if the stream is healthy.
An interruption before the first fragment finishes can leave an unplayable file. Never rely on an
incomplete movie as the only copy.

## Verification and remaining work

The following checks describe the implementation in source. Hardware, live accounts and system
extension approval have separate acceptance steps.

| Request | Verified locally | Still to check |
| --- | --- | --- |
| Live audio mixer | Generated audio, delay and clock skew, muted and straddling callbacks, decoded MOV and FLV | Real devices and permission changes |
| Audio effects | Gate, compression, EQ response, bypass and per-input isolation | Listening test with real inputs |
| Multiple video sources | Layer order, crops, transparency, missing sources, two images and an isolated ScreenCaptureKit window at two sizes | Live camera and mixed-scale displays |
| Scene management | Create, rename, duplicate, switch, remove, persist and reopen without reconnecting | Physical display removal during capture |
| Studio Mode | Private preview and separate program verified in the monitor and a decoded MOV | Extended live operation |
| Scene transitions | Cuts, timed dissolves, shared sources and transitions in a saved movie | Drift during a long real-device session |
| Streaming profiles | Local rehearsal, pending cancellation, server edits, accepted-only saves and delayed deletion with an in-memory store | Login Keychain prompts on a signed build |
| RTMP and RTMPS | Quiet and responsive receivers, credit windows, typed rejections, recovery and test-only TLS chains | Private YouTube and Twitch sessions |
| Streaming statistics | Local transport and acknowledgement counters, audio loss, reconnects and redacted summary | Throttled real uplink |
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

### Regression checks for the current source

On Apple silicon, a generated source published to a quiet Node-Media-Server 4.4.8 receiver across
four 45-second health intervals. The full 195-second run used one connection. The receiver counted
4,875 video frames and 9,141 AAC packets after the first video timestamp, with 40 ms and 22 ms maximum
spacing respectively. A matched FFmpeg control used one connection. A second, responsive Go receiver
also decoded the track configuration. The local TLS relay checked a valid temporary chain, an
untrusted chain and a trusted chain with the wrong host. The negative cases sent no application bytes.

The local timing fixtures vary read stalls and Stop boundaries. A single blocked video packet no longer
withholds the following 92 eligible audio packets. With the source lookup held for over 700 ms, a
post-Stop picture and tone appeared only on the other, still active output. Synthetic 4K tests exercise
a flat-to-detailed cut and validate the H.264 color properties in hardware and software. Short stress
tests can still overload a Mac. These observations do not establish sustained 4K60 performance.

## Reproduce the offline checks

Run these from the repository root. The application check uses a temporary home, generated images and
an in-memory credential store. It never needs a stream key or a physical device.

```sh
swift test --package-path Packages/OhMyShotLive --jobs 2
Scripts/test-capture-delivery.sh --live-production
Scripts/build-camera.sh --check Debug
Scripts/build-camera.sh --check Release
```

For full media checks use a Mac with both H.264 modes, FFmpeg with libx264, FFprobe and OpenSSL 3
on PATH. This runs both package configurations, menu tests and the application fixture.

```sh
Scripts/test-live-production.sh
```

For a focused run, `OMSLIVE_TEST_INTEROP=1` enables the FFmpeg, audio boundary and untrusted TLS tests.
Add `OMSLIVE_TEST_ENCODER_STRESS=1` separately for hardware and software 4K first-picture and cut
checks. The application fixture also recognizes `OMSLIVE_TEST_INTEROP=1` for three local broadcasts
with synthetic credential-store behavior.

```sh
OMSLIVE_TEST_INTEROP=1 swift test --package-path Packages/OhMyShotLive --jobs 2 --no-parallel
OMSLIVE_TEST_INTEROP=1 Scripts/test-capture-delivery.sh --live-production
```

The external receiver comparisons and the trusted RTMPS relay are separate integration checks.
Only the test connection uses the temporary trust anchor. Production connections use system
certificate and hostname validation. No public service account or Keychain entry is required.
