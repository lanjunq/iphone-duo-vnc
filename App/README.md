# Unfold — iOS app (project and target DuoVNC)

The iPhone app: SwiftUI host list + a UIKit session screen (Metal framebuffer, trackpad-style pointer,
loupe, toolbar, secure password entry). Everything that does not need UIKit lives in the Swift package
(`Sources/DuoVNCKit`, `Sources/DuoVNCSession`) and is unit-tested with `scripts/test.sh`.

Status: builds with Xcode 27.2 and runs in the iPhone Duo simulator and on a real iPhone Duo.

## Files

| File | What |
|---|---|
| `DuoVNCApp.swift` | `@main` SwiftUI app |
| `AppModel.swift` | saved hosts (`HostStore` JSON in Application Support) + passwords (`KeychainStore`) + desktop previews (`PreviewStore` in the Caches of the App Group shared with the widgets, spec/home-preview.md), the widgets' `WidgetSnapshot`; `AppSettings` (every setting's key and default, registered at launch) and `SessionSettings` |
| `HostListView.swift` | home screen (title Unfold): saved Macs, the navigation stack every pre-session page is pushed onto, connect + `HostPolicy` warn/block alerts, launch-time auto-connect (`AutoConnect`) |
| `HostEditView.swift` | add / edit a Mac (pushed form): paste, 附近的 Mac, a fingerprint brought by a link |
| `NearbyMacBrowser.swift` | 附近的 Mac: `NWBrowser` for `_rfb._tcp` while the add page is open, DNS-SD resolve of a pick, Tailscale-name mapping (`NearbyMacs`) |
| `SettingsView.swift` | settings, 使用方法, 关于, 开源许可 (bundled `LICENSE` and `THIRD_PARTY_NOTICES.md`) |
| `SystemPasteboard.swift` | `PhonePasteboard` over `UIPasteboard.general`, local only: where text copied on the Mac goes |
| `DebugLaunch.swift` | Debug and Profile only: every launch hook (arguments and environment variables) is read here: sample hosts, open-a-page, seed-a-test-host, auto-connect, orientation, layout log, self test, perf taps, gesture script |
| `SessionScreen.swift` | `UIViewControllerRepresentable` wrapper |
| `SessionViewController.swift` | session screen: view tree, layout, toolbar, hardware keyboard, loading overlay, TOFU alert |
| `PointerInputController.swift` | pointer input: recognizers, gesture routing, `PointerEngine` → `SessionController`, viewport, cursor, loupe, zoom badge, haptics; the test drivers' way into it |
| `OneFingerTouchRecognizer.swift` | forwards the raw one-finger touch stream (location + timestamp) to `PointerEngine`, which classifies it |
| `MultiFingerTouchRecognizer.swift` | forwards the stream of three or more fingers (count, centroid, timestamp) to `PointerEngine`, which recognizes swipes |
| `GestureScriptPlayer.swift` | Debug only: plays a scripted touch timeline into the gesture handlers, for `scripts/gesture-regression.sh` |
| `FramebufferMetalView.swift` | MTKView renderer, shader compiled at runtime from a string |
| `CursorOverlayView.swift`, `LoupeView.swift`, `ConnectionHUDView.swift` | overlays |
| `StatsOverlayView.swift` | the stats overlay (设置 > 显示性能数据): draws `SessionStats` rows and `StatsHistory` curves, refreshed twice a second, never takes touches |
| `GlassKey.swift`, `KeyStripView.swift` | session controls as system Liquid Glass keys: the toolbar and category row (`GlassKeyContainer`), the key strip above the soft keyboard |
| `KeyInputView.swift`, `SecureEntryViewController.swift`, `DictationViewController.swift`, `EntrySheetButtons.swift` | soft keyboard responder; password / 验证码 sheet; 口述 sheet (a draft dictated, typed or pasted, sent as key presses); the button row both sheets share |
| `DuoHardware.swift` | the only file using the iOS 27.1 reserved-region and hinge API (`reservedRegions(kind:options:)`, `UIHingeInteraction`): occlusions on every iPhone, the fold only on a screen that reports one |
| `DeviceOwnerAuthenticator.swift` | the Face ID / passcode check (LocalAuthentication) before 密码 types the saved Mac password |
| `SessionPictureInPicture.swift` | experiment, only in builds with `EXPERIMENTS` (设置 > 试验：切到后台时画中画, off by default): feeds scaled frames to an `AVSampleBufferDisplayLayer` behind the Metal view and keeps the session open while the system PiP window is up; its events (supported, started or failed, a heartbeat a minute, closed, back to the app, fallback to disconnect) go to the picture diagnostics; Debug and Profile `DUOVNC_PIP_SIMULATE=1` shows that layer in a corner instead, since the simulator has no PiP |
| `MacSoundOutput.swift` | experiment, only in builds with `EXPERIMENTS` (编辑页 > 播放 Mac 的声音, off by default, spec/sound.md): turns sound on for a session, plays it with `SoundPlayer` while it plays, the toasts when the start limit holds it back, and where the start history is kept |
| `AudioSessionOwner.swift` | only in builds with `EXPERIMENTS`: the one place that sets and releases the audio session; Picture in Picture and the Mac's sound claim it |
| `NetworkMonitor.swift` | NWPathMonitor → reconnect when the network comes back |
| `WidgetGallery.swift` | Debug and Profile only: the widgets' views at widget sizes in light and dark, for screenshots (`-DuoVNCPage widgets`, `widgets-dark`) |
| `PrivacyInfo.xcprivacy` (and `../Widget/PrivacyInfo.xcprivacy`) | privacy manifests: no tracking, no collected data; the app declares UserDefaults (`CA92.1`, its own defaults only) and system boot time (`35F9.1`, `systemUptime` for intervals inside the app); the widget calls no required reason API. Add a category here when new code calls one (Apple's list: UserDefaults, `systemUptime` / `mach_absolute_time`, file timestamps, disk space, active keyboards) |
| `Base.xcconfig`, `Signing.xcconfig.example` | bundle id (`DUOVNC_BUNDLE_ID`, from which the widget's id and the App Group follow) + optional signing settings |
| `../Widget/` | the `UnfoldWidget` extension (spec/widgets.md): `UnfoldWidgets.swift` (widgets, configuration, timeline), `MacWidgetViews.swift` (views, also compiled into the app for the gallery); links only `DuoVNCKit` and reads the App Group the app writes |

`project.yml` (repo root) is the XcodeGen spec; `DuoVNC.xcodeproj` and `App/Info.plist` are generated
and gitignored.

## One-time setup

1. Xcode 27.1 or later, with its license accepted and first launch finished
   (`sudo xcodebuild -license accept && sudo xcodebuild -runFirstLaunch`), and
   [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
2. Apple ID in Xcode: Xcode > Settings > Accounts > + > Apple Account. A free Apple ID gets a
   "Personal Team"; a paid Developer Program account gets a normal team.
3. Team ID: `cp App/Signing.xcconfig.example App/Signing.xcconfig` and set `DEVELOPMENT_TEAM`.
   - Free: `defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier` prints the `teamID` of
     the Personal Team once the Apple ID is signed in.
   - Paid: developer.apple.com > Account > Membership details.
   - If the team reports that the bundle identifier is unavailable, set your own
     `DUOVNC_BUNDLE_ID` in Signing.xcconfig (the widget extension and the App Group follow it).
4. The phone: connect it with a cable and tap Trust. Then enable Settings > Privacy & Security >
   Developer Mode (the phone restarts and asks once more after unlocking).

## Build, install, launch

```sh
zsh scripts/install-device.sh
```

The script generates the Xcode project, builds the `Experimental` configuration (see "Experiments"
below) for the connected phone, signs, and installs. The phone must be unlocked. `DUOVNC_CONFIG=Release`
installs the App Store build instead. Things that go wrong:

- "Developer Mode disabled": see step 4 above.
- Install fails with `0xe8008012` ("This provisioning profile cannot be installed on this device"):
  the build was made for a generic destination, so the phone is not in the profile. The script avoids
  this by building with `-destination id=<device>`.
- The app is installed but will not open: with a free Apple ID, trust the developer once on the phone
  in Settings > General > VPN & Device Management.
- A free profile expires after 7 days. Run the script again; saved hosts and Keychain passwords survive.

Simulator (no signing; demo mode works offline):

```sh
xcodegen generate
xcodebuild -project DuoVNC.xcodeproj -scheme DuoVNC -destination 'platform=iOS Simulator,name=iPhone Duo' \
  -derivedDataPath build/DerivedData build
xcrun simctl boot "iPhone Duo"
xcrun simctl install booted build/DerivedData/Build/Products/Debug-iphonesimulator/DuoVNC.app
xcrun simctl launch booted com.lanjunq.duovnc -DuoVNCDemo
```

With several agents or worktrees, give each its own simulator: `zsh scripts/sim.sh boot` creates (once)
and boots an iPhone Duo simulator named after the worktree and prints its UDID; use that instead of
`booted`. `zsh scripts/screenshot-matrix.sh` shoots every fold posture × orientation × screen into one
labelled overview image (usage at the top of the script).

Two more launch arguments (Debug and Profile builds only) serve those scripts: `-DuoVNCOrientation portrait|landscape` asks
for that interface orientation (simctl cannot rotate the simulator), and `-DuoVNCLayoutLog` prints each
distinct session layout (bounds, scale, safe area, fold and camera regions, desktop and toolbar frames)
to stdout, which `simctl launch --stdout=<file>` captures. Debug and Profile builds also write every distinct layout
line to the unified log, so a run started by the iOS Simulator control tool (which passes no launch
arguments) can be read back with `xcrun simctl spawn <simulator> log show --last 5m --predicate
'eventMessage CONTAINS "DuoVNC layout"'`.

Screenshots of the pages before a session (Debug and Profile builds only): `-DuoVNCSampleHosts 0|1|3`
shows example hosts from a scratch file and an in-memory keychain (real data untouched), `-DuoVNCSamplePreviews N`
gives the first N of them a desktop preview of the demo desktop, `-DuoVNCPage
home|settings|add|edit|help|about|licenses|widgets|widgets-dark` opens that page (`widgets`, `widgets-dark`: the widget gallery), and `-DuoVNCPageAddress <address>` prefills the
address on `add`. `DUOVNC_OPEN_URL` (environment, with the `SIMCTL_CHILD_` prefix) hands an `unfold://` link
or a file path (a `.vncloc`) to the app's link handler as if the system had opened the app with it (`xcrun
simctl openurl` works too, but iOS first asks "Open in Unfold?", which only a tap answers);
`DUOVNC_NEARBY_DENIED=1` shows 附近的 Mac as without local network access, which the simulator never asks for. To try the launch-time auto-connect against
`rfbmock`, launch once with
`DUOVNC_SEED_HOST`, `DUOVNC_SEED_PORT` and `DUOVNC_SEED_VNC_PASS` (with the `SIMCTL_CHILD_` prefix): it replaces
the saved hosts with that one test host and stores its password; later cold launches connect by themselves
while 设置 > 打开时连接上次的 Mac is on. These hooks, `-DuoVNCDemo`, `-DuoVNCPerfTaps`, `DUOVNC_AUTO_*`,
`DUOVNC_OPEN_URL` and `DUOVNC_GESTURE_SCRIPT` keep the auto-connect out of the way.

Debug and Profile builds can also connect straight to a server without touching the screen, which is useful in the
simulator: launch with the environment variables `DUOVNC_AUTO_HOST`, `DUOVNC_AUTO_USER`,
`DUOVNC_AUTO_PASS` and optionally `DUOVNC_AUTO_KEY` (the pinned key fingerprint), each prefixed with
`SIMCTL_CHILD_` when passed through `simctl launch`. `DUOVNC_AUTO_VNC_PASS` instead of USER/PASS logs
in with a VNC password; `DUOVNC_AUTO_PORT` overrides 5900.

Picture in Picture (设置 > 试验：切到后台时画中画) needs a real phone: the simulator reports no PiP support.
In Debug and Profile builds, `DUOVNC_PIP_SIMULATE=1` (with `SIMCTL_CHILD_`, and the setting on, for example
`xcrun simctl spawn <simulator> defaults write com.lanjunq.duovnc experimentPictureInPicture -bool YES`)
stands in for it: the frames meant for PiP show in a yellow-framed corner of the session, and going to the
background keeps the session as if PiP had started, so the kept connection and the release of held input
can be checked against `rfbmock`.

Input oracle (checking gestures without screenshots): `rfbmock` serves the demo desktop over TCP and
appends every pointer and key event it receives to a JSONL file; `scripts/oracle.sh` wires it to the
simulator and checks the log.

```sh
zsh scripts/oracle.sh up               # Debug build, this worktree's simulator, rfbmock on a free local port, app auto-connects
N=$(zsh scripts/oracle.sh mark)        # log position before the gesture
# ...inject a gesture (tap, swipe, two-finger tap)...
zsh scripts/oracle.sh check --from $N clicks 1   # or: moves-only, no-buttons, no-keys, clicks 2, right-click, drag
zsh scripts/oracle.sh summary --from $N          # the reduced sequence (moves merged, press/release, keys)
zsh scripts/oracle.sh down
```

`ORACLE_SIM` picks another simulator by name; the port is no longer fixed (`ORACLE_PORT` is gone),
`up` prints it. From `up` to `down` the worktree's simulator is claimed: `gesture-regression.sh`,
`perf.sh sim`, `screenshot-matrix.sh` and the two `background-*.sh` checks in the same worktree refuse
to start until `down` (one run per
worktree at a time; the shared steps live in `scripts/lib.sh`). Standalone server: `swift run rfbmock
serve [--port N] [--events PATH] [--bind ADDR]` (binds 127.0.0.1 unless told otherwise; set `RFBMOCK_VNC_PASSWORD` to
require a VNC password, or `RFBMOCK_MAC_USER` and `RFBMOCK_MAC_PASSWORD` to require a Mac account login,
security type 30 over a toy Diffie-Hellman group, which the app's `DUOVNC_AUTO_USER` / `DUOVNC_AUTO_PASS` use; `--mac-auth 33`
makes it type 33 as on macOS, with a key made per process whose fingerprint the "serving" line prints, for an
`unfold://add?…&fp=` link). `--stall-greeting MS`, `--stall-login MS` and `--stall-picture MS` pause every
connection before the version line, the login result and the first picture, to look at the app's
loading stages (正在连接, 正在登录, 正在载入画面); Debug and Profile builds log each change of that status as
`DuoVNC overlay` lines. `--image PNG` serves that picture as the desktop instead of the demo desktop (for screen recordings; repeat it
and each left click or Return shows the next picture). `--cursor-before-picture` answers each connection's first update request with
only the cursor shape, and `--black-after-idle MS` gives a connection opened MS or more after the last
one ended (and the first) a black picture that stays black unless the client wrote its setup together
with ClientInit, as macOS Screen Sharing does when freshly started (docs/macos-screen-sharing-notes.md;
rfbmock greets as a standard server, so the app sends its setup late there and the fallback is exercised); `zsh scripts/background-return.sh` runs the app against each
and checks, by screenshot, that the desktop really appears after connecting and again after the app went
to the background and came back, with no tap (exit 0 = PASS; about two minutes with the build).
`--mac-copy-every S` simulates a copy on the Mac every S seconds ("rfbmock copy 1", ...); with the app
connected, `xcrun simctl pbpaste <udid>` shows it arriving on the simulator's pasteboard. Every
build logs the picture's life cycle (status changes, repeated full requests, draws the GPU refused) to
the unified log under subsystem `com.lanjunq.duovnc`, category `Picture`.

Picture diagnostics on the phone: every build, Release included, also keeps the last 500 picture events
(connections and why they started and ended, each update's pixel count and whether the next request is
for the whole picture, picture status, overlay changes, textures, skipped or failed draws, background
and foreground, and the Picture in Picture experiment's events) in `Library/Application Support/DuoVNC/picture-diagnostics.log` in the app's container,
with no host names, addresses, user names, picture content or typed text. After a black screen on the
phone, connect it (cable, or paired over the network), unlock it, and run

```sh
zsh scripts/pull-diagnostics.sh        # copies it to local/diagnostics/picture-<time>.log and prints the tail
```

(`DUOVNC_DEVICE=<udid>` picks another phone; it uses `xcrun devicectl device copy from` on the app data
container, so the installed build must come from this Mac.) To see what a real server sends a new
connection, `rfbprobe <host> --env-file .test-account.env --trace --sessions 2 --gap 1` prints every update
of two connections in a row (`--full-after S` and `--move-after S` add a full request or a pointer move;
`--late-setup` or `--setup-delay S` reproduce the black first picture on a freshly started server, see
`rfbprobe --help` for the other knobs).
`rfbprobe <host> --env-file .test-account.env --study 32,16,32q --phase 8 --rate-mbit 20` measures what
the server sends in other pixel formats (one line per update with bytes and timing, switching formats
mid-session, optionally over a simulated slower link); `rfbprobe --zrle-emulate shot.png` estimates the
same on any picture with a server-like ZRLE encoder, and `rfbprobe --decode-bench shot.png` times the app's
ZRLE decoder on it in each pixel format.
`oracle.sh` alone still needs someone to inject the touches (for example the
Claude iOS Simulator control tool, which needs the owner's one-time approval per simulator).

Gesture regression (no screen, no touch injection, one command; run it after changing gestures, input
or the layout):

```sh
zsh scripts/gesture-regression.sh      # about 2 minutes with the build; exit 0 = every scenario PASS
GESTURE_NO_BUILD=1 GESTURE_VERBOSE=1 zsh scripts/gesture-regression.sh   # reuse the build, show every check
```

It boots the worktree's simulator, builds the Debug app, starts `rfbmock` on a free port, and launches
the app with `DUOVNC_GESTURE_SCRIPT` pointing at a touch timeline expanded from
`scripts/gesture-scenarios.json`. The app's gesture-script player (`App/GestureScriptPlayer.swift`,
Debug only) plays each scenario at real speed into the same entry points the recognizers use (the
one-finger and multi-finger streams into `PointerEngine`; the two-finger tap, scroll and pinch handlers via stand-in
recognizers), after the same pointer-area filter, and taps toolbar, category-row and key-strip keys
through `UIControl` actions. Clipboard markers on the wire delimit each scenario, so `rfbmock gestures check` checks
every scenario's own slice of the log, prints PASS / FAIL with the reduced events of failures, and
exits non-zero if any failed. Not covered: UIKit touch delivery and the arbitration between
recognizers (for example the one-finger recognizer giving way when a second finger lands). To add a
scenario, add an entry (name, touch steps, expected checks) to the JSON file; the step and check
vocabulary is documented in `Sources/RFBMockOracle/GestureRegression.swift` and `GestureChecks.swift`.

## Interface text

The source text is English; Chinese (zh-Hans) is a translation in a String Catalog. Which target owns
which text, and the punctuation rules, are in spec/README.md ("界面文案"). To add or change a string:

- App (`App/*.swift`): SwiftUI literals (`Text("Add Mac")`, `Button("Save")`, `.navigationTitle("…")`) are
  localized as they are; text in a `String` (UIKit labels, alerts, toasts, `model.errorMessage`) is
  `String(localized: "…")`, and so is a SwiftUI argument typed `String` rather than `LocalizedStringKey`
  (`LabeledContent(_:value:)`). Catalog: `App/Localizable.xcstrings`. A string that must not be translated
  (a number, an address) is `Text(verbatim:)`.
- Package (`Sources/DuoVNCKit`, `Sources/DuoVNCSession`): `String(localized: "…", bundle: .module)`.
  Catalogs: `Localizable.xcstrings` next to the sources. Interpolate numbers that can reach 1000 as a
  `String` (`\(String(n))`), or they are formatted as "1,000". Package tests see the English text.
- Widget extension (`Widget/`): as in the app; catalog `Widget/Localizable.xcstrings`.
  `Widget/MacWidgetViews.swift` is also compiled into the app, so its strings are in both catalogs.
- Info.plist usage descriptions: English in `project.yml`, Chinese in `App/InfoPlist.xcstrings`.
- Siri phrases of the App Shortcuts (`App/AppLinkInbox.swift`): `App/AppShortcuts.xcstrings`. The key is the
  first English phrase; the zh-Hans value is a `stringSet` listing the Chinese phrases, each with
  `${applicationName}`. App Intents parameter summaries (`Summary("Connect to \(\.$mac)")`) land in
  `Localizable` with a `${mac}` placeholder the Chinese must keep.

Then `zsh scripts/build-app.sh Debug` (it ends with `scripts/check-strings.sh`). New keys are reported as
missing: `zsh scripts/check-strings.sh --sync` adds them to the right catalog, then write each zh-Hans
`value` with `"state" : "translated"` (in Xcode's catalog editor or in the JSON). An interpolation becomes a
format specifier in the key (`%@` for text, `%lld` for an integer); the Chinese must use the same ones
(`%1$lld`, `%2$lld` to reorder). The check fails on a missing or untranslated key, mismatched specifiers,
a key no longer used, and Chinese left in a Swift string literal. Command-line builds do not update the
catalogs by themselves; Xcode's editor does when the project is open.

## Experiments

Experiments (now: Picture in Picture, the Mac's sound) are compiled only with the condition `EXPERIMENTS`, which the `Debug`,
`Profile` and `Experimental` configurations set and `Release` (the App Store build) does not
(spec/demo-and-tools.md). `Experimental` is Release plus `EXPERIMENTS`; `scripts/install-device.sh` uses it.
To add an experiment:

1. Wrap its app-side code in `#if EXPERIMENTS … #endif`: whole files under `App/`, every call site, and its
   row in `SettingsView`. Package code (`Sources/`) stays unconditional, so `scripts/test.sh` covers it.
2. Put its settings key and default under `#if EXPERIMENTS` too, and make its `SessionSettings` value plain
   `false` without it (see `pictureInPicture` in `AppModel.swift`), so a value an experimental build
   stored never applies to a Release build.
3. Info.plist keys it needs go in the `postBuildScripts` step of `project.yml`, never in `info.properties`.
4. Add its markers to `RELEASE_FORBIDDEN` and `EXPERIMENT_MARKERS` in `scripts/archive-appstore.sh`, then run
   `zsh scripts/archive-appstore.sh check` (Release must not contain them) and `… check Experimental`
   (it must).

## App Store build

`scripts/archive-appstore.sh` archives the Release configuration with the build number set to the commit
count, checks the archive (no `UIBackgroundModes`, no experiment or launch-hook strings, both privacy
manifests, app and widget versions equal, iPhone only, iOS 26.0, icon without alpha) and exports an .ipa
for App Store Connect. `check` needs no account (unsigned archive); `archive` needs a paid team in
`App/Signing.xcconfig` and runs on a clean main; `--upload` needs an App Store Connect API key in the
environment. Submitting for review is done by hand.

```sh
zsh scripts/archive-appstore.sh check              # anywhere, no account
zsh scripts/archive-appstore.sh archive            # signed archive + checks + build/export/*.ipa
```

## Performance (tap-to-picture latency)

The `Profile` build configuration is Release optimization plus the launch hooks above (compilation
condition `TESTHOOKS`); `Release` has none of them. Signposts on the input-to-picture path (touch,
input sent, receive and decode, texture upload, draw, GPU; all named in
`Sources/RFBBase/PerfSignposts.swift`) are in every build and show up in Instruments' os_signpost
instrument. `scripts/perf.sh` records them with `xctrace` and prints count / p50 / p95 / max per stage
plus the end-to-end time from a click leaving the app to the next frame drawn:

```sh
zsh scripts/perf.sh sim                    # worktree simulator + rfbmock; the app taps 10 times itself
zsh scripts/perf.sh device --host <mac-address> [--device <udid>] [--env-file .test-account.env]
zsh scripts/perf.sh report build/perf/<run>.trace
```

The device run needs the phone unlocked and connected; tap the screen a few times while it records,
or pass `--taps N` to let the app click at its cursor (`-DuoVNCPerfTaps N`). Simulator numbers only
check the tooling. Measure on the phone.

For a quick look without Instruments, turn on 设置 > 显示性能数据: the session shows a small panel with
one number per row (frame rate, input to picture, the three stages, traffic), curves of the last
minute and a verdict (spec/performance-overlay.md). In the simulator,
launching with `-showsPerformanceStats YES` (a UserDefaults argument, any build) turns it on for that launch.

## Using it with a Mac

1. On the Mac: System Settings > General > Sharing > Screen Sharing on. Allow the account you will
   log in with. Optionally set a "VNC viewers may control screen with password".
2. On the Duo: Tailscale connected. Add a host with the Mac's Tailscale address (or
   its MagicDNS name), login method "Mac 账号" with the macOS short user name and password. To skip the
   typing, run this on the Mac (nothing to install; it only reads, see the comment at its top):

   ```sh
   zsh scripts/unfold-qr.sh          # --invert on a light terminal, --help for the options
   ```

   It prints a QR code and the same `unfold://add?…` link (Tailscale name, port, user, computer name and
   the Mac's key fingerprint, never a password). Scan the code with the iPhone's Camera, or send the link
   to the phone and tap it: Unfold opens the add page filled in, you type the password and save. Without
   the repository, copy the script's text into the Mac's Terminal.
3. First connection shows the Mac's key fingerprint (type 33). Check it and accept. A Mac added from the
   QR code or link already carries its fingerprint: the first connection goes straight through when it
   matches. A different key blocks the connection; clear the pinned fingerprint on the host's edit page
   only if you know why it changed.
4. Gestures: the picture works as a trackpad. Slide one finger to move the cursor (loupe shows the
   exact pixel), tap to click at the cursor, tap twice to double-click, tap then touch again and slide
   to drag. Two-finger tap = right click, two-finger drag = scroll, pinch = zoom; three-finger swipes press the
   Mac's Mission Control and Spaces shortcuts (up ⌃↑, down ⌃↓, left ⌃→, right ⌃←).
5. Passwords: 键盘 ▸ 密码 asks for Face ID (or the phone's passcode), then fills in (as key presses) the Mac
   account password saved for this Mac, followed by Return. Without one (VNC password login, demo mode) it
   opens the secure field instead; a long press on 密码 always opens it (AutoFill and one-time codes work):
   发送 types it as key presses, 发送并回车 adds Return. Nothing goes through the clipboard or into logs.
6. Dictation: 键盘 ▸ 口述 opens a text panel with the system keyboard; dictate with its microphone
   key, type or paste, then 发送 (or 发送并回车) types the text as key presses, line breaks as Return.
7. Clipboard: while connected, text copied on the Mac lands on the phone's clipboard (this phone only, not
   Universal Clipboard); 设置 > Mac 上拷贝的文字放进手机剪贴板 turns it off. There is no way yet to send the
   phone's clipboard to the Mac.
