# Recording and live production roadmap

[Issue #158](https://github.com/MMFoundation/OhMyShot/issues/158) tracks eleven requests for live production.
The order below reflects dependencies. No release dates have been set. The checkboxes describe work still to do.

Today, Record Screen can capture a display, a window or an area and add a camera overlay. You can select
computer audio and microphone input, monitor the microphone level and mute it during capture. Studio can
adjust separate audio tracks after recording. Voice Isolation processes the microphone after recording stops.

## 1. Audio controls for local recordings

Start here so each control can be tested in a saved file before sending sound to an audience.

- [ ] **Live mixer** — Give computer audio and microphone input separate meters, gain, mute and stereo balance.
  Test each input alone and both together. Muting one must leave the other audible.
- [ ] **Audio effects** — Offer an optional noise gate, gain, compressor and EQ per source. Include bypass
  and clipping indicators. Compare levels with and without effects and check that audio stays in sync.

## 2. Scenes and preview

Use a local recording to verify what a viewer would see. Keep the current one-source workflow available.

- [ ] **Multiple video sources** — Place a display, individual windows, a camera and still images on one canvas.
  Support cropping, layering and visibility. If a source disappears, show a placeholder without revealing another window.
- [ ] **Scene management** — Save, rename, duplicate and switch layouts. After a relaunch, confirm any missing
  or ambiguous sources before showing their pixels.
- [ ] **Studio Mode** — Keep a private preview separate from the live output. Editing the next scene should
  only change the recording when the operator chooses to switch. Distinguish this from the existing Studio editor.
- [ ] **Scene transitions** — Start with a cut and a timed dissolve. Check for blank frames, duplicate audio and
  drift when switching between two scenes that share a camera or microphone.

## 3. Streaming

Start with a private test destination. Going live must be an explicit action, with the destination visible
before starting and a stop control available throughout.

- [ ] **Streaming profiles** — Save the resolution, frame rate, bitrate, encoder and destination together.
  Keep stream keys in Keychain and out of exported profiles, project files and logs.
- [ ] **RTMP and RTMPS** — Publish the selected output to a custom server, then test private streams on
  YouTube and Twitch. Cover failed authentication, reconnect, cancellation and clean shutdown.
- [ ] **Streaming statistics** — Report elapsed time, measured bitrate, dropped frames and connection state.
  Test a throttled connection and distinguish network loss from frames dropped before encoding.
- [ ] **Simultaneous streaming and recording** — Let either output start and stop independently. Verify that a
  network outage leaves a playable local file and that a full disk leaves a healthy stream running.

## 4. Virtual camera

- [ ] **Virtual camera output** — Use the scene output from stage 2 as an optional macOS camera source for
  Zoom and Google Meet. Evaluate extension signing and user approval before shipping. Test installation,
  removal, camera sharing and the frame viewers see when the source is hidden or the app quits.

This last item can proceed independently of streaming. For each stage, test permission denial, display
changes and sleep, and compare idle CPU, memory and wakeups with the [existing measurements](perf.md).
