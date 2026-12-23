# Unfold: Remote Desktop

Use your Mac from iPhone Duo. Unfold is a VNC client for the foldable iPhone, made for one job: briefly
taking over a Mac through the Screen Sharing server built into macOS. An agent waits for a permission
click, or a dialog wants a password, and you are not at your desk. Tap the button, type the password, leave.

![Unfold tour: trackpad, half-fold, password and unfolded layouts](docs/images/tour.gif)

<details>
<summary>Watch the full 46-second tour</summary>

https://github.com/user-attachments/assets/e966d504-9e16-4c22-b515-7209e8a44771

</details>

<sub>The app is recorded in the iPhone Duo simulator; the Mac desktop in it is a drawing served by this
project's mock server.</sub>

## What it does

- **The screen is a trackpad.** Slide to move the pointer, tap to click where it is, tap then slide to
  drag. Two fingers scroll, right-click and zoom; three send the Mission Control and Spaces shortcuts.
- **The layout follows the fold.** Half-folded, the desktop stands on the top half and the bottom half is
  the trackpad. Folding, unfolding and rotating keep the session. Regular iPhones get a layout too (iOS 26+).
- **Passwords** are typed as key presses after Face ID, never through the clipboard. Chinese and emoji
  arrive as typed as well.
- **Nothing to install on the Mac.** Log in with your macOS account; the server's key is pinned on first
  use. Add a Mac from a QR code, a `vnc://` link, a `.vncloc` file, or the list of nearby Macs.
- **Quick ways in**: Home Screen widgets, a Control Center control, Shortcuts and Siri.
- **Small things**: text copied on the Mac is ready to paste on the phone, a view-only lock, a data-saving
  picture mode, an overlay that shows where the time goes, and a demo mode that works offline.

| Loupe for exact clicks | Saved Macs | Widgets |
| :---: | :---: | :---: |
| <img src="docs/images/loupe.png" width="240" alt="A session on the outer display with the loupe over the Allow button"> | <img src="docs/images/home.png" width="240" alt="The home screen with three saved Macs and their desktop previews"> | <img src="docs/images/widgets.png" width="240" alt="The two Unfold widgets on the Home Screen"> |

## How it is built

Swift and system frameworks only, no third-party dependencies.

- **Protocol** (`Sources/RFB*`): an RFB client written from RFC 6143 and from measurements against the real
  macOS server, including Apple's account login, clipboard messages and encrypted session.
- **Logic without UIKit** (`Sources/DuoVNCKit`, `Sources/DuoVNCSession`): pointer engine, fold layout,
  input pacing, reconnecting. It lives in a Swift package, so 700+ tests run on macOS without a simulator.
- **App** (`App/`, `Widget/`): SwiftUI pages, a UIKit session screen, and a Metal view for the desktop.
- **Mock server** (`rfbmock`): powers demo mode and the gesture regression, which plays 27 touch scenarios in
  the app and checks what the server received rather than what the screen looked like.

macOS Screen Sharing differs from the RFB standard in ways that are mostly undocumented. For example, it
quits about 15 seconds after its last viewer leaves, and if the next viewer sends its encodings one
millisecond too late, that connection stays black for good.
[docs/macos-screen-sharing-notes.md](docs/macos-screen-sharing-notes.md) records what was measured and how.

## Status

A personal project in active development, not on the App Store. The interface is in English and Simplified
Chinese. It runs on a real iPhone Duo against macOS 27 over Tailscale. VNC-password and Apple Remote Desktop
logins have not been tried against a real Mac, and performance over cellular has not been measured. Playing
the Mac's sound and Picture in Picture are experiments: off by default, and left out of the Release build.

Most of the code was written by AI agents (Claude), directed and tested by the author.

**Security:** by default only the login is encrypted; the session is plain RFB. Use it over Tailscale or
another private tunnel, never over the open internet.

## Build

Needs Xcode 27.1+, [XcodeGen](https://github.com/yonaskolb/XcodeGen), an Apple ID (a free one works,
renewed every 7 days) and an iPhone in Developer Mode.

```sh
cp App/Signing.xcconfig.example App/Signing.xcconfig   # set DEVELOPMENT_TEAM
zsh scripts/install-device.sh
scripts/test.sh                                        # package tests, no simulator needed
```

[App/README.md](App/README.md) covers building, installing and the test tools;
[CONTRIBUTING.md](CONTRIBUTING.md) covers changes.

## Spec

[`spec/`](spec/README.md) (in Chinese) declares what the app should be. It is a snapshot of the current
decisions and their reasons, not a log: when a decision changes, the text is rewritten in place and git keeps
the history. Features are written down there before they are built, and a change that alters behavior updates
the matching file in the same commit. People and coding agents work from the same text.

## Credits and license

MIT ([LICENSE](LICENSE)). Parts of the login code follow [TailVNC](https://github.com/Sancerio/tailvnc)
and [RoyalVNC](https://github.com/royalapplications/royalvnc), both MIT; see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). VNC is a trademark of RealVNC Ltd; iPhone and macOS
are trademarks of Apple Inc. Not affiliated with either.
