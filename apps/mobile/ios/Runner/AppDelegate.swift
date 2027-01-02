import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Notices that arrive while the app is open, and taps on any of them, come
    // here and go on to the plugins. Set before the start is over, or the tap
    // that opened the app is lost.
    UNUserNotificationCenter.current().delegate = self
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    DeviceProof.register(messenger: engineBridge.applicationRegistrar.messenger())
    prepareForPushes(engineBridge.pluginRegistry)
    registerShownNotices(messenger: engineBridge.applicationRegistrar.messenger())
    let channel = FlutterMethodChannel(name: "hellodoctor/build_metadata",
      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    channel.setMethodCallHandler { call, result in
      guard call.method == "get" else { result(FlutterMethodNotImplemented); return }
      result([
        "app_version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
        "build_number": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
      ])
    }
  }

  /// Firebase's plugin asks Apple for the phone's address when the app "did
  /// finish launching". In an app with scenes the plugins are registered after
  /// that moment, so it never did, and no push could arrive. Told here instead,
  /// once. firebase_messaging 16.7.0 does this itself: remove it with that
  /// update.
  private func prepareForPushes(_ registry: FlutterPluginRegistry) {
    let launched = UIApplication.didFinishLaunchingNotification
    let prepare = NSSelectorFromString("application_onDidFinishLaunchingNotification:")
    guard let push = registry.valuePublished(byPlugin: "FLTFirebaseMessagingPlugin") as? NSObject,
      push.responds(to: prepare)
    else { return }
    NotificationCenter.default.removeObserver(push, name: launched, object: nil)
    push.perform(prepare, with: NSNotification(name: launched, object: UIApplication.shared))
  }

  /// Sign-out: takes the server's notices off the lock screen, so the next
  /// person to pick up the phone does not see them. Personal reminders stay.
  private func registerShownNotices(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "hellodoctor/shown_notices", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "clear" else { result(FlutterMethodNotImplemented); return }
      let center = UNUserNotificationCenter.current()
      center.getDeliveredNotifications { shown in
        center.removeDeliveredNotifications(
          withIdentifiers: shown.map { $0.request }
            .filter { !$0.content.categoryIdentifier.hasPrefix("patient_reminder") }
            .map { $0.identifier })
        DispatchQueue.main.async { result(nil) }
      }
    }
  }
}
