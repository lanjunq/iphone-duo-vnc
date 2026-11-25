# iPhone Duo VNC

A VNC client for the foldable iPhone Duo, made for one job: briefly taking over a Mac through the
Screen Sharing server built into macOS. Tap the right button, type a password, leave.

![Demo mode on the outer display](docs/images/demo-outer-display.png)

- **macOS account login** (Apple's type 33 scheme), with the server key pinned on first use.
- **Trackpad pointer**: slide to move the cursor (with a loupe), tap to click where it is, tap then slide to drag.
- **Passwords** go through a secure field and are sent as key presses, never via the clipboard.
- **A small two-level toolbar**: 手势 (click, double-click, right-click, Mission Control, App Exposé), 键盘 (keyboard, password), zoom, lock, disconnect.
- **Foldable layout**: the strip a 16:9 desktop leaves empty becomes the toolbar; folding keeps the session.
- **Demo mode** works offline against a built-in fake server.

## Status

A personal project, not on the App Store; the interface is in Simplified Chinese. It runs on a real
iPhone Duo against macOS 27 over Tailscale, and the protocol code has 370 tests. VNC-password and
Apple Remote Desktop logins, the clipboard, and cellular performance are untested against a real Mac.
Most of the code was written by AI agents (Claude) directed and tested by the author.

Only the login is encrypted; the session is plain RFB. Use it over Tailscale or another private
tunnel, never over the open internet.

## Build

Needs Xcode 27.1+, [XcodeGen](https://github.com/yonaskolb/XcodeGen), an Apple ID (a free one works,
renewed every 7 days) and an iPhone Duo in Developer Mode.

```sh
cp App/Signing.xcconfig.example App/Signing.xcconfig   # set DEVELOPMENT_TEAM
zsh scripts/install-device.sh
scripts/test.sh                                        # package tests, no simulator needed
```

More: [App/README.md](App/README.md) for building and installing, and
[docs/macos-screen-sharing-notes.md](docs/macos-screen-sharing-notes.md) for what macOS Screen Sharing
actually does on the wire.

## Spec

The spec is a snapshot of the current source of truth: coherent, top-down, and concise. It states what
is decided now, not how we got there; when a decision changes, the text is rewritten in place and git
keeps the history. [`spec/`](spec/README.md) declares what the app should be: every significant feature
or design choice is discussed and recorded there before it is built, the spec files never contradict
each other, and every change that alters behavior updates the matching spec in the same change.

## Credits and license

MIT ([LICENSE](LICENSE)). Parts of the login code follow [TailVNC](https://github.com/Sancerio/tailvnc)
and [RoyalVNC](https://github.com/royalapplications/royalvnc), both MIT; see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). VNC is a trademark of RealVNC Ltd; iPhone and macOS
are trademarks of Apple Inc. Not affiliated with either.
