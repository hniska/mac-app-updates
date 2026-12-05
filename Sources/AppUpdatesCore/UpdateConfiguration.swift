import Foundation

/// Why updates cannot run although the app asked for them.
public enum UpdateUnavailableReason: Equatable, Sendable {
  case invalidFeed
  case invalidKey
  case translocated
}

/// The answer to one question: can this app update itself now?
public enum UpdateAvailability: Equatable, Sendable {
  /// Feed and key are both absent. The feature is off, and this is not an error.
  case notConfigured
  case unavailable(UpdateUnavailableReason)
  case ready(UpdateConfiguration)

  public var configuration: UpdateConfiguration? {
    if case .ready(let configuration) = self { return configuration }
    return nil
  }
}

/// The two Info.plist values that Sparkle needs, checked before Sparkle starts.
/// A bad value must not reach Sparkle, because Sparkle then shows an error to the user.
public struct UpdateConfiguration: Equatable, Sendable {
  public static let feedURLKey = "SUFeedURL"
  public static let publicKeyKey = "SUPublicEDKey"

  public let feedURL: URL
  public let publicKey: String

  public init(feedURL: URL, publicKey: String) {
    self.feedURL = feedURL
    self.publicKey = publicKey
  }

  /// Only https is safe for a feed. Http is allowed for localhost, so local tests work.
  public static func isUsableFeed(_ text: String) -> Bool {
    guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
      let host = url.host, !host.isEmpty
    else { return false }
    if scheme == "https" { return true }
    return scheme == "http" && (host == "localhost" || host == "127.0.0.1")
  }

  /// An Ed25519 public key has 32 bytes. Any other size can never verify an update.
  public static func isUsableKey(_ text: String) -> Bool {
    guard let data = Data(base64Encoded: text) else { return false }
    return data.count == 32
  }

  /// Checks run in a fixed order, so the user sees the first real problem.
  public static func read(info: [String: Any]?, bundlePath: String) -> UpdateAvailability {
    let feed = trimmed(info?[feedURLKey])
    let key = trimmed(info?[publicKeyKey])
    if feed.isEmpty && key.isEmpty { return .notConfigured }
    guard !feed.isEmpty, isUsableFeed(feed), let url = URL(string: feed) else {
      return .unavailable(.invalidFeed)
    }
    guard !key.isEmpty, isUsableKey(key) else { return .unavailable(.invalidKey) }
    if InstallLocation.isTranslocated(bundlePath: bundlePath) {
      return .unavailable(.translocated)
    }
    return .ready(UpdateConfiguration(feedURL: url, publicKey: key))
  }

  public static func read(bundle: Bundle = .main) -> UpdateAvailability {
    read(info: bundle.infoDictionary, bundlePath: bundle.bundlePath)
  }

  private static func trimmed(_ value: Any?) -> String {
    (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
  }
}

public enum InstallLocation {
  /// macOS runs a quarantined app from a random read-only path (App Translocation).
  /// Sparkle cannot replace the app there, so the update must not start.
  public static func isTranslocated(bundlePath: String) -> Bool {
    bundlePath.contains("/AppTranslocation/")
  }
}

public enum BuildSettings {
  public enum Result: Equatable, Sendable {
    case off
    case on(feed: String, key: String)
    case invalid(String)
  }

  /// Build scripts call this before they write the values into Info.plist.
  /// A half-set pair would make an app that silently never updates, so it is an error.
  public static func resolve(feedURL: String?, publicKey: String?) -> Result {
    let feed = (feedURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let key = (publicKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if feed.isEmpty && key.isEmpty { return .off }
    if feed.isEmpty { return .invalid("UPDATE_FEED_URL is not set, but UPDATE_PUBLIC_ED_KEY is.") }
    if key.isEmpty { return .invalid("UPDATE_PUBLIC_ED_KEY is not set, but UPDATE_FEED_URL is.") }
    if !UpdateConfiguration.isUsableFeed(feed) {
      return .invalid("UPDATE_FEED_URL must be an https URL with a host.")
    }
    if !UpdateConfiguration.isUsableKey(key) {
      return .invalid("UPDATE_PUBLIC_ED_KEY must be base64 text of exactly 32 bytes.")
    }
    return .on(feed: feed, key: key)
  }
}
