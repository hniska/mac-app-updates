import AppUpdatesCore
import Combine
import Foundation
import OSLog
import Sparkle

/// A thin layer on Sparkle for apps that must never be interrupted by an update.
///
/// This type is not an `ObservableObject` and publishes nothing. A host menu closes
/// whenever an object that it observes publishes. Only `Settings` publishes.
///
/// How the Sparkle callbacks arrive on the main actor:
/// - `SPUUpdaterDelegate` is marked `NS_SWIFT_UI_ACTOR`, so its methods are main-actor
///   methods in Swift and need no bridge.
/// - `SPUStandardUserDriverDelegate` has no actor mark. Its methods are `nonisolated` and
///   use `MainActor.assumeIsolated`, because Sparkle calls them on the main thread.
///
/// Where the host must protect its own quit: `updater(_:shouldPostponeRelaunchForUpdate:untilInvokingBlock:)`
/// is NOT called on these paths. Sparkle then installs when the app quits, busy or not.
/// - The user quits the app (or the system does) while an update waits to install on quit.
///   Sparkle's installer tool then installs after the app ends.
/// - The delegate method is asked only once for each install. After the kept block ran,
///   Sparkle does not ask again.
/// - `updaterShouldRelaunchApplication(_:)` says no. This wrapper does not do that.
/// - The header says the method "may also not be called if the application is not going
///   to relaunch after it terminates".
/// - The header says it is not called "if the user didn't relaunch on the previous update".
/// Automatic download is off, so the install-on-quit path starts only after the user
/// chose "Install on Quit" in Sparkle's own window. The host should still not end a
/// recording by quitting without a question.
@MainActor
public final class AppUpdater: NSObject {
  public let availability: UpdateAvailability
  public let settings: Settings

  private let configuration: UpdateConfiguration?
  private let hostIsBusy: @MainActor () -> Bool
  private let remind: @MainActor (String) -> Bool
  private let clearReminder: @MainActor () -> Void
  private let log: Logger
  private var controller: SPUStandardUpdaterController?
  private var flow = UpdateFlow()
  private var keptInstall: (() -> Void)?

  /// Returns nil only when the build is not configured. No Sparkle object exists then,
  /// so no request leaves the app and Sparkle shows no "misconfigured" alert.
  /// For `.unavailable` the object exists but has no Sparkle object. It does nothing.
  public static func make(
    bundle: Bundle = .main,
    hostIsBusy: @escaping @MainActor () -> Bool,
    remind: @escaping @MainActor (_ version: String) -> Bool,
    clearReminder: @escaping @MainActor () -> Void
  ) -> AppUpdater? {
    let availability = UpdateConfiguration.read(bundle: bundle)
    if availability == .notConfigured { return nil }
    return AppUpdater(
      availability: availability, bundle: bundle, hostIsBusy: hostIsBusy,
      remind: remind, clearReminder: clearReminder)
  }

  private init(
    availability: UpdateAvailability,
    bundle: Bundle,
    hostIsBusy: @escaping @MainActor () -> Bool,
    remind: @escaping @MainActor (String) -> Bool,
    clearReminder: @escaping @MainActor () -> Void
  ) {
    self.availability = availability
    self.configuration = availability.configuration
    self.hostIsBusy = hostIsBusy
    self.remind = remind
    self.clearReminder = clearReminder
    self.log = Logger(subsystem: bundle.bundleIdentifier ?? "AppUpdates", category: "updates")
    self.settings = Settings()
    super.init()
    if case .ready = availability {
      // Not started here. `start()` sets the safe values first.
      let controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
      self.controller = controller
      settings.attach(controller.updater)
    } else {
      log.error("Updates are unavailable: \(String(describing: availability), privacy: .public)")
    }
  }

  /// Starts Sparkle. Throws when Sparkle cannot start. Does nothing when updates are unavailable.
  public func start() throws {
    guard let updater = controller?.updater else { return }
    // A feed URL in the user defaults would beat the compiled one.
    updater.clearFeedURLFromUserDefaults()
    // The user must always be asked before an install. Sparkle ignores this setter when
    // `SUAllowsAutomaticUpdates` is NO, and then also hides the checkbox for it.
    updater.automaticallyDownloadsUpdates = false
    do {
      try updater.start()
    } catch {
      log.error("Updater did not start: \(error.localizedDescription, privacy: .public)")
      throw error
    }
    settings.refresh()
    log.info("Updater started")
  }

  /// A check that the user asked for. Sparkle shows its window in front.
  public func checkForUpdates() {
    guard let updater = controller?.updater else { return }
    updater.checkForUpdates()
  }

  /// The host calls this when work starts or ends. It reads `hostIsBusy` again.
  /// It is safe to call it many times: each held thing runs once.
  public func hostActivityChanged() {
    let updater = controller?.updater
    run(flow.hostActivityChanged(
      busy: hostIsBusy(),
      sessionInProgress: updater?.sessionInProgress ?? false,
      automaticChecksEnabled: updater?.automaticallyChecksForUpdates ?? false))
  }

  // MARK: Actions

  private func run(_ actions: [UpdateFlow.Action]) {
    for action in actions {
      switch action {
      case .remind(let version):
        let delivered = remind(version)
        log.info("Reminder sent for version \(version, privacy: .public), delivered: \(delivered)")
        run(flow.remindResult(delivered: delivered, hostBusy: hostIsBusy()))
      case .showSparkleWindow:
        log.info("Reminder not shown by the host. Showing the Sparkle window")
        controller?.updater.checkForUpdates()
      case .runPostponedInstall:
        guard let install = keptInstall else { continue }
        keptInstall = nil
        log.info("Host is idle. Running the postponed install")
        install()
      case .clearReminder:
        clearReminder()
      case .runHeldCheck:
        log.info("Host is idle. Running the scheduled check that was refused")
        controller?.updater.checkForUpdatesInBackground()
      }
    }
    settings.pendingVersion = flow.pendingVersion
  }
}

// MARK: Updater delegate (main actor by Sparkle's own annotation)

extension AppUpdater: SPUUpdaterDelegate {
  // SPUUpdaterDelegate.h:123
  public func feedURLString(for updater: SPUUpdater) -> String? {
    configuration?.feedURL.absoluteString
  }

  // SPUUpdaterDelegate.h:149. The host sets SUEnableAutomaticChecks, so this is not asked.
  public func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool {
    false
  }

  // SPUUpdaterDelegate.h:87. In Swift the method throws instead of returning NO.
  public func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
    // Only a check that the user started may run while the host is busy.
    guard updateCheck != .updates, hostIsBusy() else { return }
    log.info("Update check refused: the host is busy. It runs again when the host is idle")
    // Sparkle counts a refused check as done. The flow holds it and runs it when idle.
    if updateCheck == .updatesInBackground { flow.backgroundCheckRefused() }
    throw NSError(
      domain: "AppUpdates", code: 1,
      userInfo: [NSLocalizedDescriptionKey: "The app is busy. The update check runs when the app is idle."])
  }

  // SPUUpdaterDelegate.h:356
  public func updater(
    _ updater: SPUUpdater,
    shouldPostponeRelaunchForUpdate item: SUAppcastItem,
    untilInvokingBlock installHandler: @escaping () -> Void
  ) -> Bool {
    let postpone = flow.postponeAsked(busy: hostIsBusy())
    if postpone {
      keptInstall = installHandler
      log.info("Install postponed: the host is busy")
    }
    return postpone
  }

  // SPUUpdaterDelegate.h:271. Install and skip end what the reminder was for.
  public func updater(
    _ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice,
    forUpdate updateItem: SUAppcastItem, state: SPUUserUpdateState
  ) {
    if choice == .dismiss { return }
    run(flow.attention())
    run(flow.sessionFinished())
  }
}

// MARK: User driver delegate (gentle reminders)

extension AppUpdater: SPUStandardUserDriverDelegate {
  // SPUStandardUserDriverDelegate.h:102
  public nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

  // SPUStandardUserDriverDelegate.h:134. No: this class shows scheduled updates, not Sparkle.
  public nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
    _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
  ) -> Bool {
    false
  }

  // SPUStandardUserDriverDelegate.h:161
  public nonisolated func standardUserDriverWillHandleShowingUpdate(
    _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
  ) {
    // Sparkle shows a check that the user started by itself. Only scheduled ones come to us.
    guard !handleShowingUpdate, !state.userInitiated else { return }
    let version = UpdateVersionText.display(
      short: update.displayVersionString, build: update.versionString)
    MainActor.assumeIsolated {
      run(flow.scheduledUpdateFound(version: version, hostBusy: hostIsBusy()))
    }
  }

  // SPUStandardUserDriverDelegate.h:175
  public nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
    MainActor.assumeIsolated { run(flow.attention()) }
  }

  // SPUStandardUserDriverDelegate.h:189
  public nonisolated func standardUserDriverWillFinishUpdateSession() {
    MainActor.assumeIsolated { run(flow.sessionFinished()) }
  }
}

// MARK: Settings

extension AppUpdater {
  /// The only object that publishes. A settings view observes it. A menu must not.
  @MainActor
  public final class Settings: ObservableObject {
    /// Writes through to Sparkle.
    @Published public var automaticallyChecks: Bool = false {
      didSet {
        guard automaticallyChecks != oldValue, !syncing else { return }
        updater?.automaticallyChecksForUpdates = automaticallyChecks
      }
    }
    @Published public private(set) var canCheck: Bool = false
    /// The display version of an update that waits for the user.
    @Published public internal(set) var pendingVersion: String?

    private weak var updater: SPUUpdater?
    private var syncing = false
    private var observers: [AnyCancellable] = []

    init() {}

    func attach(_ updater: SPUUpdater) {
      self.updater = updater
      refresh()
      observers = [
        updater.publisher(for: \.canCheckForUpdates)
          .receive(on: DispatchQueue.main)
          .sink { [weak self] value in MainActor.assumeIsolated { self?.canCheck = value } },
        updater.publisher(for: \.automaticallyChecksForUpdates)
          .receive(on: DispatchQueue.main)
          .sink { [weak self] value in MainActor.assumeIsolated { self?.sync(value) } },
      ]
    }

    func refresh() {
      guard let updater else { return }
      canCheck = updater.canCheckForUpdates
      sync(updater.automaticallyChecksForUpdates)
    }

    private func sync(_ value: Bool) {
      syncing = true
      automaticallyChecks = value
      syncing = false
    }
  }
}
