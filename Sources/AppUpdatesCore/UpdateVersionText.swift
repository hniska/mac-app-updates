import Foundation

/// The version text that the host shows to the user.
///
/// A release can change only the build number. Then the short version alone
/// ("0.1.0") is the same for the installed app and the update, and the user
/// cannot see a difference. Thus the build number is part of the text.
public enum UpdateVersionText {
  public static func display(short: String, build: String) -> String {
    let short = short.trimmingCharacters(in: .whitespacesAndNewlines)
    let build = build.trimmingCharacters(in: .whitespacesAndNewlines)
    if short.isEmpty { return build }
    if build.isEmpty || build == short { return short }
    return "\(short) (\(build))"
  }
}
