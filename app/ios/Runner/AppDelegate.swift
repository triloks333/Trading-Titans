import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    keepChatsOutOfBackups()
    GeneratedPluginRegistrant.register(with: self)
    if let messenger = registrar(forPlugin: "TTScreenCapture")?.messenger() {
      watchScreenshots(FlutterMethodChannel(name: "tt/screen_capture", binaryMessenger: messenger))
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  /// Saved chats (lib/services/chat_archive.dart) stay on the phone and never go to iCloud.
  private func keepChatsOutOfBackups() {
    let files = FileManager.default
    guard var chats = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
      .appendingPathComponent("chat_history", isDirectory: true) else { return }
    try? files.createDirectory(at: chats, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? chats.setResourceValues(values)
  }

  /// Tells Dart a screenshot was taken, and copies the screen when it holds a web
  /// page, which Flutter cannot draw itself.
  private func watchScreenshots(_ channel: FlutterMethodChannel) {
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "capture" else { return result(FlutterMethodNotImplemented) }
      guard let window = self?.window else { return result(nil) }
      var drawn = false
      let png = UIGraphicsImageRenderer(bounds: window.bounds).pngData { _ in
        drawn = window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
      }
      result(drawn ? FlutterStandardTypedData(bytes: png) : nil)
    }
    NotificationCenter.default.addObserver(
      forName: UIApplication.userDidTakeScreenshotNotification, object: nil, queue: .main
    ) { _ in channel.invokeMethod("screenshot", arguments: nil) }
  }
}
