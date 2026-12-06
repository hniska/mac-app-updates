# mac-app-updates

A small auto-update layer on [Sparkle 2](https://sparkle-project.org) for macOS apps.

A coding agent that adds this package to an app: read [AGENTS.md](AGENTS.md) first.

## 1. What it is

**The person who compiles the app sets their own feed URL and public key at build time. Their binary gets their updates.**
This package has no default host.
A build with no settings has no update feature. No Sparkle object is made, and no request leaves the app.
The app always asks the user before it installs an update.

The package has two Swift products:

- `AppUpdatesCore`: Foundation only. It checks the settings and decides what to do when the host app is busy.
- `AppUpdates`: the Sparkle wrapper `AppUpdater`. It uses Core.

The repo also has shell scripts for apps whose `.app` bundle is built by hand (SwiftPM and shell, not Xcode).

What it is not:

- It is not hosting. You put the files on your own static HTTPS host.
- It does not upload anything. The scripts write files to a local folder only.
- It has no UI. Your app writes its own menu item and settings rows.

## 2. What you need

- macOS 14 or later.
- Sparkle 2.10.0. The version is pinned in `Package.swift`.
- Python 3, `xmllint` and `curl` for `make-appcast.sh`. `PlistBuddy`, `codesign` and `ditto` come with macOS.
- No Apple account is needed for Sparkle itself. The update signature uses its own Ed25519 key.

What Apple signing changes:

- An app with a Developer ID signature that is notarized opens normally. It is expected to keep its privacy permissions across updates.
- An app with an ad-hoc signature is blocked by Gatekeeper on first start. It most likely loses permissions such as the microphone at each update.

These two points are expectations. They are not tested in this repo.

## 3. Set up updates for your build

Run `swift package resolve` first. SwiftPM then puts the Sparkle tools under `.build/artifacts`.

### a. Make a signing key

`scripts/sparkle-tools.sh` prints the folder that holds the Sparkle tools. Use it to run `generate_keys`:

```bash
BIN="$(scripts/sparkle-tools.sh)"
"$BIN/generate_keys" --account my-app
```

- `--account NAME` selects the Keychain account. The default is `ed25519`. Use one account for each organization.
- The tool prints the public key. This is your `UPDATE_PUBLIC_ED_KEY`.
- The private key stays in your login Keychain.
- Make a backup: `"$BIN/generate_keys" --account my-app -x backup.key`. The file has the same value as the private key. Keep it secret.
- `-p` prints the public key again. `-f FILE` imports a key from a backup.

If you lose the private key, you cannot sign new updates. Apps that are already installed cannot accept updates from a new key.

### b. Set the two settings

| Setting | Value |
| --- | --- |
| `UPDATE_FEED_URL` | HTTPS URL of `appcast.xml` |
| `UPDATE_PUBLIC_ED_KEY` | The public key: base64 of 32 bytes |

Set them in the environment or in an env file (`KEY=value` lines). When both exist, the environment wins, one variable at a time.
Set both or none. One setting alone is an error.

### c. Write the settings into Info.plist

Call this in your build, after the Info.plist is in the bundle:

```bash
scripts/write-update-keys.sh MyApp.app/Contents/Info.plist --env-file update.env
```

It writes `SUFeedURL`, `SUPublicEDKey`, `SUEnableAutomaticChecks` (true), `SUAllowsAutomaticUpdates` (false), `SUVerifyUpdateBeforeExtraction` (true) and `SURequireSignedFeed` (true).

- `SUVerifyUpdateBeforeExtraction`: Sparkle checks the EdDSA signature of an update before it extracts the archive. An unsigned or changed archive is then never unpacked.
- `SURequireSignedFeed`: Sparkle refuses a feed that has no EdDSA signature. It also makes `generate_appcast` sign the feed, so `make-appcast.sh` needs no extra step.

With no settings it writes nothing and exits 0. Add `--require` to make that case an error, for a release build.

### d. Embed and sign Sparkle

```bash
FW="$(scripts/sparkle-tools.sh --framework)"
scripts/embed-sparkle.sh MyApp.app --framework "$FW" --identity "Developer ID Application: Name (TEAMID)"
codesign --force --options runtime --timestamp --sign "Developer ID Application: Name (TEAMID)" MyApp.app
```

Order of work:

1. Build the app bundle and write the Info.plist keys.
2. Run `embed-sparkle.sh`. It copies the framework and signs it inside out.
3. Sign the outer app. `embed-sparkle.sh` does not sign it.

Your executable must have the rpath `@executable_path/../Frameworks`, so it finds the framework. Add it with `-Xlinker -rpath -Xlinker @executable_path/../Frameworks` or with `install_name_tool -add_rpath`.
Use `--identity -` for an ad-hoc signature (local tests only).

With `--identity -` the script signs without the `--options runtime` flag. The hardened runtime turns on library validation, and an app with library validation refuses a framework with another Team ID. An ad-hoc framework has no Team ID, so the app fails at launch ("mapping process and mapped file (non-platform) have different Team IDs"). So for an ad-hoc build, sign the outer app without `--options runtime` too (`codesign --force --sign - MyApp.app`). Or give the app the entitlement `com.apple.security.cs.disable-library-validation`. With a real identity the script keeps `--options runtime`.

### e. Make the appcast for each release

```bash
scripts/make-appcast.sh --zip MyApp.zip --out release \
  --download-url-prefix https://example.com/updates/ \
  --account my-app \
  --feed-url https://example.com/updates/appcast.xml
```

The script checks the zip, the key and the build number. It writes the archive and `appcast.xml` to `--out`. It uploads nothing.

The feed must have an EdDSA signature. `generate_appcast` adds it at the end of `appcast.xml` (a `sparkle-signatures` comment) when the app in the zip has `SURequireSignedFeed`. The script fails when the signature is missing, and it checks the signature at the end. Do not edit `appcast.xml` by hand. Any change breaks the signature. To check it yourself: `sign_update --verify --ed-key-file KEY appcast.xml`.

A host may give no plain address for a file (for example a share link such as `https://host.example.org/s/abc?key=k&dl=1`). Then use `--download-url` and not `--download-url-prefix`:

```bash
scripts/make-appcast.sh --zip MyApp.zip --out release \
  --download-url "https://host.example.org/s/abc?key=k&dl=1" \
  --ed-key-file private.key
```

`--download-url` is the full address of the zip. Give it or the prefix, not both. It must be https (http only for `localhost` and `127.0.0.1`). The folder `--out` must hold no other zip. The script puts the address in the item and signs the feed again, so the signature stays valid. It escapes `&` for XML.

### f. Upload

1. Upload the zip first.
2. Upload `appcast.xml` last. The feed is the switch that users see.

Use any static HTTPS host. Do not upload `old_updates/`.
A host with plain addresses (a folder URL + the file name) needs nothing more. Do this by hand, or with your own script.

`CFBundleVersion` must be an integer that goes up with each release.

### g. Publish with an upload command (hosts that make a new address for each file)

Some hosts decide the address of a file when you upload it. The feed needs the address of the zip, so you cannot write the feed before the zip is up. `publish-update.sh` does the steps in the right order:

```bash
scripts/publish-update.sh --zip MyApp.zip --out release \
  --upload-command ./my-upload.sh \
  --ed-key-file private.key \
  --feed-url https://example.org/appcast.xml
```

You write the upload command. The script calls it with exactly one argument: the path of a file. The value is an executable path. The script never runs it through a shell.

The contract of the upload command:

1. It uploads the file.
2. It exits with 0 when it worked. Any other exit code is an error.
3. The last non-empty line on stdout is one URL where the file can be downloaded. Use https (http only for `localhost` and `127.0.0.1`, for tests). It may have a query, for example `?key=k&dl=1`.
4. Other lines on stdout before it are allowed. Use stderr for messages.

The steps:

1. Run the checks of `make-appcast.sh` (zip, key, build number against `--feed-url`). Nothing is uploaded when a check fails.
2. Copy the zip to a temporary folder under its archive name, call the upload command, read the URL. The `--out` folder can hold other zips.
3. Download that URL and compare the SHA-256 with the local zip. When they differ, or the download fails, stop. The feed is not uploaded.
4. Run `make-appcast.sh --download-url URL` to write the signed feed.
5. Upload `appcast.xml` with the same command.
6. With `--feed-url`: download the feed address and check that it has the new build number. When it does not, the script exits 1. The host probably gave the new feed file a new address. Make the upload command replace the old file, so the address stays the same.

**The feed address before the first build.** The app needs the feed address at build time, but such a host gives the address only after an upload. So do this one time: upload an `appcast.xml` with no items, and use the address that you get as `UPDATE_FEED_URL` for all time.

```xml
<?xml version="1.0"?>
<rss version="2.0"><channel><title>Updates</title></channel></rss>
```

The scripts read a feed with no items as a first release. The feed address must stay the same when the file is replaced. Test this before you ship: upload the file two times and compare the two addresses.

A host of this type can answer a deleted file with a web page and HTTP 200. The scripts then stop with "The feed is not valid XML".

### h. Back up the private key

The private key is in your login Keychain. If you lose it, you cannot sign updates for the apps that hold the matching public key.

```bash
generate_keys --account my-app -x private.key   # export the private key to a file
```

Put an encrypted copy off this Mac (for example in a password manager or an encrypted disk image). Then delete the plain file `private.key`. Never put it in the repo.

The cost of `SUVerifyUpdateBeforeExtraction`: an update must pass the EdDSA check before Sparkle extracts it. So a lost private key cannot be replaced through an update that only your Developer ID signs. Users must then install a new build by hand, with a new public key. Keep the backup safe.

## 4. Use it in the app

Add the package in SwiftPM. The real URL comes when the repo is published:

```swift
.package(url: "https://github.com/hniska/mac-app-updates", from: "0.1.0")
```

Add the product `AppUpdates` to your app target. Use `AppUpdatesCore` alone if you only need the checks.

```swift
import AppUpdates

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  // Keep the object alive for the whole life of the app.
  var updater: AppUpdater?

  func applicationDidFinishLaunching(_ notification: Notification) {
    updater = AppUpdater.make(
      hostIsBusy: { Recorder.shared.isRecording },
      remind: { version in Notifier.show("Version \(version) is available"); return true },
      clearReminder: { Notifier.clear() }
    )
    do { try updater?.start() } catch { /* log it */ }
  }
}

// Menu item (updater is nil when the build has no update feature):
Button("Check for Updates…") { updater?.checkForUpdates() }

// Settings row (Settings is an ObservableObject):
// Inside a view that holds `@ObservedObject var settings: AppUpdater.Settings`:
Toggle("Check automatically", isOn: $settings.automaticallyChecks)

// When the host starts or ends its work:
updater?.hostActivityChanged()
```

(`Recorder` and `Notifier` are your own types. Pass `updater.settings` to the view when `updater` is not nil.)

What each closure must do:

- `hostIsBusy`: return true while the app must not be interrupted. Sparkle reads it each time it needs the answer.
- `remind`: show the user that a version is available, in your own way. Return true if you showed it. Return false if you could not.
- `clearReminder`: remove the reminder from the screen.

Rules:

- Keep the `AppUpdater` object alive for the whole life of the app. It is the Sparkle delegate. Do not let it go away.
- `AppUpdater` is not an `ObservableObject`, on purpose. A host menu closes when an observed object publishes. Only `AppUpdater.Settings` publishes: `automaticallyChecks`, `canCheck` and `pendingVersion`. Observe it in a settings view, not in a menu.
- `make` returns nil when the build has no update feature. Handle nil.
- When `availability` is `.unavailable`, the object does nothing. Read `availability` to tell the user why.

## 5. Behavior

- Scheduled checks are done by Sparkle after `start()`. The build sets `SUEnableAutomaticChecks` to true. The user can turn them off with `settings.automaticallyChecks`.
- A check that the user starts with `checkForUpdates()` always runs, and Sparkle shows its own window.
- Automatic download is off. The user must choose to install.
- When the host is busy:
  - Background checks are refused. `AppUpdater` holds one refused check. `hostActivityChanged()` runs it one time when the host is idle. It does not run it when the host is busy again, when an update session is in progress, or when automatic checks are off. Without this, a daily check that falls in a daily meeting would never run.
  - Sparkle's request to relaunch is postponed. The install runs when `hostActivityChanged()` finds the host idle.
  - A reminder is held until the host is idle.
- Gentle reminders: for a scheduled update, `AppUpdater` calls your `remind` closure. Sparkle does not show its window.
- If `remind` returns false and the host is idle, `AppUpdater` shows the Sparkle window, so the update is not invisible. If the host is busy, the window waits until the host is idle.
- Sparkle does not call the postpone callback on these paths. Sparkle may then install when the app quits, busy or not. Your app must protect its own quit.
  - The user (or the system) quits the app while an update waits to install on quit.
  - Sparkle asks only once for each install. After the kept block ran, it does not ask again.
  - `updaterShouldRelaunchApplication(_:)` says no. `AppUpdater` does not do that.
  - The Sparkle header says the method may not be called when the app is not going to relaunch.
  - The Sparkle header says it is not called when the user did not relaunch after the previous update.
- Automatic download is off, so the install-on-quit path starts only after the user chose "Install on Quit" in Sparkle's window. Your app should still not end a recording by quitting without a question.
- App Translocation: macOS runs a quarantined app from a random read-only path. Sparkle cannot replace the app there. `availability` is then `.unavailable(.translocated)`, and updates do not start. Tell the user to move the app to Applications and open it again.
- A bad feed URL or key gives `.unavailable(.invalidFeed)` or `.unavailable(.invalidKey)`. Sparkle does not start, so the user sees no Sparkle error.

These Sparkle facts come from the Sparkle headers, as written in the doc comment in `Sources/AppUpdates/AppUpdater.swift`. They are not tested with a real update in this repo.

## 6. Xcode and XcodeGen apps

Not tested in this repo.

Xcode embeds and signs Sparkle by itself. You need only:

- The Swift package (product `AppUpdates`).
- The Info.plist keys `SUFeedURL`, `SUPublicEDKey`, `SUEnableAutomaticChecks` (true), `SUAllowsAutomaticUpdates` (false), `SUVerifyUpdateBeforeExtraction` (true) and `SURequireSignedFeed` (true).
- `scripts/make-appcast.sh` for each release.

Do not use `embed-sparkle.sh` or `write-update-keys.sh` for this case unless you know why.

## 7. Script reference

All scripts print their usage with `--help`. All scripts exit 2 for wrong usage.

### sparkle-tools.sh

Prints where the Sparkle tools or the framework are.

| Item | Meaning |
| --- | --- |
| (no option) | Print the folder that holds `sign_update` |
| `--framework` | Print the path of `Sparkle.framework` (macOS slice) |
| `--build-dir DIR` | SwiftPM build folder. Default `.build` |
| `SPARKLE_BIN` (env) | Folder with `sign_update`. It is used first |
| Exit codes | 0 done, 1 not found, 2 wrong usage |

Search order: `$SPARKLE_BIN`, then `DIR/artifacts/sparkle/Sparkle/bin`, then a search in `DIR`.

### write-update-keys.sh

`write-update-keys.sh INFO_PLIST [--env-file FILE] [--require]`

| Item | Meaning |
| --- | --- |
| `INFO_PLIST` | The Info.plist to change (must exist) |
| `--env-file FILE` | Text file with `KEY=value` lines. Optional `export`, optional quotes. A comment must be on its own line (a line that starts with `#`). A value with a space and then `#` is an error, because the comment would become part of the value. It is never run as shell code |
| `--require` | No settings is an error |
| `UPDATE_FEED_URL` | https URL of `appcast.xml`. `http` only for `localhost` or `127.0.0.1` (test builds; the script then also sets `NSAllowsLocalNetworking` and warns) |
| `UPDATE_PUBLIC_ED_KEY` | base64 of 32 bytes |
| Exit codes | 0 done (or no settings), 1 error, 2 wrong usage |

The environment wins over the file, one variable at a time.

### embed-sparkle.sh

`embed-sparkle.sh APP --framework PATH --identity ID [--keep-xpc] [--no-timestamp]`

| Item | Meaning |
| --- | --- |
| `APP` | The `.app` bundle (must exist) |
| `--framework PATH` | Path of `Sparkle.framework` |
| `--identity ID` | `codesign` identity, or `-` for ad-hoc (no timestamp then) |
| `--keep-xpc` | Keep and sign the XPC services (sandboxed apps) |
| `--no-timestamp` | Sign with no secure timestamp (offline builds) |
| Exit codes | 0 done, 1 error, 2 wrong usage |

By default the script removes the XPC services. A non-sandboxed app does not need them.
It signs `Autoupdate`, `Updater.app` and the framework, in this order. With `--identity -` it uses no hardened runtime (see above). It does not use `--deep`. It does not sign the outer app.

### make-appcast.sh

`make-appcast.sh --zip FILE --out DIR (--download-url-prefix URL | --download-url URL) (--account NAME | --ed-key-file FILE) [--feed-url URL] [--build-dir DIR] [--keep N]`

`make-appcast.sh --zip FILE --print-archive-name`

`make-appcast.sh --zip FILE --check-only (--account NAME | --ed-key-file FILE) [--feed-url URL] [--build-dir DIR]`

| Item | Meaning |
| --- | --- |
| `--zip FILE` | Zip of the signed app (exactly one `.app` inside) |
| `--out DIR` | Folder for the archives and `appcast.xml` |
| `--download-url-prefix URL` | Folder where the zips will be served. The zip URL is `URL/<name>-<build>.zip` |
| `--download-url URL` | Full address of the zip. Use this or the prefix, not both. https (http only for `localhost` and `127.0.0.1`). The folder must hold no other zip |
| `--account NAME` | Signing key in the login Keychain |
| `--ed-key-file FILE` | File with the private key (base64 of a 32-byte seed). Use this or `--account`, not both |
| `--feed-url URL` | The live feed. Refuse when the build number is not higher. A 404 means first release. With this option, a local archive of the same build number with other bytes is replaced (the live feed does not hold it, so it was never published). Without this option the script refuses and says how to continue |
| `--build-dir DIR` | SwiftPM build folder. Default `.build` |
| `--keep N` | Keep N items in the feed. Default: all. Older zips move to `DIR/old_updates/` |
| `--print-archive-name` | Print the archive name (`<CFBundleName>-<build>.zip`) and stop. Needs only `--zip` |
| `--check-only` | Run the checks and stop. Writes nothing. Needs no `--out` |
| Exit codes | 0 done, 1 error, 2 wrong usage |

Checks before it writes the result:

- The zip holds one `.app`, with `CFBundleName`, an integer `CFBundleVersion` and `SUPublicEDKey`.
- The signing key matches `SUPublicEDKey` in the app.
- With `--feed-url`: the new build number is higher than all numbers in the live feed.
- A zip with a published build number must not change.
- After `generate_appcast`: the feed has a feed signature, the item has the right URL and a signature, `sign_update --verify` passes for the zip, and it passes for `appcast.xml`.

### publish-update.sh

`publish-update.sh --zip FILE --out DIR --upload-command PATH (--account NAME | --ed-key-file FILE) [--feed-url URL] [--build-dir DIR] [--keep N]`

| Item | Meaning |
| --- | --- |
| `--zip FILE`, `--out DIR`, `--account`, `--ed-key-file`, `--feed-url`, `--build-dir`, `--keep` | As in `make-appcast.sh` |
| `--upload-command PATH` | Executable. Called with one argument (the file to upload). Exit 0, and the last non-empty stdout line is the download URL. See section 3 g |
| Exit codes | 0 done, 1 error, 2 wrong usage |

It never uploads `appcast.xml` when a step before it failed.

## 8. Test

```bash
swift run AppUpdatesCoreChecks   # Core checks
scripts/test-scripts.sh          # script tests
```

Or `mise run test` for both.

The script tests run offline. They use a local server on 127.0.0.1 and ad-hoc signing.
They do not cover:

- Signing with a real identity.
- The Keychain `--account` path. The positive case is skipped.
- Sparkle end to end (a real update in a real app).

## 9. Licence

MIT. See `LICENSE`.

Sparkle has its own licence. Your app must ship it. See the Sparkle repository for the text.
