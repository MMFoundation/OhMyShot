# Releases and updates

OhMyShot is released on GitHub: each release carries a zip of the app and the Sparkle appcast that lists it. New
Release builds fetch that appcast through the website; the published 0.1.0 still fetches GitHub directly.
The first, 0.1.0, was released on 2026-11-03 from the
maintainer's Mac (its notarization waited 16 hours in Apple's queue). Releases are signed with the
maintainer's Developer ID (team DT6YQU64FF, since 2026-11-02) and notarized; `Scripts/release.sh` stops before it builds
anything on a Mac without the certificate or notarytool's credentials, and `Scripts/release.sh --dry-run` runs the rest
of it with the Mac's own development identity. The release workflow runs the same script on GitHub Actions for a pushed
tag, and CI builds every push to main the way it does (Releasing from CI, below).

## How the app updates

- Release builds check `https://www.ohmyshot.org/updates/appcast`. The website Worker streams the original signed
  GitHub appcast unchanged. Its `/updates/download/v<version>/OhMyShot-<version>.zip` endpoint streams the archive,
  including byte-range requests, so neither request redirects the user's Mac to GitHub. The app retries transport
  failures once through GitHub directly. Only report an error if the retry also fails. A download can continue
  without a second prompt only when both signed feeds identify the same version, build, archive URL, byte count
  and EdDSA signature. A different enclosure needs fresh consent. Never retry a cancellation, offline condition,
  signature failure or validation failure on another source.
- Deploy the companion website change **before shipping this app**. The update routes have no new secrets or storage
  dependencies. This removes the user's direct GitHub dependency; Cloudflare's international network is not a mainland
  CDN SLA. Check the feed and a complete archive download on mainland networks without VPN before release. A dedicated
  mainland/Hong Kong mirror can replace this transport later without weakening Sparkle verification.
- Signed-feed recovery expiration is disabled, so a prolonged outage never allows unsigned metadata.
- The signed appcast and every archive retain EdDSA verification (`SURequireSignedFeed`, `SUVerifyUpdateBeforeExtraction`).
  Never rewrite a signed feed at the proxy. Release publishing stays the same; no second upload is necessary.
- The system background activity scheduler checks every six hours (± one hour). Enabling checks also checks at launch
  unless the last check was less than 4.5 hours ago. Automatic checks remain on by default and can be disabled in Settings.
- The menu bar arrow, the first menu entry and Settings › General show the pending version. A version saved on
  disk is a hint. Only a live Sparkle offer can start a download. A scheduled check holds its original reply while
  capture, recording, live production, editing, onboarding or a modal window prevents showing the reminder.
- A modeless window offers **Download Update**, **Remind Me Tomorrow** and **Skip This Version**. It shows the
  installed and offered versions, download size when known, and expandable release notes from the signed feed.
  It takes no keyboard focus on automatic presentation. Closing the offer is equivalent to reminding tomorrow.
  The 24-hour reminder interval is measured from presentation or explicit dismissal. Background polling does
  not extend it. Skipping suppresses that build. A manual check can still find it.
- Download Update replies to the existing session directly. The same window shows progress and Cancel, then
  preparation, then **Install and Relaunch** and **Install on Quit**. Closing a download cancels it. Closing
  the ready window leaves installation for normal quit. Reopening through the menu or Settings focuses the
  existing transfer. Busy work disables immediate relaunch. Becoming idle only reenables that choice.
- Sparkle retains responsibility for feed and archive validation, extraction, installation, and its standard
  dialogs for special updates, errors and the up-to-date result.
- Debug builds have no production feed. `ohmyshot-dev://debug/updates-preview` shows a **simulated** 0.2.0 menu reminder
  and the Unreleased notes for visual QA. An empty Unreleased section shows the installed release instead.
  Use `ohmyshot-dev://debug/updates-reminder-preview` to expand the simulated reminder’s bundled notes.
  Neither preview checks for updates or starts a download.

### Local update interaction checks

Run `Scripts/test-capture-delivery.sh --updates` on a Mac. Add `--no-build` to reuse a current Debug build.
The check links the app’s own code into a temporary host and serves an ephemeral signed feed on loopback.
It exercises the real deferred offer, single-click download request, cancellation, snooze, skip bookkeeping,
and restart decisions without installing a release or using production signing material.

### Mainland distribution acceptance

Before signing, `Scripts/release.sh` validates the built Release app with `Scripts/check-release-updater.py`,
including CI's `--build-only` run. It checks the processed feed URL, release identity and version/build, public key,
signed-feed enforcement, archive verification and disabled unsigned-feed recovery. After packaging it checks the
actual ZIP again; the CI publish job repeats the ZIP check immediately before creating the GitHub release. A missing
or legacy GitHub updater stops publication. `python3 -B -m unittest discover -s Scripts/tests -p 'test_release_updater.py'`
exercises valid packages, the legacy feed, missing/weakened signature settings and mismatched artifacts.

The website's `/download` and both installation guides must use the website's own download route, including when
release lookup fails. A GitHub redirect is a failure, even if it works on the maintainer's connection. The published 0.1.0
archive still has a GitHub `SUFeedURL`; changing the website cannot change that installed binary. Publish a higher
version/build containing the website updater before mainland promotion. Users of 0.1.0 who cannot reach GitHub need
one manual download from the website to migrate; do not overwrite the signed 0.1.0 asset in place.

Run `python3 Scripts/check-distribution.py` on a mainland Mac with VPN/TUN disabled. It checks both home pages,
refuses external download redirects, downloads the website's disk image and the complete updater archive, checks
range responses, verifies the signed feed and archive against `Config/Info.plist`'s public key, checks that the
image is notarized and stapled and holds the archive's very app, and inspects the updater settings inside both
downloaded apps. It needs Xcode's Swift compiler and Python 3, no private key or
Keychain access. Results and files go to `build/distribution-check/` (or `--output <directory>`). A legacy app or
external redirect makes it exit nonzero. HTTP proxies are bypassed; a system VPN/TUN must be disabled separately.

Record ISP, city, date and the report for China Telecom, Unicom and Mobile. An overseas `loc` in the diagnostic is
not mainland evidence. A successful transport check is not proof of installation: on a disposable copy of an older
website-updater release, accept a signed newer update, restart and confirm the installed build and permissions.
Do not use the working Dev app for that replacement. If mainland site reachability fails, arrange a measured
mainland/Hong Kong origin or CDN with the site maintainer and repeat these checks before promotion.

### First signed release through Publish: remaining acceptance

The CI trials exercised build, signing, notarization, and artifact upload with publishing disabled. They did **not**
exercise Publish end to end. The pre-publication updater checks alone cannot establish that the public website
download and Sparkle transport serve the release just built. The older post-publish GitHub check also cannot detect
a stale website download, a mismatched website cache, or an incorrect updater inside a public archive.

After the first real publication, `release.yml` now calls `verify-release.yml` with the version, build, and SHA-256
of the exact ZIP validated before upload. This independent job has only `contents: read`, no signing secrets, and
never publishes, modifies a release, installs an app, or accesses the Keychain. It runs `check-distribution.py` with
all three expectations. Success requires:

- The website's signed latest feed names the expected version and build (a different newer release also fails).
- The feed and its complete archive pass Ed25519 verification against the repository's public key.
- The website's Sparkle archive route returns the complete ZIP whose SHA-256 matches the original signed build
  artifact. `/download` returns that version's `OhMyShot-<version>.dmg`, stapled and accepted by Gatekeeper as
  notarized, whose app has the same main executable (and so the same code signature) as the ZIP's. Every redirect
  stays on the HTTPS website hosts.
- The apps in the ZIP and the disk image pass the shared release-updater policy, including identity, version/build,
  feed, public key, signature enforcement, and disabled unsigned-feed recovery. Byte-range responses also match the
  verified archive.

The workflow retries up to three times, 20 seconds apart, for publication/cache propagation, preserving each
attempt's JSON report, log, and signed feed as a run artifact. A verification failure happens **after** publication;
it does not roll back, replace, or republish anything. Investigate the failed check, then rerun **Verify release
distribution** from Actions with the same three expectations. Do not rerun the Release workflow to retry this check:
its already-released preflight skips the build/publish jobs. The verification-only workflow can also be run locally
on a Mac after downloading the original CI build artifact (or using the original locally signed release ZIP):

```sh
# Example values: set these to the real release, not the checkout's possibly older Base.xcconfig.
VERSION=0.2.0
BUILD=2
SIGNED_ZIP="build/release/$VERSION/archives/OhMyShot-$VERSION.zip"
DIGEST=$(shasum -a 256 "$SIGNED_ZIP" | cut -d' ' -f1)
python3 -I Scripts/check-distribution.py --version "$VERSION" --build "$BUILD" \
  --sha256 "$DIGEST" --output "build/distribution-check/$VERSION-attempt-1"
```

Use the original build artifact's digest, not one computed from the public website being tested. All three
expectations must be supplied together; omitting all three retains the mainland diagnostic mode. Keep the report
and original release run URL as acceptance evidence. A passing hosted run proves public artifact parity, not
mainland reachability, Developer ID/notarization validation, or successful installation: retain the signing job's
evidence and perform the mainland and disposable-install checks above. The first real Publish run and this public
verification remain unproven until that release actually happens; adding or testing this verifier does not close
that operational acceptance item.

`python3 -B -m unittest discover -s Scripts/tests -p 'test_*.py' -v` exercises this offline. On macOS it creates a
throwaway key and uses the real CryptoKit verifier to test signed fixtures, stale versions/builds, archive/hash
mismatches, tampered signatures, weakened updater settings, partial responses, bad ranges, and failed reruns. It
never contacts production endpoints or uses a production private key. CI runs these before a real release is needed.

### The post-update window

`CHANGELOG.md` is bundled in the signed application. On the first launch with this feature, and once per higher build
number afterwards, What’s New opens with the exact installed version's section. The menu's What’s New… reopens it.
Translations live in `App/ReleaseNotes-<language>.md` (`zh-Hans`, `zh-Hant`, `ja`, `es`, `fr`), with the same
`## [<version>]` sections as CHANGELOG.md. When releasing, move each translated Unreleased section under the release
version too. The app reads its selected language's matching version, falling back to CHANGELOG.md when missing;
it never substitutes a different version's notes. English remains the source of truth.
Notes work offline and don't execute HTML or JavaScript. Headings, paragraphs, bullet lists, inline Markdown (bold,
italic, links, inline code), and fenced code blocks are supported. Other Markdown constructs stay readable as text.
Version History lets readers revisit earlier bundled releases without a network request. Keep previous versions
in newest-first order and use a date like `## [1.2.0] - 2026-12-29` for the localized date in the header and menu.
A single opening heading becomes the title. In a list, a complete bold opening sentence such as
`- **Faster capture.** Start from the menu bar.` becomes a short heading above its explanation. Keep multi-section
headings with their respective changes. The pre-install preview uses the same layout with links disabled.

The header includes a small native illustration of an area capture. To change the picture inside the capture,
add a `ReleaseBanner` image set to `App/Assets.xcassets`. macOS signs it with the app. Use a landscape image
around 5:3 with the subject near the center. The title and version sit beside the picture.

## The signing key

The EdDSA key was made on 2026-10-20 with Sparkle's `generate_keys --account ohmyshot` and lives in the login keychain
of the maintainer's Mac, account `ohmyshot`. Keep a backup of it somewhere safe and offline: without it, no copy of the
app already installed can ever be updated again (a new key needs a new app, or a release signed with both).

- Back it up: `build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account ohmyshot -x <file>`
- Put it on another Mac: `generate_keys --account ohmyshot -f <file>`
- See the public key: `generate_keys --account ohmyshot -p` (it must match `SUPublicEDKey`)

The tools are Sparkle's, in the package's artifacts once the project has resolved its packages (any build does).

## One-time setup for releases

1. A Developer ID Application certificate in the login keychain (Apple Developer Program, Certificates, Developer ID
   Application). `security find-identity -v -p codesigning` lists it. The app is built with the development team in
   `Config/Signing.local.xcconfig` and signed again with Developer ID, so that file stays as it is (changing its team
   would cost the Dev app its Screen Recording permission).
2. notarytool's credentials in the keychain, under the profile name the script uses:
   `xcrun notarytool store-credentials OhMyShot --apple-id <apple id> --team-id DT6YQU64FF`. It asks for an
   app-specific password (account.apple.com › Sign-In and Security › App-Specific Passwords, in the form
   `abcd-efgh-ijkl-mnop`); the account's own password gets "HTTP status code: 401. Invalid credentials".
3. The Sparkle key (above).
4. `gh` signed in to an account that can make releases on MMFoundation/OhMyShot.

## The package versions

The generated project uses the Xcode pins in `Config/Package.resolved`. Bootstrap copies them into a new project.
Release builds always use the committed pins with `-onlyUsePackageVersionsFromResolvedFile`. The VLM package
separately pins the upstream MLX checkout in `Packages/OhMyShotVLM/Package.resolved`. Bootstrap resolves that
file with `--only-use-versions-from-resolved-file` and verifies the reviewed MLX revision before preparing its
local copy. Both graphs must agree on shared dependencies. `Scripts/acknowledgments.py --check` verifies
package versions and the third-party notices against the actual sources used by the build.

To change a package's version, change it (in a package's `Package.swift`, in `project.yml`, or with Xcode's File ›
Packages › Update to Latest Package Versions). Bring the packages' own files along with `swift package resolve` (or
`update`) with `--package-path Packages/OhMyShotKit` and `Packages/OhMyShotVLM`,
build, copy the project's file back, and make the notices again (step 3 below):

```sh
cp OhMyShot.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved Config/Package.resolved
```

Its `originHash` differs from one checkout to another, and Xcode doesn't hold that against it. On 2026-11-02 a fresh
resolve with another checkout's hash checked out exactly the versions in the file, an older one than the newest
allowed included, and a version outside a package's requirements stopped the build.

## Making a release

1. Raise `MARKETING_VERSION` (what people see, such as 0.2.0) and `CURRENT_PROJECT_VERSION` (a whole number that Sparkle
   compares: it has to be higher than every build in the feed) in `Config/Base.xcconfig`.
2. Move CHANGELOG.md's Unreleased entries under `## [<version>] - <date>`. That section becomes the release notes in
   Sparkle's window and on the release page.
3. Make the notices again after a build (`Scripts/build.sh Release`): `python3 -I Scripts/acknowledgments.py` writes
   `App/Acknowledgments.md` (Settings › About › Acknowledgments…) from the licenses of the packages the app is built
   with, which ask for their notices to go with every copy. It stops at a package it doesn't know (add it to `PACKAGES`
   in the script) and at a checkout of another version than the one resolved; the unit tests fail while a resolved
   package has no notice of its version.
4. Commit, then run `Scripts/release.sh`. With nothing uncommitted, it:
   - fetches the current appcast and stops if its build number isn't higher than the feed's,
   - builds the Release app for Apple silicon (every target, the packages' too), stripped and without the debugging
     entitlement (`get-task-allow`) that a development identity adds, with the package versions in
     `Config/Package.resolved` and `Packages/OhMyShotVLM/Package.resolved`, using Xcode’s compilation cache in `build/CompilationCache.noindex`
     (Releasing from CI › The caches), and stops if the notices don't match them,
   - signs every piece again with Developer ID from the inside out, as Sparkle's documentation does: Sparkle's XPC
     services, Autoupdate, Updater.app, and framework (they come signed ad hoc), the private frameworks, the text reader, the MCP tool, the Share extension,
     then the app, each with the hardened runtime, a secure timestamp, and its own entitlements,
   - stops if any piece of code in the app isn't signed with Developer ID and the hardened runtime, or can still be
     debugged,
   - notarizes it, staples the ticket, and checks that Gatekeeper takes it as notarized. It uploads again (up to three
     times) when an upload is cut off, and waits out Apple's queue however long it is, asking once a minute and again
     after a failed asking: notarytool's own `--wait` stops at the first network error. A new team's first
     notarization took 18 hours, and 0.1.0's, the day after, 16; later ones are minutes as a rule,
   - zips it to `build/release/<version>/archives/OhMyShot-<version>.zip`,
   - puts it in the installer disk image, `build/release/<version>/OhMyShot-<version>.dmg` (The installer disk image,
     below), and notarizes and staples that too,
   - and writes the release notes and the signed appcast beside the zip, keeping the versions the feed had. The appcast
     is written to `appcast.xml` by name: `generate_appcast` otherwise names it after the app's `SUFeedURL`, which
     since the website updater ends in `appcast`, and 0.2.0's first run stopped there.
5. Try the zip on a Mac (or a user account) that has an older release: Check for Updates… should offer it, install it,
   and relaunch, with Screen Recording still allowed.
6. Publish with the `gh release create …` line the script prints last. The release gets the zip, the disk image, and
   `appcast.xml`, so the feed URL (the latest release's `appcast.xml`) moves to it. A release marked as a pre-release
   isn't "latest", so its appcast isn't the feed.

`Scripts/release.sh --dry-run` does step 4 with this Mac's Apple Development identity and without a timestamp, and
doesn't notarize, into `build/release/<version>-dry-run/`; without a `## [<version>]` section its notes are Unreleased's.
Don't publish what it makes. (An archive and an export for Developer ID were tried first and dropped: `xcodebuild
archive` puts the MLX bundle where the script that copies its Metal library may not read, and a generic destination
builds the packages for Intel as well.) So did the build for `arch=arm64` until 2026-11-05: `ARCHS = arm64` in
`Config/Base.xcconfig` is the app's targets' alone, and the packages' targets took Release's `arm64 x86_64`, so every
release compiled MLX and the rest for Intel too, half of all its compiling, for an app that links none of it. The script
now gives `ARCHS=arm64` to every target.

`Scripts/release.sh --check` verifies a three-part version, a positive build number, the working tree,
the tag, the changelog section and every build number in the existing appcast. It also checks for
untracked inputs under App, Config, Extensions, Helpers, Packages, Scripts and Tools/dmg. With
`--publish` it checks GitHub access. Network errors and malformed feeds stop the release. Only a new
distribution with no published feed should use `--first-release`, which permits an HTTP 404.
CI runs `Scripts/release.sh --build-only` for the build, notices and updater checks without distribution signing.

Both command-line Release builds use `Config/ReleaseBuild.xcconfig` for the app, the packages and the helpers.
Keep the complete application bundle together. The MCP executable, share extension and text reader resolve
their private frameworks from the containing app. Moving individual executables out of the app will break them.

The local package in `Packages/OhMyShotKit/Sources/Package.swift` provides the Studio and OCR frameworks
and their small support libraries. The parent package links the capture code, Studio windows and other UI
only into the app. The headless CLI can still render with the app closed. The release script checks the build
log for missing Swift module dependencies so an incomplete target graph fails CI even if it happens to link.

Run `Scripts/bootstrap.sh` before opening the project in Xcode. It prepares the same local packages used by
`Scripts/build.sh` and `Scripts/release.sh --build-only`. XcodeGen's post-generation step removes duplicate
folder references for local Swift packages. Otherwise Xcode can open a source directory as a folder before
loading its package and report a missing product. The script checks the project graph before writing it.
The IDE shows all local packages under Package Dependencies. To check the IDE path, clean the build folder,
build OhMyShot for My Mac and inspect both Resolve Packages and Build under Reports.

OMSPixels and OMSProcessSupport are explicit dynamic products of OhMyShotSupport. The app embeds one copy
of each. The share extension handles incoming files and skips App Intents extraction. The app keeps extraction
enabled. `Scripts/tests/test_app_intents.py` compares every declared action and automatic shortcut with the
metadata inside the built application.

MLX 0.32.3 uses C++17 spellings in five generated headers for an older Metal dialect. Bootstrap exports the
pinned Git tree and both submodules from `build/SourcePackages/MLXSource`, then applies the reviewed patches
under `Scripts/patches` to a temporary copy. It updates only changed files in the ignored directory
`Packages/Generated/mlx-swift`. The Xcode manifest beside the model sources links that package directly.
The standalone test and verification package keeps the original upstream dependency.

The Metal patch supplies assertion messages, uses template specialization and preserves constant conditions.
The Xcode patch removes a missing exclude, uses Swift’s caller isolation for MLX task locals and avoids an unused
binding. Xcode treats this dependency as local, so the patch limits the exception for 64-to-32-bit conversion
diagnostics to upstream Cmlx C++ files. The project keeps its Swift and Metal diagnostics. When updating MLX,
review both patches and the revision in `Scripts/pack-mlx-kernels.py`. After building, run
`python3 -BI -m unittest discover -s Scripts/tests -p test_pack_mlx_kernels.py`. The test compiles all kernels
with C++17 extensions treated as errors and compares the AIR output with upstream at the same source path.

For Release the script also reads the generated C++ kernel strings, compresses them as one LZMA stream
and verifies the decoded bytes. A separate Clang file overlay in `build/Generated/MLX` applies to Cmlx alone.
The reader decodes the text once on first use. Standalone SwiftPM builds use MLX's original sources.
To reproduce the packaged size, run `Scripts/release.sh --build-only`. Its final size includes both tools,
the share extension, bundled resources, private frameworks and local signatures.

`Scripts/compact-frameworks.py` removes Swift import files from the embedded copies of the private OMS
frameworks after linking. The staged release gets signed in the usual inside-out sequence. A local build
uses Xcode's selected identity or ad hoc signing again for the changed frameworks and the app. It verifies
the copy before replacing the build product. The original compiler products and Debug builds keep their
modules. See the [size and validation results](perf.md#installed-size).

## The installer disk image

`Scripts/make-dmg.sh` makes `OhMyShot-<version>.dmg` from an app that is already built and signed: a release's
(`build/release/<version>/OhMyShot.app`, with no arguments), or any other given as its first argument, such as a dry
run's or `build/Build/Products/Release/OhMyShot.app`. The image opens as a window with the app beside the Applications
folder (DESIGN.md, Installer Disk Image). Since 0.2.0, `Scripts/release.sh` makes it of the app it has just stapled,
into `build/release/<version>/` beside the app rather than in `archives/` (where `generate_appcast` would take it for
a second update of the version), and notarizes and staples it; the release workflow publishes it with the zip. The
feed carries the zip, which Sparkle updates from and which stays whatever becomes of the image. The website's
`/download` and its download buttons serve the image, and `Scripts/check-distribution.py` checks that it is the
release's, notarized, and holds the zip's app.

- `Tools/dmg/installer.swift` draws the window's picture (`.background/background.tiff`, at 1× and 2× in one file) and
  writes the `.DS_Store` that lays the window out, from the same numbers. Finder is never scripted, so the script needs
  no window server and no Automation permission, and both files are the same bytes on every run. The `.DS_Store` names
  the picture by its path on a volume called `OhMyShot`; mounted beside another volume of that name (`OhMyShot 1`),
  Finder still found it (macOS 27.0.1).
- The image is HFS+, compressed with LZMA (`ULMO`: 12.5 MB for the 39 MB app, where zlib made 18.7 MB and LZFSE 17.0),
  and is made read-write first, only to set the custom-icon flag on the volume's root, which is what makes Finder show
  `.VolumeIcon.icns` (the app's own `AppIcon.icns`). `hdiutil makehybrid` would need no mount, but it writes empty
  Finder information on every file, and the app's signature no longer verifies.
- It signs the image with the Developer ID Application certificate when there is one (`SIGNING_KEYCHAIN` as for a
  release) and says so when there is none. Then it reads back what it made: the image's checksums, the signature of
  the app inside, the link to Applications, and the window's three files.
- It does not notarize; `Scripts/release.sh` does, as it does the app, then staples the image and checks that it reads
  as notarized. By hand: `xcrun notarytool submit <dmg> --keychain-profile OhMyShot --wait`, then
  `xcrun stapler staple <dmg>`. 0.2.0's image, made after its release from the published zip's app, was accepted in
  under a minute on 2026-11-19, and `spctl --assess --type open --context context:primary-signature` took it as
  "Notarized Developer ID".

After changing the picture or the layout, open the image and look at the window in Light and in Dark: Finder draws
the names in black in both, which is why the ground under them is light. A Finder with View › Show Path Bar on covers
the window's last 28 pt with it; nothing is drawn there.

## Releasing from CI

`.github/workflows/release.yml` does steps 4 and 6 on GitHub Actions, with credentials from the repository's secrets in
place of the login keychain. Steps 1–3 stay the same: commit them, push, then push the tag:

```sh
git tag v0.2.0 && git push origin v0.2.0
```

A tag that isn't `v` + `MARKETING_VERSION` stops the run, and a version that's already released (`gh release create` by
hand pushes its tag too) is left alone. Actions › Release › Run workflow runs it by hand: on a branch, the release makes
the tag at that commit; with "Publish" off, it builds, signs, and notarizes, and keeps only the artifact, which is the
way to do step 5 before the feed moves (pushing the tag afterwards builds it again). Only a version not yet released can
be built: the script stops when the version's tag is on another commit. So the workflow was first tried on 2026-11-04,
after 0.1.0, on a throwaway branch that raised the version to 0.1.1 (build 2) with a section in CHANGELOG.md: the hosted
`xcode-27` runner built, signed, and notarized it (accepted within minutes) in 17 minutes, and its appcast kept 0.1.0.
The workflow as it is now was tried the same way on 2026-11-05 (The times, below).

It runs four jobs, each after the one before:

| Job | Runs on | What it does |
| --- | --- | --- |
| Preflight | Linux, seconds | `Scripts/release.sh --check` (nothing uncommitted, the tag, the section in CHANGELOG.md, the feed's build number, and gh when publishing), and that the secrets are set |
| Build, sign, and notarize | a Mac (The runner, below) | `Scripts/release.sh`, from CI's compilation cache, keeping `build/release/<version>/` as the run's artifact |
| Publish | Linux | `gh release create` with the artifact's zip, disk image, appcast, and notes, then checks that the feed lists the build and serves that very zip |
| Verify public distribution | macOS, public key only | Reusable `verify-release.yml`: pins the website's disk image, its Sparkle archive, and the signed feed to the version, build, and original ZIP hash; retains reports and can be rerun independently |

So a release that can't be made stops before a Mac is involved: the two runs that failed on 2026-11-04 (the secrets not
yet set, then a tag on another commit) each took a minute on the Mac, and would stop in Preflight now. Only Publish can
write to the repository (`contents: write`); the Mac's job, which runs the packages' build and holds the signing keys,
can only read it.

The Mac's job selects Xcode and installs the Metal Toolchain and XcodeGen where they're missing
(`.github/actions/xcode`, which CI shares), restores the caches (below), imports the Developer ID identity into a
keychain of its own, and runs `Scripts/release.sh` with these, which the script takes in place of the login keychain
whenever they're set (its header lists them):

| Variable | Instead of |
| --- | --- |
| `SIGNING_KEYCHAIN` | the keychain search list: the identity is taken from that keychain alone (`codesign --keychain`) |
| `CAMERA_HOST_PROFILE` | path to the Developer ID provisioning profile for the host, required for a signed release |
| `NOTARY_KEY`, `NOTARY_KEY_ID`, `NOTARY_ISSUER` | the keychain profile: notarytool's `--key`, `--key-id`, `--issuer` |
| `SPARKLE_KEY_FILE` | the keychain account `ohmyshot`: `generate_appcast --ed-key-file` |

A checkout in CI has no project of its own, so its package versions are the committed ones (The package versions,
above). The app comes out of a CI build signed ad hoc (it has no `Signing.local.xcconfig`), and the script signs every
piece again as on the Mac. This was checked on 2026-11-02 with a dry run in a checkout without that file: each piece's
entitlements came out as in 0.1.0 (the app: microphone and camera; the Share extension: the sandbox and its Share Inbox
exception, with the bundle identifier filled in; the rest: none), and nothing could be debugged. The script also stops
when the appcast leaves the zip unsigned, as `generate_appcast` does (with only a warning) when the Sparkle key isn't
the one `SUPublicEDKey` names.

The run keeps `build/release/<version>/` as the artifact `OhMyShot-<version>`, without the unzipped app (an artifact
loses its links and permissions; the zip has it): the zip, the disk image, the appcast, the notes, `build.log`,
`notarization.txt` and `notarization-dmg.txt`, and their `-log.json` when Apple refused one. Its keychain and key files are deleted when it ends, however it ends.
A hosted job stops after six hours (`timeout-minutes: 360`, the most GitHub allows). When Apple's queue is longer, the
submission still ends at Apple, but the app it was made of goes with the job: re-run it, which builds and submits again.

### CI and the caches

`.github/workflows/ci.yml` builds every push to main that changes more than Markdown and `Docs/` (and runs by hand from
Actions › CI): `Scripts/release.sh --build-only`, a release's build without distribution signing, so a commit that a release
couldn't build, or whose notices don't match its packages, shows at once. A push while a build runs waits for it. The
build keeps two caches, which the release workflow restores:

- `build/SourcePackages`, the Xcode and MLX checkouts, keyed by the Xcode and VLM lockfiles.
- `build/CompilationCache.noindex`, Xcode's compilation cache (`COMPILATION_CACHE_ENABLE_CACHING`), saved under each
  commit, and restored from the latest one made with the same Xcode build. A compile whose inputs (its sources, the
  modules it imports, its flags, the compiler) are those of one in the cache is replayed instead of run, and comes out
  the same: on 2026-11-05 a build from scratch and one replayed from the cache made byte for byte the same executables,
  once unsigned (only the Share extension's `Assets.car` differed, as it does between any two builds). A changed
  comment in OMSCore compiles OMSCore again and nothing else; a change to what a module declares compiles the modules
  that import it as well. `COMPILATION_CACHE_LIMIT_SIZE=2G` bounds it on disk; GitHub keeps about 290 MB of it a build.

A tag's run can read main's caches (GitHub lets every branch and tag restore the default branch's) but not save to them,
and only a push or a run by hand can save to main's (a pull request can't), so the release workflow only restores.
GitHub drops a cache that nothing has read for 7 days: after a week without a build of main, the next build starts cold.
The cache key names the runner's kind, so a Mac of our own (The runner, below) doesn't take what a hosted one compiled.

### The times

On the hosted `xcode-27` runner, for 0.1.1 on a throwaway branch, as on 2026-11-04:

| | 2026-11-04 | 2026-11-05 |
| --- | --- | --- |
| The release, to the artifact | 17 min 55 s | 4 min 1 s, CI having built the same code; 4 min 38 s with OMSCore changed since |
| Its build (`xcodebuild`) | 15 min 31 s | 89 s, every compile from the cache; 124 s, OMSCore compiled again; 5 min 33 s with no cache |
| Notarization | 1 min | 1 min |
| A release that can't be made | a minute, on the Mac | about 10 s, in Preflight |

Half of the old build was the packages compiled for Intel too (Making a release, above). What's left of a build replayed
from the cache is what no cache skips: planning the explicit modules, scanning the C++ for its headers, the asset
catalogs, MLX's Metal kernels, and linking. Publish wasn't timed (the trials didn't publish); it's a download and an
upload of 15 MB. A release with no cache at all would take about 8 minutes.

### The tests

CI runs the same offline script checks and permission-free Swift suites on pull requests, pushes to main
and manual runs. `python3 -I Scripts/ci-swift-tests.py` checks the test report for missing suites, skips
and failures. The main branch build runs the distribution checks separately.

Run `Scripts/test.sh --no-parallel` on a physical Mac for all three packages. Keep the desktop unlocked
through the window tests. Quick Look runs an AppKit event loop, so Swift Build hosts the native
keyboard and mouse tests in a separate target. Check the summary for each target and count skipped
tests separately. The opt-in capture and OCR checks are described in [the performance log](perf.md)
and [the OCR notes](ocr.md). Run
`Scripts/test-capture-delivery.sh` for the application target's synthetic delivery check. It uses a
private pasteboard and a temporary history directory.

For changes to the launcher, Settings, onboarding or recovery notices, render the native windows
and read their accessibility trees in all six languages and both appearances. Each combination gets
a temporary home and an isolated preferences domain. The check leaves global shortcuts and the installed
app alone. The PNGs come from AppKit’s offscreen views, which can omit sidebar material or draw a
shortcut label twice. Check the matching accessibility report and the actual window before reporting
a missing or duplicate control.

```sh
OMS_INTERFACE_SNAPSHOTS="$PWD/build/ui-review/final" Scripts/test-capture-delivery.sh --interface
Scripts/test-capture-delivery.sh --capture-routing --no-build
Scripts/test-capture-delivery.sh --upload --no-build
Scripts/test-capture-delivery.sh --recording --no-build
Scripts/test-capture-delivery.sh --text --no-build
```

The two `capture-launcher-*.png` images show just the capture cards and tool rows for the READMEs.
The other PNGs have matching JSON reports. Check the minimum widths in French and Spanish and the
nonactivating Copy Again notice. Verify spoken feedback separately with VoiceOver.

To check streaming recognition, translation before Stop and the timing of saved captions on macOS 26
or later, use a Mac with these voices, speech models and translation languages installed. The optional
fixtures use synthesized speech and never open a microphone. Omit either variable to test one direction.

```sh
mkdir -p build/captions
say -v Samantha -r 145 -o build/captions/en.aiff "The blue bicycle is parked near the train station. The next train leaves at seven thirty. Thank you for listening."
say -v Tingting -r 155 -o build/captions/zh.aiff "蓝色的自行车停在火车站旁边。下一班火车将在七点半出发。谢谢大家收听。"
OMS_CAPTION_SPEECH_FIXTURE="$PWD/build/captions/en.aiff" \
OMS_CAPTION_CHINESE_FIXTURE="$PWD/build/captions/zh.aiff" \
Scripts/test-capture-delivery.sh --recording
```

To exercise the narrow toolbars and capture the Replay panel’s own test windows, run the following
from the project root. The extended Replay cases use simulated permission states.

```sh
OMS_INPLACE_PREVIEW_DIR="$PWD/build/ui-review/annotation" \
OMS_REPLAY_PREVIEW_DIR="$PWD/build/ui-review/replay" OMS_REPLAY_PREVIEW_EXTENDED=1 \
swift test --package-path Packages/OhMyShotKit --no-parallel \
  --filter 'InPlaceAnnotationTests|QuickAccessFocusTests|ReplayPanelPreviewTests'
```

On Apple silicon, run `Scripts/test-pin-annotation.sh` to check the Annotate menu on clipboard,
file and capture pins, plus opening a shared picture. It also runs the Annotate from Clipboard
shortcut handler directly with PNG data, a second picture as TIFF and a file URL. The check keeps
the editor open past the crash interval reported in [#165](https://github.com/MMFoundation/OhMyShot/issues/165)
and verifies the picture and scale. It uses Release optimizations, a private pasteboard and a temporary
home for each case. Pass `--no-build` to reuse a current local Release build.

The package tests were tried on GitHub's
macOS runners, which are virtual machines, on 2026-11-05: the VLM package's passed (in 4½ minutes), but much of
OhMyShotKit's needs a Mac. Vision's text recognition failed in 9 OCR tests (`e5rtError("e5rt_e5_compiler_compile call
failed")`), as did Live Text in a pin (PinViewTests) and a studio export's colors (StudioExportTests), and the recording
tests (GIFMakerTests first) and those of the next target hung until stopped. Run hardware-dependent
checks separately on a Mac with the required devices and permissions.

### The runners

CI uses [GetMac](https://getmac.io/docs/github-runners/getting-started) for Swift and sampling checks on
main, including manual runs. All other macOS jobs use [Namespace runner profiles](https://namespace.so/docs/solutions/github-actions).
The Linux preflight, publication and ClickUp jobs continue to use GitHub-hosted Ubuntu.

| Job | Runner | Capabilities |
| --- | --- | --- |
| Swift and sampling checks on main | `getmac` | Fresh Mac for each job, no GitHub Actions cache access or signing secrets |
| Swift and sampling checks on pull requests and manual runs outside main | `namespace-profile-ohmyshot-tests` | Restricted access, no persistent cache volumes, no GitHub Actions cache access or signing secrets |
| CI Build on main and manual runs | `namespace-profile-ohmyshot-build` | Restores and updates the package and compilation caches |
| Build, sign, and notarize | `namespace-profile-ohmyshot-build` by default | Restores CI caches and uses a temporary signing keychain |
| Verify release distribution | Same profile as the release, in a fresh job | Uses the public key, without signing secrets or repository writes |

Both Namespace profiles use Apple silicon Macs with 6 vCPUs and 14 GB of RAM. The shared Xcode action selects
`/Applications/Xcode_27.2.app` by default, falls back to the runner's selected Xcode if that version
is absent, and checks for the macOS 27 SDK or later. An explicit Xcode path must exist.
Only full app builds install the Metal toolchain and XcodeGen.

Keep the Namespace test profile at [Restricted access](https://namespace.so/docs/solutions/github-actions/runner-controls/access-levels)
with Cache Volumes off. On both providers the test job checks out without persisted credentials. Its
[`cache-mode: none`](https://docs.github.com/en/actions/reference/workflows-and-actions/dependency-caching#controlling-cache-access-with-cache-mode)
also disables access through the GitHub cache token. Review changes to workflows from forks before
approving them. A pull request can change the workflow file itself.

For a release, the manual `runner` input takes precedence over the repository variable `RELEASE_RUNNER`.
Use the full label of a trusted Namespace macOS profile. Empty labels, labels outside
`namespace-profile-*` and the test profile fall back to `namespace-profile-ohmyshot-build`.
The release forwards the override to distribution verification. Re-enter the same override if you run
**Verify release distribution** separately. To try a changed workflow, run it from the updated branch.
Re-running an earlier job uses the workflow from its original commit.

### The secrets

Repository secrets (Settings › Secrets and variables › Actions), by name:

| Secret | What it holds |
| --- | --- |
| `DEVELOPER_ID_P12_BASE64` | the Developer ID Application certificate with its private key, as a .p12, in base64 |
| `DEVELOPER_ID_P12_PASSWORD` | the .p12's password |
| `CAMERA_HOST_PROFILE_BASE64` | base64 of the Developer ID host profile for `io.github.fzlzjerry.ohmyshot`, with System Extension installation |
| `KEYCHAIN_PASSWORD` | a random password for the job's keychain (without it, each run makes one) |
| `NOTARY_KEY_P8_BASE64` | the App Store Connect API key, the `AuthKey_<key ID>.p8` file, in base64 |
| `NOTARY_KEY_ID` | that key's ID |
| `NOTARY_ISSUER_ID` | the issuer ID shown above the team keys (an individual key has none: leave it unset) |
| `SPARKLE_PRIVATE_KEY` | the Sparkle EdDSA private key, as `generate_keys -x` exports it |

Releases starting with 0.13.1 bundle the macOS camera extension. When changing the Developer ID certificate,
export a matching Developer ID profile for the host with System Extension enabled. Use
`base64 -i /path/to/host.provisionprofile | gh secret set CAMERA_HOST_PROFILE_BASE64` to update the repository
secret. Never commit a provisioning profile. A test or build-only job compiles the standalone camera without
any release credentials. The distribution job checks the team, certificate, entitlement and expiry, signs the
sandboxed extension first, then signs the host with its profile. The camera uses a team-prefixed app group.
Verify the result with `python3 -I Scripts/camera-project.py --verify /path/to/OhMyShot.app --distribution`.

To add the other secrets with `gh` from the repository's folder (`gh secret set NAME` with nothing on its input asks for the value):

1. The Developer ID identity. In Keychain Access › login › My Certificates, select only "Developer ID Application: …
   (DT6YQU64FF)", File › Export Items…, as Personal Information Exchange (.p12), with a new password. (`security export
   -t identities` would export every identity in the keychain.) Then:

   ```sh
   base64 -i DeveloperID.p12 | gh secret set DEVELOPER_ID_P12_BASE64 --repo MMFoundation/OhMyShot
   gh secret set DEVELOPER_ID_P12_PASSWORD --repo MMFoundation/OhMyShot
   openssl rand -base64 32 | gh secret set KEYCHAIN_PASSWORD --repo MMFoundation/OhMyShot
   rm DeveloperID.p12
   ```

2. The App Store Connect API key: App Store Connect › Users and Access › Integrations › App Store Connect API › Team
   Keys (the Developer role is enough to notarize). Its .p8 can be downloaded only once; keep it somewhere safe,
   outside the repository. It can be tried first: `xcrun notarytool history --key <file> --key-id <key ID> --issuer
   <issuer ID>`. Then:

   ```sh
   base64 -i AuthKey_<key ID>.p8 | gh secret set NOTARY_KEY_P8_BASE64 --repo MMFoundation/OhMyShot
   gh secret set NOTARY_KEY_ID --repo MMFoundation/OhMyShot --body <key ID>
   gh secret set NOTARY_ISSUER_ID --repo MMFoundation/OhMyShot --body <issuer ID>
   ```

3. The Sparkle key (it signs every update from then on, so it's the secret to guard most):

   ```sh
   build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account ohmyshot -x sparkle-private-key
   gh secret set SPARKLE_PRIVATE_KEY --repo MMFoundation/OhMyShot < sparkle-private-key
   rm sparkle-private-key
   ```

The optional `RELEASE_RUNNER` selects a trusted Namespace macOS profile for release and verification.
The optional `RELEASE_XCODE` sets the Xcode version or path for all macOS jobs. Its default is `27.2`.

## Trying the updater without a release

A Debug build can be pointed at a feed served from this Mac. Make a feed with a made-up newer version:

```sh
mkdir -p /tmp/feed/work /tmp/feed/archives
ditto build/Build/Products/Release/OhMyShot.app /tmp/feed/work/OhMyShot.app
# a higher version, and the keys that make generate_appcast sign the feed
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion 2" -c "Set :CFBundleShortVersionString 0.1.1" \
  /tmp/feed/work/OhMyShot.app/Contents/Info.plist
# by its hash: a Mac can have two identities of the same name
IDENTITY=$(security find-identity -v -p codesigning | awk '/"Apple Development: /{print $2; exit}')
codesign -f -s "$IDENTITY" --preserve-metadata=identifier,entitlements,flags,runtime /tmp/feed/work/OhMyShot.app
(cd /tmp/feed/work && ditto -c -k --sequesterRsrc --keepParent OhMyShot.app ../archives/OhMyShot-0.1.1.zip)
build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast --account ohmyshot \
  --download-url-prefix http://127.0.0.1:19020/ --maximum-deltas 0 /tmp/feed/archives
python3 -m http.server 19020 --bind 127.0.0.1 --directory /tmp/feed/archives
```

(A Release build made since 2026-10-20 already has `SURequireSignedFeed` in its Info.plist, which is what makes
`generate_appcast` sign the appcast.) Then:

| Hook | What it does |
| --- | --- |
| `ohmyshot-dev://debug/updates-start?feed=<url>` | The updater against that feed (default `http://127.0.0.1:19020/appcast.xml`); a version found always waits in the menu |
| `debug/updates-check` | A look, as the scheduled check does, without skipping a recent one |
| `debug/updates-schedule?on=1` | The six-hour background activity on (`on=0` off) |
| `debug/updates-state` | Logs the waiting version, the last look, and the menu's title |
| `debug/updates-render` | Settings › General behind the wallpaper, as `updates-general.png` in the debug snapshots |
| `debug/updates-stop` | No updater, as before |

Never choose the waiting version in the Dev app's menu: installing it would replace the Dev app with the made-up one.
The logs are in the `updates` category: `/usr/bin/log show --last 2m --predicate 'subsystem == "io.github.fzlzjerry.ohmyshot.dev" AND category == "updates"'`.
A feed changed after it was signed is refused ("The update feed is improperly signed"); this was tried on 2026-10-20.

## Homebrew

Homebrew's own casks only take apps that pass Gatekeeper, so OhMyShot can go there once its releases are notarized.
Homebrew no longer has `--no-quarantine`, so a cask of an app that isn't notarized, in a tap of our own, would still
need Open Anyway in System Settings › Privacy & Security on first launch. A cask for when there is a notarized release:

```ruby
cask "ohmyshot" do
  version "0.1.0"
  sha256 "…" # shasum -a 256 OhMyShot-0.1.0.zip

  url "https://github.com/MMFoundation/OhMyShot/releases/download/v#{version}/OhMyShot-#{version}.zip"
  name "OhMyShot"
  desc "Screenshots, recordings, annotation, and on-device OCR"
  homepage "https://github.com/MMFoundation/OhMyShot"

  livecheck do
    url "https://github.com/MMFoundation/OhMyShot/releases/latest/download/appcast.xml"
    strategy :sparkle, &:short_version
  end

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: ">= :sequoia"

  app "OhMyShot.app"

  zap trash: [
    "~/Library/Application Support/io.github.fzlzjerry.ohmyshot",
    "~/Library/Caches/io.github.fzlzjerry.ohmyshot",
    "~/Library/Preferences/io.github.fzlzjerry.ohmyshot.plist",
  ]
end
```
