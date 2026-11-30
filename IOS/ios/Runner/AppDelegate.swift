import CloudKit
import EventKit
import EventKitUI
import Flutter
import UIKit
import UniformTypeIdentifiers
import WidgetKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Needed for CloudKit silent pushes (CKDatabaseSubscription).
    // Silent pushes require no user permission dialog.
    application.registerForRemoteNotifications()
    ResumeCover.shared.install()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if CloudKitPlugin.isAvailable,
       let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "CloudKitPlugin") {
      CloudKitPlugin.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "CalendarBridge") {
      CalendarBridge.shared.register(with: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ShareBridge") {
      ShareBridge.register(with: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WidgetBridge") {
      WidgetBridge.register(with: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PlacesPlugin") {
      PlacesPlugin.register(with: registrar)
    }
  }

  // CloudKit sends a silent push when the other device changes synced data
  // (via the CKDatabaseSubscription created in CloudKitPlugin).
  override func application(
    _ application: UIApplication,
    didReceiveRemoteNotification userInfo: [AnyHashable: Any],
    fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
  ) {
    if let dict = userInfo as? [String: Any],
       let note = CKNotification(fromRemoteNotificationDictionary: dict),
       note.notificationType == .database {
      CloudKitPlugin.shared?.notifyRemoteChange()
      completionHandler(.newData)
      return
    }
    super.application(application, didReceiveRemoteNotification: userInfo,
                      fetchCompletionHandler: completionHandler)
  }
}

// "Add to Calendar" for plans (lib/services/calendar_service.dart): opens iOS's
// own New Event sheet, prefilled. Apps cannot send invitations themselves; the
// sheet's Invitees row does. From iOS 17 the sheet runs out of process and
// needs no calendar permission; before that it needs full access.
// "Add to Reminders" has no such sheet: it asks for Reminders access once and
// saves the reminder itself (due time with an alert, weekly repeat).
final class CalendarBridge: NSObject, EKEventEditViewDelegate {
  static let shared = CalendarBridge()
  private let store = EKEventStore()
  private var pending: FlutterResult?

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "com.playground.tracker/calendar", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterMethodNotImplemented)
        return
      }
      switch call.method {
      case "addEvent": CalendarBridge.shared.addEvent(args, result: result)
      case "addReminder": CalendarBridge.shared.addReminder(args, result: result)
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func number(_ args: [String: Any], _ key: String) -> Double? {
    (args[key] as? NSNumber)?.doubleValue
  }

  private static func start(_ args: [String: Any]) -> Date {
    Date(timeIntervalSince1970: (number(args, "startMs") ?? 0) / 1000)
  }

  /// Weekly on the plan's days until its last day; nil for a one-time plan.
  private static func recurrence(_ args: [String: Any]) -> EKRecurrenceRule? {
    guard let days = args["weekdays"] as? [NSNumber], !days.isEmpty else { return nil }
    // Dart 0 = Mon … 6 = Sun; EKWeekday 1 = Sun … 7 = Sat.
    let weekdays = days.compactMap { EKWeekday(rawValue: ($0.intValue + 1) % 7 + 1) }
    var end: EKRecurrenceEnd?
    if let until = number(args, "untilMs") {
      end = EKRecurrenceEnd(end: Date(timeIntervalSince1970: until / 1000))
    }
    return EKRecurrenceRule(
      recurrenceWith: .weekly,
      interval: 1,
      daysOfTheWeek: weekdays.map { EKRecurrenceDayOfWeek($0) },
      daysOfTheMonth: nil,
      monthsOfTheYear: nil,
      weeksOfTheYear: nil,
      daysOfTheYear: nil,
      setPositions: nil,
      end: end)
  }

  private func addReminder(_ args: [String: Any], result: @escaping FlutterResult) {
    let done: (Bool) -> Void = { granted in
      DispatchQueue.main.async {
        result(granted ? CalendarBridge.saveReminder(args) : "denied")
      }
    }
    if #available(iOS 17.0, *) {
      store.requestFullAccessToReminders { granted, _ in done(granted) }
    } else {
      store.requestAccess(to: .reminder) { granted, _ in done(granted) }
    }
  }

  private static func saveReminder(_ args: [String: Any]) -> String {
    // A store made before access was granted can see no lists; use a new one.
    let store = EKEventStore()
    guard let list = store.defaultCalendarForNewReminders() else { return "unavailable" }
    let start = start(args)
    let reminder = EKReminder(eventStore: store)
    reminder.calendar = list
    reminder.title = args["title"] as? String
    reminder.notes = args["notes"] as? String
    reminder.dueDateComponents = Calendar.current.dateComponents(
      [.year, .month, .day, .hour, .minute], from: start)
    reminder.addAlarm(EKAlarm(absoluteDate: start))
    if let rule = recurrence(args) {
      reminder.recurrenceRules = [rule]
    }
    do {
      try store.save(reminder, commit: true)
      return "saved"
    } catch {
      return "error"
    }
  }

  private func addEvent(_ args: [String: Any], result: @escaping FlutterResult) {
    if #available(iOS 17.0, *) {
      present(args, result: result)
      return
    }
    store.requestAccess(to: .event) { granted, _ in
      DispatchQueue.main.async {
        if granted {
          self.present(args, result: result)
        } else {
          result("denied")
        }
      }
    }
  }

  private func present(_ args: [String: Any], result: @escaping FlutterResult) {
    guard pending == nil, let top = CalendarBridge.topViewController() else {
      result("unavailable")
      return
    }
    let event = EKEvent(eventStore: store)
    event.title = args["title"] as? String
    event.notes = args["notes"] as? String
    let start = CalendarBridge.start(args)
    event.startDate = start
    event.endDate = start.addingTimeInterval(
      (CalendarBridge.number(args, "durationMin") ?? 60) * 60)
    if let rule = CalendarBridge.recurrence(args) {
      event.recurrenceRules = [rule]
    }

    let editor = EKEventEditViewController()
    editor.eventStore = store
    editor.event = event
    editor.editViewDelegate = self
    pending = result
    top.present(editor, animated: true)
  }

  func eventEditViewController(
    _ controller: EKEventEditViewController,
    didCompleteWith action: EKEventEditViewAction
  ) {
    controller.dismiss(animated: true)
    pending?(action == .saved ? "saved" : "cancelled")
    pending = nil
  }

  private static func topViewController() -> UIViewController? {
    let window = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .first { $0.isKeyWindow }
    var top = window?.rootViewController
    while let presented = top?.presentedViewController {
      top = presented
    }
    return top
  }
}

// Home Screen widgets (ios/PlaygroundWidgets): lib/services/widget_service.dart
// sends their data as JSON. It goes into the App Group the widget extension
// reads, then the widgets redraw. Without the App Group entitlement (a
// development install) the write lands in the app's own defaults: harmless.
enum WidgetBridge {
  static let appGroup = "group.com.playground.tracker"

  static func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "com.playground.tracker/widget", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "update", let json = call.arguments as? String else {
        result(FlutterMethodNotImplemented)
        return
      }
      UserDefaults(suiteName: appGroup)?.set(json, forKey: "widget_data")
      WidgetCenter.shared.reloadAllTimelines()
      result(nil)
    }
  }
}

// Settings › Export and Save a backup (lib/services/export_service.dart,
// backup_service.dart): hands a file the app wrote to iOS's share sheet
// (Save to Files, Mail, AirDrop). Also opens the Files picker for a restore.
enum ShareBridge {
  static func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "com.playground.tracker/share", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "shareFile":
        guard let args = call.arguments as? [String: Any],
              let path = args["path"] as? String else {
          result(FlutterMethodNotImplemented)
          return
        }
        shareFile(path, result: result)
      case "pickFile":
        BackupFilePicker.shared.pick(result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// The screen on top, to present a sheet from.
  static func topViewController() -> UIViewController? {
    let window = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .first { $0.isKeyWindow }
    var top = window?.rootViewController
    while let presented = top?.presentedViewController {
      top = presented
    }
    return top
  }

  private static func shareFile(_ path: String, result: @escaping FlutterResult) {
    guard let presenter = topViewController() else {
      result(FlutterError(code: "NO_VC", message: "Nothing to present from", details: nil))
      return
    }
    let sheet = UIActivityViewController(
      activityItems: [URL(fileURLWithPath: path)], applicationActivities: nil)
    // iPhone only, but an iPad running the iPhone app still wants an anchor.
    sheet.popoverPresentationController?.sourceView = presenter.view
    sheet.popoverPresentationController?.sourceRect = CGRect(
      x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0, height: 0)
    presenter.present(sheet, animated: true)
    result(nil)
  }
}

// "Restore from a backup" (lib/services/backup_service.dart): the Files
// picker for one file. asCopy puts a copy inside the app, so Dart can read
// it without security-scoped access; its path goes back, or nil on cancel.
// Any file can be picked (Mail or a cloud drive may have renamed it); Dart
// says so when it isn't a backup.
final class BackupFilePicker: NSObject, UIDocumentPickerDelegate {
  static let shared = BackupFilePicker()
  private var pending: FlutterResult?

  func pick(result: @escaping FlutterResult) {
    guard pending == nil else {
      result(FlutterError(code: "BUSY", message: "The file picker is already open", details: nil))
      return
    }
    guard let presenter = ShareBridge.topViewController() else {
      result(FlutterError(code: "NO_VC", message: "Nothing to present from", details: nil))
      return
    }
    let picker = UIDocumentPickerViewController(
      forOpeningContentTypes: [.json, .data], asCopy: true)
    picker.delegate = self
    picker.allowsMultipleSelection = false
    pending = result
    presenter.present(picker, animated: true)
  }

  func documentPicker(
    _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
  ) {
    finish(urls.first?.path)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finish(nil)
  }

  private func finish(_ path: String?) {
    pending?(path)
    pending = nil
  }
}

// FlutterViewController drops its drawing surface when the scene enters the
// background and recreates it only once the scene is active again
// (appOrSceneBecameActive). Until then the bare view shows: the white seen in
// the app switcher, during the return animation, and for as long as the scene
// stays inactive (Face ID, banners). ResumeCover lays a snapshot of the last
// frame over the Flutter view as the scene deactivates, and lifts it once
// Flutter is displaying UI again — or after 5 s regardless, so a real stall
// still shows.
final class ResumeCover: NSObject {
  static let shared = ResumeCover()

  private var cover: UIView?
  private weak var watched: FlutterViewController?
  private var watchdog: DispatchWorkItem?

  func install() {
    let center = NotificationCenter.default
    center.addObserver(forName: UIScene.willDeactivateNotification, object: nil, queue: .main) {
      [weak self] note in self?.coverIfShowingUI(note.object as? UIWindowScene)
    }
    center.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) {
      [weak self] _ in self?.sceneActivated()
    }
  }

  private func flutterViewController(_ scene: UIWindowScene?) -> FlutterViewController? {
    let window = scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
    return window?.rootViewController as? FlutterViewController
  }

  private func coverIfShowingUI(_ scene: UIWindowScene?) {
    guard cover == nil, let vc = flutterViewController(scene), vc.isDisplayingFlutterUI,
          let snapshot = vc.view.snapshotView(afterScreenUpdates: false) else { return }
    snapshot.frame = vc.view.bounds
    snapshot.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    vc.view.addSubview(snapshot)
    cover = snapshot
    if watched !== vc {
      watched?.removeObserver(self, forKeyPath: "displayingFlutterUI")
      vc.addObserver(self, forKeyPath: "displayingFlutterUI", options: [.new], context: nil)
      watched = vc
    }
  }

  private func sceneActivated() {
    guard cover != nil else { return }
    if watched?.isDisplayingFlutterUI == true {
      // Never lost its surface (Control Center, a banner): nothing to wait for.
      lift()
      return
    }
    watchdog?.cancel()
    let item = DispatchWorkItem { [weak self] in self?.lift() }
    watchdog = item
    DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: item)
  }

  override func observeValue(
    forKeyPath keyPath: String?, of object: Any?,
    change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?
  ) {
    guard keyPath == "displayingFlutterUI", (change?[.newKey] as? Bool) == true else { return }
    DispatchQueue.main.async { [weak self] in self?.lift() }
  }

  private func lift() {
    guard let view = cover else { return }
    cover = nil
    watchdog?.cancel()
    watchdog = nil
    UIView.animate(withDuration: 0.15, animations: { view.alpha = 0 }) { _ in view.removeFromSuperview() }
  }
}
