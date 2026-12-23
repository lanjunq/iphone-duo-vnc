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
  different key later. Only the login is encrypted; the session itself is plain RFB (unless the encrypted
  session below is used, which this app does only for sound), so use it inside a tunnel (Tailscale,
  WireGuard, SSH).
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
- Its ZRLE uses only raw tiles (no solid, palette or RLE tiles) and light zlib compression (an encoder
  doing the same with zlib level 1 matched its byte counts within about 1%).

## Pixel formats

Measured December 2026 (macOS 27, loopback, test account, `rfbprobe --study`):

- **16 bpp RGB565 and RGB555 are honoured**: ZRLE CPIXELs become 2 bytes. 32 bpp with fewer colour
  bits per channel is honoured too. **8 bpp (BGR233) makes the server close the connection** at once,
  whether it is requested with ClientInit or later.
- The bytes drop far more than 2/3, because the low bits of gradients, blur and photos are what
  zlib cannot compress. Same screen, RGB565 against 32 bpp: full 3840x2160 frame 2.95 MB to 0.71 MB,
  a 1696x1296 update 537 KB to 129 KB (both 24%). Encoding other pictures the way the server does:
  windows over a wallpaper 37%, a photo 29%, a web page 43%, flat app UI 70%, a full-screen text
  editor 72%. Gradients show visible banding; text looks the same.
- Pacing does not change with the format (11 to 14 updates a second for an animation, 64 to 82 ms from
  request to first byte). Reading at a simulated 20 Mbit/s, the animation got 0.7 to 2.6 updates a
  second in 32 bpp and 6.3 in RGB565; at 5 Mbit/s under 1 against 2.6.
- SetPixelFormat mid-session works without sending SetEncodings again, but only between updates: an
  update already on its way when SetPixelFormat goes out is in the old format. The first picture of a
  cold server is not black with RGB565 sent together with ClientInit (3 of 3 cold connections, and
  6 of 6 with reduced 32 bpp formats).
- The cursor shape arrives in the session's pixel format (2 bytes per pixel in RGB565).

## A black first picture after a quiet spell

Measured November 2026 (macOS 27.0.1, loopback, test account) with `rfbprobe --trace`, the process
list and the unified log (`log show` works without root and `screensharingd` logs in detail):

- **The server exits when idle.** `screensharingd` is started by launchd for each connection when it
  is not running, and logs "No viewers so time to exit" 15.2 s after its last viewer closed (five
  times out of five). With it a `ScreensharingAgent` starts in each logged-in user's session; the
  agent captures the screen with ScreenCaptureKit, one stream per connection, started and stopped
  with the connection.
- **On a freshly started server, capture depends on a race.** When a connection's screen buffer is
  ready (the agent's shared memory arrives, 2 to 31 ms after ServerInit) the server decides once
  whether that connection needs screen capture ("need screen capture"). It does only if it has
  already read the viewer's SetEncodings. If SetEncodings is read even a millisecond later, the
  agent is told not to capture, the server answers every request from the empty buffer, and the
  connection is black for good: repeated full requests (every 2 or 15 s, up to 110 s), a pointer move,
  SetPixelFormat again, SetEncodings again (the same list, or another primary codec and then the same
  list) all change nothing. The next connection, while the server is still running, is judged when
  its SetEncodings arrives and always gets capture.
- In the log the outcome follows that order with no exception: 63 connections, black exactly when
  "set encodings" was logged after "requestScreenUpdatesFlag set". A black answer also comes sooner
  (about 0.6 s after ServerInit, against 0.7 to 0.8 s for a real one).
- So "after a quiet spell" means "the server had exited": more than about 15 s since the last
  connection closed. Sending SetPixelFormat and SetEncodings after ServerInit, as RFC 6143 clients do,
  lost the race in 10 of 18 cold connections on loopback: it won when the setup came within 3 ms of
  ServerInit (or the agent was slow), lost every time it came 8 ms or later. Over a real network a
  round trip is added, so it should lose nearly always (inferred; the phone's log fits). Delaying it
  on purpose (0.05 to 5 s) lost 23 of 24; the one win was an agent slowed to 131 ms by a build.
- **Writing SetPixelFormat and SetEncodings in the same write as ClientInit** puts them in the
  server's socket buffer before it sends ServerInit; it reads them right after (0 to 1 ms) and the
  connection gets the real picture: 16 of 16 cold connections, with ZRLE, with Raw only, without the
  cursor pseudo-encoding, and with the first update request held back 1 s. This client does that when
  the server greets with `RFB 003.889` (`RFBClientConfiguration.earlySetup`); other servers get the
  standard order. The margin in the log is 2 to 5 ms, so a picture that is still black after 2 s
  still opens one fresh connection (`SessionController.blankDeadline`).
- Display sleep is not involved here: this Mac never sleeps its display (`pmset` displaysleep 0) and
  the black picture came anyway; declaring user activity (`caffeinate -u`) before connecting, or
  holding `caffeinate -d` through the idle gap, did not change the outcome.
- `rfbmock --black-after-idle MS` reproduces it: a connection opened MS or more after the last one
  (and the first) is black for good unless the client's setup came with ClientInit.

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

Measured December 2026 (macOS 27.0.1, loopback, type 33 login, unencrypted session, Remote
Management off, test account's own session) with `tools/rfbctl` and the unified log; message layouts
read from the `screensharingd` binary. All integers big-endian.

- **Standard RFB clipboard does not carry text.** ClientCutText reaches the Mac's pasteboard, but only
  as the legacy flavor `com.apple.traditional-mac-plain-text`, which modern text fields do not paste
  (so ⌘V pastes nothing, and it replaces what was there). The server never sends ServerCutText and
  ignores the Extended Clipboard pseudo-encoding (`0xC0A1E5CE`).
- **Apple's clipboard messages work on a plain connection.** No extra encoding, ViewerInfo or other
  setup is needed for request and send:
  - ClipboardRequest, client message 11, 8 bytes: `0b`, flags (bit 0: promises only), 2 bytes
    padding, u32 request id. The server answers with a Clipboard message carrying the same id.
  - Clipboard, message 31 in both directions: `1f`, padding, flags (bit 0: promises), padding,
    u32 request id (0 when the client sends), u32 uncompressed length, u32 payload length, payload.
  - The payload is a zlib stream ended with a **sync flush and not finished**, one stream per
    message. The server rejects a finished stream ("Clipboard: inflate error 1", that is
    Z_STREAM_END).
  - Uncompressed: u32 flavor count, then per flavor a u32-length type name (UTI), u32 flags (0),
    u32 attribute count, attributes as u32-length key and u32-length value, u32-length data.
    The Mac sends text as `public.utf8-plain-text`, `com.apple.traditional-mac-plain-text` and
    `public.utf16-plain-text` (big-endian UTF-16). One `public.utf8-plain-text` flavor with no
    attributes is enough to set the pasteboard; ⌘V then pastes it, Chinese included.
  - 3 MB of text went both ways (the reply was 23 KB compressed). The server closes the
    connection for lengths of 100 MB or more.
- **Change notification.** AutoPasteboard, client message 21, 8 bytes: `15`, padding, u16 command
  (1 starts watching the pasteboard, 2 stops), 4 bytes padding. The server then sends status message
  20 (`14 00 00 04 00 01 00 02`, command 2 = pasteboard changed) 1.0 to 1.3 s after a copy (3 of 3),
  but only to a viewer that declared message 20 in ViewerInfo: client message 33, 66 bytes, u16
  version 1 at offset 4, and at offset 34 a 256-bit map of the server message types the viewer
  understands (type `t` is bit `0x80 >> (t % 8)` of byte `t / 8`). The meaning of offsets 6 to 33
  is not known; zeros worked. With that map set the server also sent status commands 11 and 12.
  A Clipboard message the client sent itself is reported the same way (0.2 s later).
- This client (`RFBClient.requestMacClipboard`, `sendMacClipboard`, `setMacClipboardWatching`) uses
  these only when the server greets with `RFB 003.889`. End to end in the simulator against this
  Mac: a copy in the session was on the simulator's pasteboard within 3 s (polled once a second).
- All of these are refused the same way as keyboard and mouse input when the viewer may only observe
  (read from the binary, not tested). The console user's session was not tried.

## Encrypted session and sound

Measured December 2026 (macOS 27.0.1, loopback, test account that is not the console user, type 33
login) with `tools/hpprobe` (by-hand probe and `soundcheck`, which runs this app's code) and the
unified log; layouts confirmed from the `screensharingd` and `ScreensharingAgent` binaries. All
integers big-endian unless noted. This is the media path of macOS's "High Performance" mode; only its
audio is used here.

- **Encrypted session.** After a type 33 login, ClientInit with flag `0x80` (`0x81` with the shared
  bit; `0x40` would start a session-select phase that a non-console account then has to answer), then
  ViewerInfo and SetEncryption, client message 18: command 1 is `12 00 0001 0001 0001 00000001` (the
  8-byte form without the last word is refused: "no valid encryption method found"), command 2 is
  `12 00 0002 0001 0000`. The server answers command 1 at once with a FramebufferUpdate rectangle of
  encoding `0x44f`: `u32 generation || key || IV`, 36 bytes, no length prefix, each half AES-128-ECB
  encrypted under the wrap key. The first wrap key is the AES key the client sent in its type 33 login
  (the SRP login, type 33 authtype 2, gives SHA-256(K)[0:16] instead; both work, this app uses the
  first). From then on both directions are records: `u16 length || AES-128-CBC(u16 body length ||
  body || zero fill || SHA-1(u32 sequence || everything before))`, one CBC chain and one sequence
  counter per direction, starting at 0. This client sends one record per message. With `0x80`, the
  ServerInit name field starts with a 22-byte binary block before the computer name.
- **Media announcement.** Listing encoding 1010 in SetEncodings makes the server send a 1010
  rectangle: `u16 length`, then version 1 with the base UDP port 5900 at offset 8.
- **Offer.** MediaStreamOptions, client message 28: `1c 00 || u16 total-4 || u16 version 2 || u32 flags
  (little endian, 0) || u16 audio offer length || u16 video offer length || u16 0 || u32 0 || 16-byte
  session id || audio key to server || audio key to client || audio offer || video keys || video
  offer`; each key is a 46-byte SRTP master key and salt. The offers are AVConference's: a binary
  plist with a mode (8 audio, 1 screen video), a call id, an endpoint description and a zlib-compressed
  protobuf. Built from scratch with the values macOS's own AVConference produces (only the SSRC, the
  call id and an NTP time change per session) they are accepted. An offer without video is refused
  (error rectangle, version 3, error type 2).
- **Answer.** A 1010 rectangle, version 2: `u16 2 || u32 0 || u16 audio length || u16 video length ||
  u16 0 || u32 0 || answers`, 0.1 to 2.2 s after the offer (longer when the media daemon has to start).
- **Audio.** SRTP (AES-256 counter mode, HMAC-SHA1-80, RFC 3711 with the RFC 6188 key derivation)
  from the Mac's port 5900 to the client's port 5900, payload type 101, AAC-ELD with SBR, 48 kHz,
  stereo, 480 samples per packet, 100 packets a second. Silence is a 4-byte frame (26-byte packets,
  20.8 kbit/s); sound peaked at 422-byte packets (about 340 kbit/s). The server also sends RTCP on the
  same port. The audio is the Mac's whole output: the test account's session received sounds played
  by the console user.
- **Video.** Negotiated but never sent in 5 sessions of 10 to 60 s (only RTCP on port 5901), with or
  without receiver reports and keyframe requests; the agent captured display 0. The framebuffer
  updates went on during media at the same rate as before (8 to 10 a second), and keys and pointer
  events went on working as plain RFB messages inside the records.
- **The media daemon.** Each media session starts a per-user `avconferenced` that quits about 20 s
  after the session. After 11 sessions in 15 minutes launchd delayed its next start by 29 s, then 39 s,
  then 281 s ("Exponential throttling"); while it waits, `ScreensharingAgent` and `screensharingd`
  wait with it and the Mac's Screen Sharing does not answer anyone (no version line). This app limits
  sound starts per Mac (spec/sound.md).
- **One rekey per connection.** An encrypted connection held for 17 minutes with continuous picture
  traffic (527 MB, 509 updates) got the first rekey only, and the server logged no other key change;
  in `screensharingd` the only code that sets a new key is the handler of SetEncryption command 1. The
  client still handles a later rekey (it rotates both directions), but that path has not met a real
  server.
- Not tested: the console user's own session, the Mac at the login window, and any network other
  than loopback.

Sources: the layouts above were measured here or read from the binaries named above. Public
reverse-engineering notes (the iShareScreen project's protocol documents) pointed at what to look
for; where they differ from these measurements (the SRP challenge header, the padded generator in
the SRP proof, how the answer is carried, the SetEncryption forms), these notes follow the
measurements. No code was taken from that project (AGPL-3.0); two field layouts in `tools/hpprobe`
keep its notation.

## Not tested

DesktopSize changes during a session, multiple displays, the lock screen and the login window, sessions lasting more than a few minutes, and anything over a slow or
lossy network.

System shortcuts (⌃↑ Mission Control, ⌃↓ App Exposé, ⌃← / ⌃→ between Spaces, F11 Show Desktop):
not confirmed. The test account's session was still in Setup Assistant, where ⌃↑ changed nothing on
screen (November 2026, macOS 27.0.1).
