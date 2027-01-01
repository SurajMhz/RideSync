// Where iOS starts the app. It connects the Dart code to the two Swift plugins
// (Bluetooth and file transfer) and keeps the music folder out of iCloud backups.

import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "RideLibraryPrivacy") {
      let channel = FlutterMethodChannel(name: "com.ridesync/library", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, reply in
        guard call.method == "excludeTracksFromBackup" else {
          reply(FlutterMethodNotImplemented)
          return
        }
        do {
          let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
          var root = support.appendingPathComponent("tracks", isDirectory: true)
          let attributes = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
          guard attributes.isDirectory == true, attributes.isSymbolicLink != true else {
            reply(FlutterError(code: "library", message: "Invalid private library", details: nil))
            return
          }
          var policy = URLResourceValues()
          policy.isExcludedFromBackup = true
          try root.setResourceValues(policy)
          reply(nil)
        } catch {
          reply(FlutterError(code: "library", message: "Could not exclude music from backup", details: nil))
        }
      }
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "RideBlePlugin") {
      RideBlePlugin.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NearbyTransferPlugin") {
      NearbyTransferPlugin.register(with: registrar)
    }
  }
}
