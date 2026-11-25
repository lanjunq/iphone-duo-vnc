# Working on this repository

Read this before changing anything. It applies to people and to coding agents alike.

- **Spec first.** `spec/` declares what the app should be. Read `spec/README.md`, `spec/product.md`
  and the document for the area you are touching before you start.
- **Keep the spec true.** A change that alters what a user can observe, or adds or reverses a key
  decision, updates the matching spec document in the same change. Open questions and key decisions
  belong to the maintainer: propose them under 待定, do not settle them silently.
- **Tests.** `scripts/test.sh` must pass. Logic that does not need UIKit lives in the Swift package
  so it can be tested there.
- **Gestures and input** are judged by what the server receives, not by screenshots: use
  `scripts/oracle.sh` (see `App/README.md`). After changing a gesture, input or the layout, run
  `zsh scripts/gesture-regression.sh`; every scenario must pass.
- **UI or layout changes** come with the fold-posture screenshot matrix from
  `scripts/screenshot-matrix.sh`. Each worktree uses its own simulator from `scripts/sim.sh`.
- **Public repository.** Never commit machine names, IP addresses, device or simulator identifiers,
  team IDs, account names or credentials. Use example values in tests and docs.
- **Scope.** Make the change that was asked for; no drive-by refactors, no new third-party
  dependencies. Code comments and commit messages are in English.

More: `CONTRIBUTING.md` for the pull request flow, `App/README.md` for building and tools.
