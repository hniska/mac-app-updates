# AGENTS.md

Guide for a coding agent that adds this package to a macOS app.
(To change this repo itself, read `CLAUDE.md`.)

## Read first

- `README.md` in this repo. Section 3 is the setup for each release, section 4 is the Swift side, section 7 is the script reference.
- A complete integration, as an example: https://github.com/hniska/record-meeting-public. Read `macos/app/build.sh`, `scripts/make-update.sh`, `scripts/publish-update.sh`, `scripts/update-settings.sh`, `macos/app/Sources/RecordMeetingApp/Updates.swift`, and the section "Updates (Sparkle)" in its `CLAUDE.md`.

## Steps

1. Add the package with an exact version: `.package(url: "https://github.com/hniska/mac-app-updates", exact: "<newest tag>")`. Link `AppUpdates` in the app. Link only `AppUpdatesCore` in a test target, so that the tests do not link Sparkle.
2. Read the settings at build time from the environment, else from an untracked file (for example `update.local.env`). Put that file in `.gitignore`.
3. In the build script, use the scripts from the checkout of the pinned version (`.build/checkouts/mac-app-updates/scripts`). Do not copy them into the app repo. The order is: `write-update-keys.sh`, then `embed-sparkle.sh`, then `codesign` of the app.
4. In the app, make one `AppUpdater` with `AppUpdater.make` and keep it for the life of the app. Use it as an optional: it is nil in a build with no settings.
5. Give the updater the app's answer to "is work in progress that a quit would destroy". Call `hostActivityChanged()` at each place where such work ends. If the app has no such work, the answer is always false.
6. Add the UI in the app: a "Check for Updates…" item and, if you want, settings rows. This package has no UI.
7. For each release: build, then `make-appcast.sh` (plain addresses) or `publish-update.sh` (upload command). README section 3 e to 3 g.

## Rules

- **No default host in the source.** The feed URL and the public key are never in a tracked file, a doc or a test. Examples use `example.org`.
- **A build with no settings has no update feature**: no menu item, no Sparkle object, no request.
- **One key for each app.** Make a new key with `generate_keys --account <app-name>`. Do not use the key of another app. Never print the private key. Ask the owner before you export a backup (README section 3 h).
- **One feed for each app.** Two apps must not share one `appcast.xml`.
- **Do not remove the two keys** that `write-update-keys.sh` sets: `SURequireSignedFeed` and `SUVerifyUpdateBeforeExtraction`.
- **Sign with no `--deep`.** An ad-hoc signature gets no `--options runtime`.
- **The build number (`CFBundleVersion`) must increase with each release.** Sparkle compares it.
- **Upload the zip first and `appcast.xml` last.** The feed is the switch that users see.
- **The feed address is permanent.** It is compiled into each shipped build. Never delete or move the feed file. If the host gives the address only after an upload, upload a signed placeholder feed first (README section 3 g).
- **The upload command is a path to an executable**, not shell code. It gets one argument (the file) and prints the download URL on the last line of its output.
- **Ask the owner** before each upload, push or release.

## Verify

1. The tests of the app pass.
2. A build with no settings: no menu item, and no request to any update host.
3. A local end-to-end update between two test builds (for example build 1000 to 1001) with a feed on localhost. Give the test copy its own bundle ID and its own process name, so that it cannot touch the installed app or its preferences. `TESTING.md` section 7 in the example repo shows the steps.
4. Two refusals: a feed with one changed byte, and a zip signed with a different key.
