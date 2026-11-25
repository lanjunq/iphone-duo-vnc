# Notes on talking to macOS Screen Sharing over RFB

What this project learned by testing a client against the Screen Sharing server built into macOS
(measured on macOS 27.0.1, November 2026, over loopback, with a dedicated non-admin test account).
Most of this is not in RFC 6143 or in the community `rfbproto` document. Each item says how it was
checked; items marked "not tested" are exactly that.

## Handshake

- The server greets with `RFB 003.889\n`, a version number that is not in any standard.
- It offers security types `[30, 33, 36, 2, 35]`. Type 2 (classic VNC password) only appears when
  "VNC viewers may control screen with password" is enabled in the Screen Sharing settings.
- This client answers `RFB 003.889\n` when it is going to log in with a macOS account and
  `RFB 003.008\n` otherwise, which is also what TailVNC does. A client that answers `003.008` is
  offered the same security list.

## Type 33: macOS account login (RSA + AES)

- **The security-type byte and the key request must be in the same TCP segment.** The client selects
  type 33 by sending the byte `33`, then asks for the server's public key with a 14-byte request
  (`00 00 00 0a 01 00 'RSA1' 00 00 00 00`). If the two are written separately, the server closes the
  connection without answering. A 1 ms gap is enough to trigger it; writing them together works every
  time. (Checked with delays of 0, 1, 5, 20, 50 and 100 ms.)
- The reply is a length-prefixed packet containing a DER `SubjectPublicKeyInfo` (RSA-2048, e = 65537).
- After the encrypted credentials, the server sends a 4-byte acknowledgement and then a 4-byte result.
  On failure the result is `00 00 00 01` and **no reason string follows**, unlike RFB 3.8. A client
  that waits for a reason string hangs.
- Nothing authenticates the server's key. This client pins its SHA-256 on first use and refuses a
  different key later. Only the login is encrypted; the session itself is plain RFB, so use it inside a
  tunnel (Tailscale, WireGuard, SSH).
- The port of the credential packaging comes from TailVNC (MIT); see `THIRD_PARTY_NOTICES.md`.

Types 30 (Apple Remote Desktop Diffie-Hellman) and 2 (VNC password) are implemented and unit-tested,
but **not tested against a real macOS server**.

## Which desktop you get

Logging in with a macOS account that is not the user at the console gives that account its own
separate virtual desktop session. To control the desktop someone is logged in to, log in as that user.

## Encodings

- Supported by the server: **ZRLE (16), Zlib (6), Raw (0)**.
- **Not supported: Tight (7), Hextile (5).** If a client advertises only those, the server sends Raw,
  so a client must always be able to decode Raw (RFC 6143 says so too).
- Cursor shapes (pseudo-encoding -239) do arrive, but not with the first picture: in the November
  2026 traces below the first one came about 15 s into a session, as an update with no pixels. Draw
  the pointer locally until then.
- A full 3840x2160 frame in ZRLE is roughly 4 to 7 MB; in Raw it is 33 MB. On loopback, with a release
  build, ServerInit arrives in about 0.17 s and the first full frame in under 1 s.

## A black first picture after a quiet spell

Traced with `rfbprobe --trace` (each update: time since ServerInit, pixels, share of the screen,
whether the framebuffer looks black), test account, loopback, November 2026:

- The first connection after about 90 s without any connection gets a complete 3840x2160 update
  (100% of the screen, ZRLE) that is **entirely black**, 3 to 7 s after ServerInit. Then nothing but a
  cursor shape. Seen in 6 of 6 tries.
- On that connection the picture never comes: a repeated non-incremental request at 6, 10 or 26 s is
  answered with the same black screen (2.5 to 5 s later), a pointer move changes nothing, and the
  session stayed black for 31 s, as long as it was watched.
- A new connection opened right after, whether 0.2 s or 1 s after the black one closed and whether
  that one lasted 5 s or 31 s, gets the real picture in its first update (3 of 3).
- Once connections are warm, every first update has the real picture, and an animating area keeps
  sending updates (here 26.5% of the screen about every 0.6 s).

So a client that waits for the black picture to change, or asks for it again on the same connection,
shows a black screen with a live cursor for good. What does recover it is a fresh connection. The
app opens one when the picture is still black 2 s after it arrived (`SessionController.blankDeadline`),
once per user action; `rfbmock --black-after-idle MS` reproduces the server's behaviour.

## Input

- **Input is ignored for about the first two seconds of a session.** A click sent 1.6 s after
  ServerInit did nothing; the same click at 2.2 s or later worked, every time. Keys sent in that
  window were lost as well. This client holds input in a queue until a frame has arrived and 2.5 s
  have passed.
- Pointer: "move, 80 ms, press, 60 ms, release" at a new position works reliably after that warm-up.
  This client keeps 80 ms between a button change and the pointer message before it.
- Scroll wheel: each wheel click (a press and a release of the wheel bit, RFB buttons 4 and 5)
  scrolls the content under the pointer by **one point**, two pixels on a Retina desktop. Measured in
  an AppKit scroll view on a 3840x2160 desktop: 1, 3, 20, 50 and 240 clicks moved it 2, 6, 40, 100
  and 480 pixels, the same whether the clicks arrived in one message or as separate messages 50 ms
  apart, so there is no wheel acceleration and no coalescing. 1363 clicks sent as 14 messages over
  0.7 s all arrived (2726 pixels). A small scroll showed up in the next frame (within 150 ms); after a
  burst of 1000 clicks the picture caught up 0.3 to 0.7 s after the last message. Horizontal wheel
  clicks (buttons 6 and 7): not tested.
- Keyboard: the server types **the character of the keysym, literally**. Uppercase letters and shifted
  symbols must be sent as their own keysyms (`A` = 0x41, `!` = 0x21). A held Shift does not change a
  letter keysym: Shift + `a` types `a`. Shift does work with non-character keys (Shift + Left selects).
- Modifier keysyms are not what an X11 user would expect:

  | macOS key | keysym |
  | --- | --- |
  | Command | `0xffeb` (Super_L); `0xffe9` (Alt_L) also acts as Command |
  | Option | `0xffe7` (Meta_L) |
  | Control | `0xffe3` (Control_L) |
  | Shift | `0xffe1` (Shift_L) |

  Checked in a text field: Meta_L + Backspace deleted one word, Alt_L + Backspace and
  Super_L + Backspace deleted the line, Control + a moved to the start of the line.
- **Text outside Latin-1 types as Unicode keysyms.** `0x01000000 + code point` (the X11 convention)
  typed the character itself in a text field: Chinese, CJK punctuation (`，。！「」、；`) and
  full-width forms (`Ａ１`). Characters beyond U+FFFF (emoji) typed **nothing** that way, but typed
  correctly when sent as their two UTF-16 surrogates, each as its own Unicode keysym
  (`😀` = `0x0100d83d`, `0x0100de00`; press and release each, or both presses then both releases).
  A 40-character mix of Chinese, ASCII, CJK punctuation and emoji (including a skin-tone modifier)
  arrived exactly, 3 times out of 3, and a 33-character Chinese and ASCII mix 5 out of 5, at the same
  12 ms spacing as ASCII; the picture showed the whole string as soon as the last key was sent.
  Checked with the Mac's input source set to U.S. With a Chinese input source (Pinyin) selected on
  the Mac: not tested. Presumably ASCII letters then go into its candidate window, as they would
  from a local keyboard; that would be the Mac's input source at work, not this client.
- Key timing: with 12 ms between key events, a 67-character string of mixed case, digits and symbols
  arrived correctly 8 times out of 8. With 0 to 2 ms between events the server fell more than 0.7 s
  behind; whether such bursts ever lose keys was not established. This client spaces key events by
  12 ms.

## Clipboard

Checked in a text field of a session of a non-console account; the console user's session was not
tried.

- Client to server: after a ClientCutText, ⌘V pasted **nothing**, for plain ASCII as well as for
  UTF-8 bytes of Chinese, even 3 s later. It does reach the Mac's pasteboard in some form: text the
  session had copied itself no longer pasted afterwards. So neither Latin-1 nor UTF-8 clipboard
  text can be used to deliver text.
- Server to client: copying in the session (⌘C, which pasted fine within the session) sent no
  ServerCutText.
- Advertising the Extended Clipboard pseudo-encoding (`0xC0A1E5CE`) in SetEncodings got no
  capabilities message back.

## Not tested

DesktopSize changes during a session, multiple displays, the lock screen and the login window, sessions lasting more than a few minutes, and anything over a slow or
lossy network.

System shortcuts (⌃↑ Mission Control, ⌃↓ App Exposé, ⌃← / ⌃→ between Spaces, F11 Show Desktop):
not confirmed. The test account's session was still in Setup Assistant, where ⌃↑ changed nothing on
screen (November 2026, macOS 27.0.1).
