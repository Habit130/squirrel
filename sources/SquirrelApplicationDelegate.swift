//
//  SquirrelApplicationDelegate.swift
//  Squirrel
//
//  Created by Leo Liu on 5/6/24.
//

import UserNotifications
import AppKit
import InputMethodKit

enum SquirrelUpdateChannel {
  static let repositoryOwner = "Habit130"
  static let feedURL: URL? = nil
  static let publicEDKey: String? = nil
  static let automaticChecksEnabled = false
  static let manualChecksEnabled = false

  static func validate() {
    assert(repositoryOwner == "Habit130")
    assert(feedURL == nil)
    assert(publicEDKey == nil)
    assert(!automaticChecksEnabled)
    assert(!manualChecksEnabled)
  }
}

final class SquirrelApplicationDelegate: NSObject, NSApplicationDelegate {
  static let rimeWikiURL = URL(string: "https://github.com/rime/home/wiki")!
  static let notificationIdentifier = "SquirrelNotification"

  let rimeAPI: RimeApi_stdbool = rime_get_api_stdbool().pointee
  // librime calls are illegal after finalize until the next initialize.
  private(set) var rimeAvailable = false
  private var finalizingSessions = false
  var acceptsInput: Bool { rimeAvailable && !finalizingSessions }
  // IMK may publish another client's first page before deactivating
  // the previous one. Panel ownership alone cannot enumerate sessions.
  let inputControllers = NSHashTable<SquirrelInputController>.weakObjects()
  var config: SquirrelConfig?
  var panel: SquirrelPanel?
  var enableNotifications = false
  var showStatusIcon: Bool = true
  var statusItem: NSStatusItem?

  func applicationWillFinishLaunching(_ notification: Notification) {
    SquirrelUpdateChannel.validate()
    panel = SquirrelPanel(position: .zero)
    refreshStatusItem()
    addObservers()
  }

  func applicationWillTerminate(_ notification: Notification) {
    // swiftlint:disable:next notification_center_detachment
    NotificationCenter.default.removeObserver(self)
    DistributedNotificationCenter.default().removeObserver(self)
    panel?.hide()
    if let item = statusItem {
      NSStatusBar.system.removeStatusItem(item)
      statusItem = nil
    }
  }

  func updateStatusIcon(asciiMode: Bool, schemaLabel: String?) {
    DispatchQueue.main.async { [weak self] in
      self?.applyStatusIcon(asciiMode: asciiMode, schemaLabel: schemaLabel)
    }
  }

  func deploy() {
    print("Start maintenance...")
    applyGlobalLifecycle(.deploy)
  }

  func syncUserData() {
    print("Sync user data")
    applyGlobalLifecycle(.syncUserData)
  }

  func openLogFolder() {
    NSWorkspace.shared.open(SquirrelApp.logDir)
  }

  func openRimeFolder() {
    NSWorkspace.shared.open(SquirrelApp.userDir)
  }

  func openWiki() {
    NSWorkspace.shared.open(Self.rimeWikiURL)
  }

  static func showMessage(msgText: String?) {
    let center = UNUserNotificationCenter.current()
    center.requestAuthorization(options: [.alert, .provisional]) { _, error in
      if let error = error {
        print("User notification authorization error: \(error.localizedDescription)")
      }
    }
    center.getNotificationSettings { settings in
      if (settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional) && settings.alertSetting == .enabled {
        let content = UNMutableNotificationContent()
        content.title = NSLocalizedString("Squirrel", comment: "")
        if let msgText = msgText {
          content.subtitle = msgText
        }
        content.interruptionLevel = .active
        let request = UNNotificationRequest(identifier: Self.notificationIdentifier, content: content, trigger: nil)
        center.add(request) { error in
          if let error = error {
            print("User notification request error: \(error.localizedDescription)")
          }
        }
      }
    }
  }

  func installRimeNotificationHandler() {
    rimeAPI.set_notification_handler(notificationHandler, Unmanaged.passUnretained(self).toOpaque())
  }

  func setupRime() {
    createDirIfNotExist(path: SquirrelApp.userDir)
    createDirIfNotExist(path: SquirrelApp.logDir)
    // Expose the log directory to librime plugins.
    setenv("RIME_LOG_DIR", SquirrelApp.logDir.path(), 1)
    installRimeNotificationHandler()

    var squirrelTraits = RimeTraits.rimeStructInit()
    // Fixture directories are nil in production, so this stays the daily path.
    let sharedPath = SquirrelApp.fixtureSharedSupportDirectory?.path ?? Bundle.main.sharedSupportPath!
    squirrelTraits.setCString(sharedPath, to: \.shared_data_dir)
    squirrelTraits.setCString(SquirrelApp.userDir.path(), to: \.user_data_dir)
    squirrelTraits.setCString(SquirrelApp.logDir.path(), to: \.log_dir)
    squirrelTraits.setCString("Squirrel", to: \.distribution_code_name)
    squirrelTraits.setCString("鼠鬚管", to: \.distribution_name)
    let bundleVersion = Bundle.main.object(forInfoDictionaryKey: kCFBundleVersionKey as String) as? String ?? "0"
    squirrelTraits.setCString(bundleVersion, to: \.distribution_version)
    squirrelTraits.setCString("rime.squirrel", to: \.app_name)
    rimeAPI.setup(&squirrelTraits)
  }

  func startRime(fullCheck: Bool) {
    print("Initializing la rime...")
    rimeAPI.initialize(nil)
    rimeAvailable = true
    if rimeAPI.start_maintenance(fullCheck) {
      _ = rimeAPI.deploy_config_file("squirrel.yaml", "config_version")
    }
  }

  func loadSettings() {
    config = SquirrelConfig()
    if !config!.openBaseConfig() {
      return
    }

    enableNotifications = config!.getString("show_notifications_when") != "never"
    showStatusIcon = config!.getBool("status_icon/show") ?? true
    refreshStatusItem()
    if let panel = panel, let config = self.config {
      panel.load(config: config, forDarkMode: false)
      panel.load(config: config, forDarkMode: true)
    }
  }

  func loadSettings(for schemaID: String) {
    if schemaID.count == 0 || schemaID.first == "." {
      return
    }
    let schema = SquirrelConfig()
    if let panel = panel, let config = self.config {
      if schema.open(schemaID: schemaID, baseConfig: config) && schema.has(section: "style") {
        panel.load(config: schema, forDarkMode: false)
        panel.load(config: schema, forDarkMode: true)
      } else {
        panel.load(config: config, forDarkMode: false)
        panel.load(config: config, forDarkMode: true)
      }
    }
    schema.close()
  }

  // Detect repeated launches that may indicate a bad configuration loop.
  func problematicLaunchDetected() -> Bool {
    var detected = false
    let logFile = FileManager.default.temporaryDirectory.appendingPathComponent("squirrel_launch.json", conformingTo: .json)
    do {
      let archive = try Data(contentsOf: logFile, options: [.uncached])
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .millisecondsSince1970
      let previousLaunch = try decoder.decode(Date.self, from: archive)
      if previousLaunch.timeIntervalSinceNow >= -2 {
        detected = true
      }
    } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {

    } catch {
      print("Error occurred during processing launch time archive: \(error.localizedDescription)")
      return detected
    }
    do {
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .millisecondsSince1970
      let record = try encoder.encode(Date.now)
      try record.write(to: logFile)
    } catch {
      print("Error occurred during saving launch time to archive: \(error.localizedDescription)")
    }
    return detected
  }

  func addObservers() {
    let center = NSWorkspace.shared.notificationCenter
    center.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: nil, using: workspaceWillPowerOff)

    let notifCenter = DistributedNotificationCenter.default()
    notifCenter.addObserver(forName: .init("SquirrelReloadNotification"), object: nil, queue: nil, using: rimeNeedsReload)
    notifCenter.addObserver(forName: .init("SquirrelSyncNotification"), object: nil, queue: nil, using: rimeNeedsSync)
    notifCenter.addObserver(forName: .init("SquirrelToggleASCIIModeNotification"), object: nil, queue: nil, using: rimeToggleASCIIMode)
    notifCenter.addObserver(forName: .init("SquirrelGetASCIIModeNotification"), object: nil, queue: nil, using: rimeGetASCIIMode)
    notifCenter.addObserver(forName: .init(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main) { [weak self] _ in
      self?.updateStatusItemVisibility()
      self?.finalizeStrandedComposition()
    }
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    print("Squirrel is quitting.")
    applyGlobalLifecycle(.terminate)
    return .terminateNow
  }

  func applyGlobalLifecycle(_ operation: GlobalLifecycleOperation) {
    whileFinalizingSessions { CompositionFinalization.perform(operation, on: self) }
  }

  private func whileFinalizingSessions(_ body: () -> Void) {
    // insertText can synchronously deliver a new event to any controller.
    // Do not consume it while switching away or closing those sessions.
    let wasFinalizing = finalizingSessions
    finalizingSessions = true
    defer { finalizingSessions = wasFinalizing }
    body()
  }

  func finalizeStrandedComposition(inputSourceID: String? = SquirrelInstaller.currentInputSourceID()) {
    // Even two switches within Squirrel can return to the original mode
    // before the read finishes, without IMK ever calling deactivateServer.
    let controllers = inputControllers.allObjects
    for controller in controllers { controller.cancelRollingCommit() }
    guard inputSourceID?.hasPrefix("im.rime.inputmethod.Squirrel") != true else { return }
    // A TIS switch away on macOS 26 can leave an unfinished composition
    // behind (#1140). Explicit IMK deactivation has already consumed it.
    whileFinalizingSessions {
      for controller in controllers {
        // IMK's initial client can be stale after controller reuse.
        controller.deactivateServer(nil)
      }
    }
  }

}

extension RimeStringSlice {
  /// Bridge the slice's pointer + length to a Swift String, honoring `.length`.
  /// librime clips `.length` to the first Unicode character for abbreviated labels
  /// when no explicit `abbrev:` field is defined, so reading past `.length` (e.g. with
  /// `String(cString:)`) would incorrectly return the full `states:` value.
  var asString: String? {
    guard let ptr = str else { return nil }
    let data = Data(bytes: UnsafeRawPointer(ptr), count: Int(length))
    return String(data: data, encoding: .utf8)
  }
}

// swiftlint:disable:next cyclomatic_complexity
private func notificationHandler(contextObject: UnsafeMutableRawPointer?, sessionId: RimeSessionId, messageTypeC: UnsafePointer<CChar>?, messageValueC: UnsafePointer<CChar>?) {
  let delegate: SquirrelApplicationDelegate = Unmanaged<SquirrelApplicationDelegate>.fromOpaque(contextObject!).takeUnretainedValue()

  let messageType = messageTypeC.map { String(cString: $0) }
  let messageValue = messageValueC.map { String(cString: $0) }

  if messageType == "deploy" {
    switch messageValue {
    case "start":
      SquirrelApplicationDelegate.showMessage(msgText: NSLocalizedString("deploy_start", comment: ""))
    case "success":
      SquirrelApplicationDelegate.showMessage(msgText: NSLocalizedString("deploy_success", comment: ""))
    case "failure":
      SquirrelApplicationDelegate.showMessage(msgText: NSLocalizedString("deploy_failure", comment: ""))
    default:
      break
    }
    return
  } else if messageType == "option" {
    let state = messageValue?.first != "!"
    let optionName: String?
    if state {
      optionName = messageValue
    } else if let value = messageValue {
      optionName = String(value[value.index(after: value.startIndex)...])
    } else {
      optionName = nil
    }
    if let optionName = optionName {
      optionName.withCString { name in
        func shortLabel() -> String? {
          let stateLabelShort = delegate.rimeAPI.get_state_label_abbreviated(sessionId, name, state, true)
          return stateLabelShort.asString
        }
        func longLabel() -> String? {
          let stateLabelLong = delegate.rimeAPI.get_state_label_abbreviated(sessionId, name, state, false)
          return stateLabelLong.asString
        }
        if optionName == "ascii_mode" {
          delegate.updateStatusIcon(asciiMode: state, schemaLabel: shortLabel())
        }
        if delegate.enableNotifications {
          delegate.showStatusMessage(msgTextLong: longLabel(), msgTextShort: shortLabel())
        }
      }
    }
    return
  } else if messageType == "rolling_commit_ready" || messageType == "rolling_commit_refined", let ticket = messageValue {
    // Service::Notify holds its lock until this handler returns. Reenter Rime
    // on the next main queue turn, after any intervening input can cancel.
    let received = ProcessInfo.processInfo.systemUptime
    let signal: RollingCommit.Signal = messageType == "rolling_commit_refined" ? .refined : .ready
    DispatchQueue.main.async { [weak delegate] in
      delegate?.panel?.inputController?.finishRollingCommit(ticket, for: sessionId, received: received, signal: signal)
    }
    return
  } else if messageType == "property", let messageValue = messageValue,
            let eqIndex = messageValue.firstIndex(of: "="), messageValue.first == "_" {
    let key = String(messageValue[..<eqIndex])
    let value = String(messageValue[messageValue.index(after: eqIndex)...])
    Task.detached { @MainActor in
      do {
        try delegate.panel?.inputController?.handleReservedProperty(key: key, value: value, for: sessionId)
      } catch {
        print("Error processing handleReservedProperty: \(error)")
      }
    }
    return
  }

  if delegate.enableNotifications {
    if messageType == "schema", let messageValue = messageValue, let schemaName = try? /^[^\/]*\/(.*)$/.firstMatch(in: messageValue)?.output.1 {
      delegate.showStatusMessage(msgTextLong: String(schemaName), msgTextShort: String(schemaName))
      return
    }
  }
}

private extension SquirrelApplicationDelegate {
  func showStatusMessage(msgTextLong: String?, msgTextShort: String?) {
    if !(msgTextLong ?? "").isEmpty || !(msgTextShort ?? "").isEmpty {
      panel?.updateStatus(long: msgTextLong ?? "", short: msgTextShort ?? "")
    }
  }

  func refreshStatusItem() {
    if showStatusIcon {
      if statusItem == nil {
        setupStatusItem()
      }
    } else if let item = statusItem {
      NSStatusBar.system.removeStatusItem(item)
      statusItem = nil
    }
  }

  func setupStatusItem() {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    if let button = item.button {
      button.font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
      button.toolTip = NSLocalizedString("Squirrel", comment: "")
    }
    statusItem = item
    applyStatusIcon(asciiMode: false, schemaLabel: nil)
    updateStatusItemVisibility()
  }

  func updateStatusItemVisibility() {
    guard let statusItem = statusItem else { return }
    let currentInputSourceID = SquirrelInstaller.currentInputSourceID() ?? ""
    statusItem.isVisible = currentInputSourceID.hasPrefix("im.rime.inputmethod.Squirrel")
  }

  func applyStatusIcon(asciiMode: Bool, schemaLabel: String?) {
    guard let button = statusItem?.button else { return }
    if let schemaLabel = schemaLabel, !schemaLabel.isEmpty {
      button.title = schemaLabel
    } else {
      button.title = asciiMode ? "Ａ" : "中"
    }
  }

  func shutdownRime() {
    config?.close()
    guard rimeAvailable else { return }
    rimeAPI.finalize()
    rimeAvailable = false
  }

  func workspaceWillPowerOff(_: Notification) {
    print("Finalizing before logging out.")
    applyGlobalLifecycle(.powerOff)
  }

  func rimeNeedsReload(_: Notification) {
    print("Reloading rime on demand.")
    self.deploy()
  }

  func rimeNeedsSync(_: Notification) {
    print("Sync rime on demand.")
    self.syncUserData()
  }

  func rimeToggleASCIIMode(_ notification: Notification) {
    guard let mode = notification.object as? String else { return }
    let enableASCII = mode == "ascii"

    if enableASCII {
      NotificationCenter.default.post(name: .init("SquirrelSetASCIIModeNotification"), object: true)
    } else {
      NotificationCenter.default.post(name: .init("SquirrelSetASCIIModeNotification"), object: false)
    }
  }

  func rimeGetASCIIMode(_: Notification) {
    NotificationCenter.default.post(name: .init("SquirrelReportASCIIModeNotification"), object: nil)
  }

  func createDirIfNotExist(path: URL) {
    let fileManager = FileManager.default
    if !fileManager.fileExists(atPath: path.path()) {
      do {
        try fileManager.createDirectory(at: path, withIntermediateDirectories: true)
      } catch {
        print("Error creating user data directory: \(path.path())")
      }
    }
  }
}

extension SquirrelApplicationDelegate: CompositionFinalizationHost {
  func currentCompositionState() -> CompositionFinalizationState {
    panel?.inputController?.compositionFinalizationState(rimeAvailable: rimeAvailable)
      ?? .inactive(rimeAvailable: rimeAvailable)
  }

  func applyCompositionFinalization(_ plan: CompositionFinalizationPlan) {
    let displayed = panel?.inputController
    let controllers = inputControllers.allObjects
    displayed?.applyCompositionFinalization(plan)
    for controller in controllers where controller !== displayed {
      // Earlier insertions may have reentered deactivation. Plan from
      // each session's actual remaining spelling immediately before use.
      let state = controller.compositionFinalizationState(rimeAvailable: rimeAvailable)
      controller.applyCompositionFinalization(CompositionFinalization.plan(for: state))
    }
    if displayed == nil && plan.hidePanel {
      panel?.hide()
    }
  }

  func applyBackendFollowUp(_ followUp: BackendFollowUp) {
    switch followUp {
    case .none:
      break
    case .shutdownAndReinitialize:
      shutdownRime()
      startRime(fullCheck: true)
      loadSettings()
    case .syncUserData:
      if rimeAvailable { _ = rimeAPI.sync_user_data() }
    case .cleanupAllSessions:
      if rimeAvailable { rimeAPI.cleanup_all_sessions() }
    case .shutdown:
      shutdownRime()
    }
  }
}

// IMK event registration and input menu commands. The application
// delegate owns the corresponding actions and their lifecycle.
extension SquirrelInputController {
  override func recognizedEvents(_ sender: Any!) -> Int {
    return Int(NSEvent.EventTypeMask.Element(arrayLiteral: .keyDown, .flagsChanged).rawValue)
  }

  override func menu() -> NSMenu! {
    let menu = NSMenu()
    let deploy = menu.addItem(withTitle: NSLocalizedString("Deploy", comment: "Menu item"), action: #selector(deploy), keyEquivalent: "`")
    deploy.keyEquivalentModifierMask = [.control, .option]
    menu.addItem(withTitle: NSLocalizedString("Sync user data", comment: "Menu item"), action: #selector(syncUserData), keyEquivalent: "")
    menu.addItem(withTitle: NSLocalizedString("Logs...", comment: "Menu item"), action: #selector(openLogFolder), keyEquivalent: "")
    menu.addItem(withTitle: NSLocalizedString("Settings...", comment: "Menu item"), action: #selector(openRimeFolder), keyEquivalent: "")
    menu.addItem(withTitle: NSLocalizedString("Rime Wiki...", comment: "Menu item"), action: #selector(openWiki), keyEquivalent: "")
    for item in menu.items { item.target = self }
    return menu
  }

  @objc func deploy() { NSApp.squirrelAppDelegate.deploy() }
  @objc func syncUserData() { NSApp.squirrelAppDelegate.syncUserData() }
  @objc func openLogFolder() { NSApp.squirrelAppDelegate.openLogFolder() }
  @objc func openRimeFolder() { NSApp.squirrelAppDelegate.openRimeFolder() }
  @objc func openWiki() { NSApp.squirrelAppDelegate.openWiki() }
}

extension NSApplication {
  var squirrelAppDelegate: SquirrelApplicationDelegate {
    self.delegate as! SquirrelApplicationDelegate
  }
}
