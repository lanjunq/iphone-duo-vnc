# Contributing

Thanks for your interest. This is a small personal project, so please open an issue to discuss
anything larger than a bug fix before you write the code.

## How to contribute

1. Fork the repository and create a branch in your fork.
2. Make your change, run the tests, and open a pull request against `main`.
3. Keep each pull request to one topic and describe what changed and why.

## Read the spec first

[`spec/README.md`](spec/README.md) explains how the spec works; start with `spec/product.md` and the
module file for the area you are touching. Any change that alters behavior must update the matching
spec file in the same pull request. Refactors that keep behavior unchanged do not need a spec change.
New features or design changes should be proposed in an issue first; the maintainer decides them.

## Build and test

- Package tests (macOS, no simulator or Xcode project needed): `scripts/test.sh`
  (extra arguments go to `swift test`, e.g. `scripts/test.sh --filter RFBCoreTests`).
- Build the iOS app in Debug, Profile, Experimental and Release for the simulator, unsigned and without
  booting one, and check that all interface text is translated: `scripts/build-app.sh`.
- Interface text: write it in English and add its Chinese to the String Catalog; see "Interface text" in
  [App/README.md](App/README.md).
- Build and install on a device, or run in the simulator: see [App/README.md](App/README.md).
  Copy `App/Signing.xcconfig.example` to `App/Signing.xcconfig` and set your own team; never commit it.
- Gesture, input or layout changes: `zsh scripts/gesture-regression.sh` must report every scenario PASS.
- UI or layout changes: run `scripts/screenshot-matrix.sh` (usage at the top of the script) and
  attach the overview image it writes to the pull request; each worktree gets its own simulator from
  `scripts/sim.sh`.

Include the test results in your pull request.

## Good to know

- Most of the code is written by AI agents directed and tested by the maintainer. AI-assisted
  contributions are welcome, but you are responsible for reviewing and testing what you submit.
- The project uses system frameworks only; please do not add third-party dependencies.
- Not accepted: features that expose a session to the public internet (direct connections, built-in
  relays or tunnels), a helper app on the Mac, or long-session features such as audio or file
  transfer. See `spec/product.md`.
- Do not include IP addresses, host names, device IDs, team IDs, or credentials in code, logs,
  screenshots, or commit messages.

By contributing you agree that your contribution is licensed under the MIT License.
