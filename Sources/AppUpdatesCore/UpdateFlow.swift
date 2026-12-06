import Foundation

/// The decisions about a found update, kept apart from Sparkle so they can be tested.
/// Sparkle delegate methods only translate events into these calls and run the actions.
/// A host that is busy (for example it records a meeting) must not be interrupted.
public struct UpdateFlow: Equatable, Sendable {
  public enum Action: Equatable, Sendable {
    /// Tell the user, in the host's own way, that this version is available.
    case remind(String)
    /// The host could not remind. Bring up Sparkle's own window, so the update is not invisible.
    case showSparkleWindow
    /// The host is idle now. Call the install block that Sparkle gave us.
    case runPostponedInstall
    /// Remove the reminder from the screen.
    case clearReminder
    /// A scheduled check was refused while the host was busy. Run it now, one time.
    case runHeldCheck
  }

  /// The version of a scheduled update that waits for the user.
  public private(set) var pendingVersion: String?
  /// A reminder waits until the host is idle.
  private var reminderHeld = false
  /// A reminder was sent and not cleared yet.
  private var reminderSent = false
  /// The host could not remind. The Sparkle window waits until the host is idle.
  private var fallbackWaiting = false
  /// Sparkle asked to postpone the install and the host was busy.
  private var installPostponed = false
  /// A scheduled check was refused because the host was busy. Sparkle counts it as done,
  /// so it would not run again for a full interval.
  private var checkHeld = false

  public init() {}

  /// Sparkle found an update in a scheduled check and gave the showing to us.
  public mutating func scheduledUpdateFound(version: String, hostBusy: Bool) -> [Action] {
    pendingVersion = version
    fallbackWaiting = false
    if hostBusy {
      reminderHeld = true
      return []
    }
    reminderHeld = false
    reminderSent = true
    return [.remind(version)]
  }

  /// The host answered the reminder. False means it could not show it.
  public mutating func remindResult(delivered: Bool, hostBusy: Bool) -> [Action] {
    if delivered { return [] }
    reminderSent = false
    if hostBusy {
      fallbackWaiting = true
      return []
    }
    return [.showSparkleWindow]
  }

  /// Sparkle started a scheduled (background) check and the host was busy, so it was refused.
  public mutating func backgroundCheckRefused() {
    checkHeld = true
  }

  /// The host started or ended work. Each held thing runs once, and only when the host is idle.
  /// `sessionInProgress`: Sparkle already shows an update or runs a check, so a held check
  /// has no use and is dropped. `automaticChecksEnabled`: when off, a held check is dropped.
  public mutating func hostActivityChanged(
    busy: Bool, sessionInProgress: Bool = false, automaticChecksEnabled: Bool = true
  ) -> [Action] {
    if busy { return [] }
    var actions: [Action] = []
    if checkHeld {
      checkHeld = false
      if automaticChecksEnabled && !sessionInProgress { actions.append(.runHeldCheck) }
    }
    if installPostponed {
      installPostponed = false
      actions.append(.runPostponedInstall)
    }
    if reminderHeld, let version = pendingVersion {
      reminderHeld = false
      reminderSent = true
      actions.append(.remind(version))
    } else if fallbackWaiting {
      fallbackWaiting = false
      actions.append(.showSparkleWindow)
    }
    return actions
  }

  /// The user looks at the update. The pending version stays until the session ends.
  public mutating func attention() -> [Action] {
    reminderHeld = false
    fallbackWaiting = false
    return clearSentReminder()
  }

  /// The update session ended: installed, skipped, dismissed, or failed.
  /// A postponed install is kept. The user already chose it, and it must still run.
  public mutating func sessionFinished() -> [Action] {
    pendingVersion = nil
    reminderHeld = false
    fallbackWaiting = false
    return clearSentReminder()
  }

  /// Sparkle asks to postpone the relaunch. True means the host keeps the block.
  public mutating func postponeAsked(busy: Bool) -> Bool {
    if busy { installPostponed = true }
    return busy
  }

  private mutating func clearSentReminder() -> [Action] {
    guard reminderSent else { return [] }
    reminderSent = false
    return [.clearReminder]
  }
}
