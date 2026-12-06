import Foundation
import AppUpdatesCore

var failures = 0
var checks = 0
func check(_ cond: Bool, _ msg: String, file: StaticString = #file, line: UInt = #line) {
  checks += 1
  if cond { print("  ✔ \(msg)") } else { failures += 1; print("  ✘ FAIL: \(msg)  (\(file):\(line))") }
}
func section(_ name: String) { print("▶ \(name)") }

func key(_ bytes: Int) -> String { Data(repeating: 7, count: bytes).base64EncodedString() }
let goodKey = key(32)
let goodFeed = "https://example.com/appcast.xml"
let app = "/Applications/My.app"
typealias C = UpdateConfiguration

func read(_ info: [String: Any]?, path: String = app) -> UpdateAvailability {
  C.read(info: info, bundlePath: path)
}

section("isUsableFeed")
check(C.isUsableFeed(goodFeed), "https accepted")
check(!C.isUsableFeed("http://example.com/a.xml"), "http non-local refused")
check(C.isUsableFeed("http://localhost:8123/appcast.xml"), "http localhost accepted")
check(C.isUsableFeed("http://127.0.0.1/appcast.xml"), "http 127.0.0.1 accepted")
check(!C.isUsableFeed("https://"), "https without host refused")
check(!C.isUsableFeed("ftp://example.com/a.xml"), "ftp refused")
check(!C.isUsableFeed("file:///tmp/a.xml"), "file refused")
check(!C.isUsableFeed(""), "empty refused")
check(!C.isUsableFeed("not a url"), "garbage refused")

section("isUsableKey")
check(C.isUsableKey(goodKey), "32 bytes accepted")
check(!C.isUsableKey(key(31)), "31 bytes refused")
check(!C.isUsableKey(key(33)), "33 bytes refused")
check(!C.isUsableKey("!!!not base64!!!"), "non base64 refused")
check(!C.isUsableKey(""), "empty key refused")

section("read(info:bundlePath:)")
check(read(nil) == .notConfigured, "nil info is not configured")
check(read([:]) == .notConfigured, "empty dictionary is not configured")
check(read([C.feedURLKey: "  \n", C.publicKeyKey: " "]) == .notConfigured, "whitespace-only is not configured")
check(read([C.feedURLKey: goodFeed]) == .unavailable(.invalidKey), "only feed: invalid key")
check(read([C.publicKeyKey: goodKey]) == .unavailable(.invalidFeed), "only key: invalid feed")
check(read([C.feedURLKey: "http://example.com/a.xml", C.publicKeyKey: goodKey]) == .unavailable(.invalidFeed), "http non-local refused")
check(read([C.feedURLKey: "http://localhost:8123/appcast.xml", C.publicKeyKey: goodKey]).configuration != nil, "localhost ready")
check(read([C.feedURLKey: goodFeed, C.publicKeyKey: key(31)]) == .unavailable(.invalidKey), "31-byte key refused")
check(read([C.feedURLKey: goodFeed, C.publicKeyKey: "xyz!"]) == .unavailable(.invalidKey), "non-base64 key refused")
let padded = read([C.feedURLKey: "  \(goodFeed)\n", C.publicKeyKey: "\n\(goodKey) "])
check(padded.configuration == C(feedURL: URL(string: goodFeed)!, publicKey: goodKey), "values trimmed and stored trimmed")
check(read([C.feedURLKey: 5, C.publicKeyKey: true]) == .notConfigured, "non-string values are absent")
check(read([C.feedURLKey: 5, C.publicKeyKey: goodKey]) == .unavailable(.invalidFeed), "non-string feed with key")
check(read([C.feedURLKey: goodFeed, C.publicKeyKey: ["a"]]) == .unavailable(.invalidKey), "non-string key with feed")
let trans = "/private/var/folders/xx/T/AppTranslocation/ABC-123/d/My.app"
let good: [String: Any] = [C.feedURLKey: goodFeed, C.publicKeyKey: goodKey]
check(read(good, path: trans) == .unavailable(.translocated), "translocated path")
check(read(good, path: app).configuration != nil, "normal path ready")
check(read(good, path: "/Users/x/AppTranslocationTools/My.app").configuration != nil, "word without slashes is fine")
check(read([C.feedURLKey: "ftp://x", C.publicKeyKey: "bad"], path: trans) == .unavailable(.invalidFeed), "invalid feed before invalid key")
check(read([C.feedURLKey: goodFeed, C.publicKeyKey: "bad"], path: trans) == .unavailable(.invalidKey), "invalid key before translocated")
check(read(nil, path: trans) == .notConfigured, "not configured before translocated")
check(UpdateAvailability.notConfigured.configuration == nil, "configuration nil when off")

section("InstallLocation")
check(InstallLocation.isTranslocated(bundlePath: trans), "translocated true")
check(!InstallLocation.isTranslocated(bundlePath: app), "applications false")

section("BuildSettings.resolve")
check(BuildSettings.resolve(feedURL: nil, publicKey: nil) == .off, "nil nil off")
check(BuildSettings.resolve(feedURL: "", publicKey: "  ") == .off, "empty off")
check(BuildSettings.resolve(feedURL: nil, publicKey: "") == .off, "nil and empty off")
if case .invalid(let m) = BuildSettings.resolve(feedURL: goodFeed, publicKey: nil) {
  check(m.contains("UPDATE_PUBLIC_ED_KEY"), "missing key named")
} else { check(false, "only feed is invalid") }
if case .invalid(let m) = BuildSettings.resolve(feedURL: "", publicKey: goodKey) {
  check(m.contains("UPDATE_FEED_URL"), "missing feed named")
} else { check(false, "only key is invalid") }
if case .invalid(let m) = BuildSettings.resolve(feedURL: "http://example.com/x", publicKey: goodKey) {
  check(m.contains("UPDATE_FEED_URL"), "bad feed named")
} else { check(false, "bad feed invalid") }
if case .invalid(let m) = BuildSettings.resolve(feedURL: goodFeed, publicKey: key(31)) {
  check(m.contains("UPDATE_PUBLIC_ED_KEY"), "bad key named")
} else { check(false, "bad key invalid") }
check(BuildSettings.resolve(feedURL: " \(goodFeed)\n", publicKey: " \(goodKey)\n") == .on(feed: goodFeed, key: goodKey), "on with trimmed values")


// MARK: UpdateFlow

section("UpdateFlow: scheduled update, host idle")
do {
  var f = UpdateFlow()
  check(f.scheduledUpdateFound(version: "1.2", hostBusy: false) == [.remind("1.2")], "idle host: remind at once")
  check(f.pendingVersion == "1.2", "pending version set")
  check(f.remindResult(delivered: true, hostBusy: false) == [], "delivered: nothing more")
  check(f.hostActivityChanged(busy: false) == [], "no repeat on activity change")
  check(f.hostActivityChanged(busy: false) == [], "no repeat on second activity change")
}

section("UpdateFlow: scheduled update, host busy")
do {
  var f = UpdateFlow()
  check(f.scheduledUpdateFound(version: "1.2", hostBusy: true) == [], "busy host: hold the reminder")
  check(f.pendingVersion == "1.2", "pending version set while held")
  check(f.hostActivityChanged(busy: true) == [], "still busy: still held")
  check(f.hostActivityChanged(busy: false) == [.remind("1.2")], "idle: remind once")
  check(f.hostActivityChanged(busy: false) == [], "idle again: no repeat")
}

section("UpdateFlow: refused background check is held")
do {
  var f = UpdateFlow()
  f.backgroundCheckRefused()
  check(f.hostActivityChanged(busy: true) == [], "busy: held check does not run")
  check(f.hostActivityChanged(busy: false) == [.runHeldCheck], "idle: held check runs")
  check(f.hostActivityChanged(busy: false) == [], "held check runs one time")
  var g = UpdateFlow()
  check(g.hostActivityChanged(busy: false) == [], "no refused check: no held check")
  g.backgroundCheckRefused()
  check(g.hostActivityChanged(busy: false, sessionInProgress: true) == [], "session in progress: no held check")
  check(g.hostActivityChanged(busy: false) == [], "session in progress: held check is dropped")
  var h = UpdateFlow()
  h.backgroundCheckRefused()
  check(h.hostActivityChanged(busy: false, automaticChecksEnabled: false) == [], "automatic checks off: no held check")
  check(h.hostActivityChanged(busy: false) == [], "automatic checks off: held check is dropped")
  var i = UpdateFlow()
  i.backgroundCheckRefused()
  i.backgroundCheckRefused()
  check(i.hostActivityChanged(busy: false) == [.runHeldCheck], "two refused checks: one held check")
}

section("UpdateFlow: remind failed")
do {
  var f = UpdateFlow()
  _ = f.scheduledUpdateFound(version: "1.2", hostBusy: false)
  check(f.remindResult(delivered: false, hostBusy: false) == [.showSparkleWindow], "idle: show Sparkle window")
  check(f.hostActivityChanged(busy: false) == [], "fallback runs once")
  var g = UpdateFlow()
  _ = g.scheduledUpdateFound(version: "1.2", hostBusy: false)
  check(g.remindResult(delivered: false, hostBusy: true) == [], "busy: fallback waits")
  check(g.hostActivityChanged(busy: true) == [], "busy: still waits")
  check(g.hostActivityChanged(busy: false) == [.showSparkleWindow], "idle: fallback runs")
  check(g.hostActivityChanged(busy: false) == [], "fallback runs once only")
}

section("UpdateFlow: attention and end of session")
do {
  var f = UpdateFlow()
  _ = f.scheduledUpdateFound(version: "1.2", hostBusy: false)
  _ = f.remindResult(delivered: true, hostBusy: false)
  check(f.attention() == [.clearReminder], "attention clears the reminder")
  check(f.attention() == [], "second attention: nothing")
  check(f.pendingVersion == "1.2", "attention keeps the pending version")
  check(f.sessionFinished() == [], "reminder already cleared")
  check(f.pendingVersion == nil, "session end clears the pending version")

  var g = UpdateFlow()
  _ = g.scheduledUpdateFound(version: "1.3", hostBusy: false)
  _ = g.remindResult(delivered: true, hostBusy: false)
  check(g.sessionFinished() == [.clearReminder], "session end clears a sent reminder")
  check(g.pendingVersion == nil, "pending cleared")

  var h = UpdateFlow()
  _ = h.scheduledUpdateFound(version: "1.4", hostBusy: true)
  check(h.attention() == [], "held reminder was never sent: nothing to clear")
  check(h.hostActivityChanged(busy: false) == [], "attention cancels the held reminder")

  var i = UpdateFlow()
  _ = i.scheduledUpdateFound(version: "1.5", hostBusy: false)
  _ = i.remindResult(delivered: false, hostBusy: true)
  _ = i.sessionFinished()
  check(i.hostActivityChanged(busy: false) == [], "session end cancels a waiting fallback")
}

section("UpdateFlow: new update replaces the old one")
do {
  var f = UpdateFlow()
  _ = f.scheduledUpdateFound(version: "1.2", hostBusy: false)
  _ = f.remindResult(delivered: true, hostBusy: false)
  check(f.scheduledUpdateFound(version: "1.3", hostBusy: false) == [.remind("1.3")], "new version: one new reminder")
  check(f.pendingVersion == "1.3", "pending version follows")
}

section("UpdateFlow: postponed install")
do {
  var f = UpdateFlow()
  check(f.postponeAsked(busy: false) == false, "idle: do not postpone")
  check(f.hostActivityChanged(busy: false) == [], "nothing kept: nothing to run")
  check(f.postponeAsked(busy: true) == true, "busy: postpone")
  check(f.hostActivityChanged(busy: true) == [], "busy: keep waiting")
  check(f.hostActivityChanged(busy: false) == [.runPostponedInstall], "idle: run once")
  check(f.hostActivityChanged(busy: false) == [], "second call: nothing")
  check(f.sessionFinished() == [], "no stray action")
  var g = UpdateFlow()
  _ = g.postponeAsked(busy: true)
  check(g.sessionFinished() == [], "session end keeps the postponed install")
  check(g.hostActivityChanged(busy: false) == [.runPostponedInstall], "postponed install still runs")
}

do {
  section("UpdateVersionText: the build number tells two releases apart")
  check(UpdateVersionText.display(short: "0.1.0", build: "1001") == "0.1.0 (1001)", "short and build")
  check(UpdateVersionText.display(short: "0.2.0", build: "0.2.0") == "0.2.0", "same text is shown one time")
  check(UpdateVersionText.display(short: " ", build: "1001") == "1001", "no short version gives the build")
  check(UpdateVersionText.display(short: "0.2.0", build: "") == "0.2.0", "no build gives the short version")
}

print("\(checks) checks, \(failures) failures")
exit(failures == 0 ? 0 : 1)
