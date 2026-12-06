# CLAUDE.md

Guide for a coding agent that works in this repo.
To add the package to an app, read `AGENTS.md`. Keep that file correct when a rule or a script interface changes.

## What this repo is

A small, reusable auto-update layer on Sparkle 2 for macOS apps. It is public and MIT licensed.
It has a Swift package (products `AppUpdatesCore` and `AppUpdates`) and shell scripts in `scripts/` for apps whose `.app` bundle is built by hand.
It has no UI, no hosting and no upload code. The host app writes its own menu item and settings rows.

## Commands

```bash
swift build                      # build the package
swift run AppUpdatesCoreChecks   # unit checks (94 at the time of writing)
scripts/test-scripts.sh          # tests for the shell scripts (offline, ad-hoc signing only)
mise run test                    # both test commands
```

Do not use `swift test`. The check target is a plain executable, not an XCTest target.
Version control is jj, not git. Use `jj st`, `jj log`, `jj diff`. Do not commit unless the user asks.

## Targets

- `AppUpdatesCore`: Foundation only. It must never import Sparkle or AppKit. All decisions live here (`UpdateConfiguration`, `BuildSettings`, `InstallLocation`, `UpdateFlow`), so a plain executable can test them.
- `AppUpdates`: the Sparkle wrapper (`AppUpdater`). It only translates Sparkle callbacks into Core calls and runs the actions. It re-exports Core.
- `AppUpdatesCoreChecks` (in `Tests/AppUpdatesCoreChecks/main.swift`): hand-made `check(...)` harness. It exits non-zero on failure.

New logic goes in Core. Follow red/green TDD: add a failing `check()` first, then fix, then show that it passes. Do the same for scripts in `scripts/test-scripts.sh`.

## Hard rules

Each rule has a reason. Do not break a rule without the user's approval.

- **No default host anywhere.** No default feed URL, no default key, no example URL that works. Reason: the person who compiles the app owns the update channel. A default would send their users to someone else.
- **`AppUpdater.make` returns nil when the build is not configured.** No Sparkle object exists then. Reason: no request must leave the app, and Sparkle must not show a "misconfigured" alert. For `.unavailable` the object exists but has no Sparkle object, and it does nothing.
- **Consent is enforced.** `start()` sets `automaticallyDownloadsUpdates = false`, and `write-update-keys.sh` writes `SUAllowsAutomaticUpdates` as false. Reason: the app must always ask the user before it installs.
- **Update and feed are verified.** `write-update-keys.sh` writes `SUVerifyUpdateBeforeExtraction` and `SURequireSignedFeed` as true. Reason: an archive must pass the EdDSA check before Sparkle extracts it, and a feed with no signature is refused. `generate_appcast` signs the feed only when the zip has `SURequireSignedFeed`, so `make-appcast.sh` fails when `appcast.xml` has no `sparkle-signatures` block. Cost: a lost private key cannot be replaced through an update that only the Developer ID signs. Users must install a new build by hand. Back up the key (`generate_keys -x FILE`, encrypted copy off this Mac, delete the plain file).
- **A feed edit needs a new signature.** `generate_appcast` rebuilds item URLs from `--download-url-prefix`, so `--download-url` uses a placeholder prefix, replaces the URL in `appcast.xml`, and runs `sign_update` on the file. `sign_update` replaces the old signature block. Check with `sign_update --verify FILE.xml`.
- **The compiled feed wins.** `feedURLString(for:)` returns the feed from Info.plist, and `start()` calls `clearFeedURLFromUserDefaults()`. Reason: a feed URL in the user defaults would beat the compiled one.
- **`AppUpdater` publishes nothing.** Only `AppUpdater.Settings` is an `ObservableObject`. Reason: a host menu closes when an object that it observes publishes.
- **No `unsafeFlags` in `Package.swift`.** Reason: SwiftPM refuses them in a versioned dependency.
- **No UI code and no upload code here.** Reason: the repo must stay small and must not decide how the host looks or where it publishes. `publish-update.sh` has no upload code of its own. It calls an executable that the user gives (one argument, never through a shell) and reads the URL from the last non-empty stdout line.
- **Scripts:** keep them bash 3.2 compatible (the macOS default). Parse env files as text and never `source` them. Never use `codesign --deep`: the Sparkle Downloader service has its own entitlements.
- **A refused background check is held, not lost.** Sparkle counts a refused scheduled check as done. `UpdateFlow.backgroundCheckRefused()` keeps a flag, and `hostActivityChanged(busy:sessionInProgress:automaticChecksEnabled:)` returns `.runHeldCheck` one time. `AppUpdater` runs `checkForUpdatesInBackground()`.
- **Ad-hoc signing has no hardened runtime.** `embed-sparkle.sh` adds `--options runtime` only for a real identity, because library validation refuses an ad-hoc framework.
- **No inline comments in env files.** `write-update-keys.sh` fails on a value with a space and then `#`.
- **Same build, other bytes.** `make-appcast.sh` replaces the local archive only when `--feed-url` shows that the live feed does not hold the build.
- **Sparkle is pinned** to 2.10.0 (`exact:` in `Package.swift`). The scripts depend on the framework layout (`Versions/Current`, `Autoupdate`, `Updater.app`, `XPCServices`). A Sparkle upgrade needs `scripts/test-scripts.sh` and an end-to-end test in a real app.

## Verified in a real app

On 6 Dec 2026, in the app RecordMeeting (Developer ID, notarized): a full update (find, download, verify, install, relaunch), the refusal of a changed feed and of a zip signed with a different key, and a release signed through the `--account` path with a login Keychain key. The tests in this repo do not repeat these: they cover the Core decisions and the scripts, with ad-hoc signing only.

## Not verified yet

The code and the tests do not prove these points. Say so in any text that you write about them.

- The claim that an app with a Developer ID and notarization keeps its privacy permissions across updates, and that an ad-hoc signed app loses them. This is an expectation.
- The `--keep-xpc` result in a real sandboxed app.
- The list of paths where Sparkle does not call the postpone callback. It comes from the Sparkle headers as quoted in the `AppUpdater.swift` doc comment. It is not tested.
- The Sparkle claims in the `AppUpdater.swift` comments: delegate methods run on the main thread; `SUAllowsAutomaticUpdates` = NO makes Sparkle ignore the setter and hide the checkbox.
- Xcode or XcodeGen apps: not tested in this repo.
