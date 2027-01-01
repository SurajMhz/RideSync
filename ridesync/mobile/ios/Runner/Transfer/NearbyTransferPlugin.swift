// Sends or receives one song file on iPhone with Google Nearby Connections, over
// the shared Wi-Fi only. local_file_transfer.dart calls connect, verify, transfer
// and cancel, in that order. The Android version is NearbyTransferPlugin.kt.

import Flutter
import Foundation
import NearbyConnections
import UIKit

final class NearbyTransferPlugin: NSObject, FlutterPlugin {
  private var active: NearbyFileSession?

  static func register(with registrar: FlutterPluginRegistrar) {
    let plugin = NearbyTransferPlugin()
    let channel = FlutterMethodChannel(
      name: "ridesync/nearby_file_transfer", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(plugin, channel: channel)
    NotificationCenter.default.addObserver(
      plugin, selector: #selector(backgrounded), name: UIApplication.didEnterBackgroundNotification,
      object: nil)
  }

  @objc private func backgrounded() {
    active?.finish("cancelled", "Keep RideSync open to transfer files.")
  }

  func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    NotificationCenter.default.removeObserver(self)
    active?.finish("cancelled", "The nearby transfer was closed.")
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    let id = args?["id"] as? String
    let session = active.flatMap { $0.id == id ? $0 : nil }
    switch call.method {
    case "connect":
      guard active == nil, UIApplication.shared.applicationState == .active else {
        result(FlutterError(code: "unavailable", message: "Open RideSync for file transfer.", details: nil))
        return
      }
      guard let id, let path = args?["path"] as? String,
        let size = (args?["size"] as? NSNumber)?.int64Value, size > 0,
        let sending = args?["sending"] as? Bool,
        let advertiserTag = args?["advertiserTag"] as? String,
        let requestTag = args?["requestTag"] as? String
      else {
        result(FlutterError(code: "invalid", message: "Invalid nearby transfer.", details: nil))
        return
      }
      let fileSession = NearbyFileSession(
        id: id, path: path, size: size, sending: sending, advertiserTag: advertiserTag,
        requestTag: requestTag, result: result, closed: { [weak self] in self?.active = nil })
      active = fileSession
      fileSession.start()
    case "verify":
      guard let session else {
        result(FlutterError(code: "cancelled", message: "The nearby transfer ended.", details: nil))
        return
      }
      session.verify(args?["code"] as? String, result)
    case "transfer":
      guard let session else {
        result(FlutterError(code: "cancelled", message: "The nearby transfer ended.", details: nil))
        return
      }
      session.moveFile(result)
    case "cancel":
      session?.finish("cancelled", "The nearby transfer was cancelled.")
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}

private final class NearbyFileSession: AdvertiserDelegate, DiscovererDelegate, ConnectionManagerDelegate {
  private static let service = "com.ridesync.ridesync.file"
  // Nearby's BLE and internet-capable media are excluded from the file link.
  private static let media: Set<Medium> = [.wifiLAN]
  private static let resourceName = "ridesync-file"
  private static let storage = DispatchQueue(label: "com.ridesync.ridesync.file.storage")
  let id: String
  private let file: URL
  private let size: Int64
  private let sending: Bool
  private let advertiserTag: Data
  private let requestTag: Data
  private let closed: () -> Void
  private let manager = ConnectionManager(serviceID: NearbyFileSession.service, strategy: .pointToPoint)
  private var advertiser: Advertiser?
  private var discoverer: Discoverer?
  private var connectResult: FlutterResult?
  private var verifyResult: FlutterResult?
  private var transferResult: FlutterResult?
  private var endpoint: EndpointID?
  private var localCode: String?
  private var authorize: ((Bool) -> Void)?
  private var payload: PayloadID?
  private var cancellation: CancellationToken?
  private var source: URL?
  private var verified = false
  private var connected = false
  private var done = false
  private var copying = false
  private var live = true

  init(
    id: String, path: String, size: Int64, sending: Bool, advertiserTag: String,
    requestTag: String, result: @escaping FlutterResult, closed: @escaping () -> Void
  ) {
    self.id = id
    file = URL(fileURLWithPath: path)
    self.size = size
    self.sending = sending
    self.advertiserTag = Data(advertiserTag.utf8)
    self.requestTag = Data(requestTag.utf8)
    self.closed = closed
    connectResult = result
    manager.delegate = self
  }

  func start() {
    if sending {
      let advertiser = Advertiser(connectionManager: manager)
      self.advertiser = advertiser
      advertiser.delegate = self
      advertiser.startAdvertising(using: advertiserTag, mediums: Self.media, completionHandler: startResult)
    } else {
      let discoverer = Discoverer(connectionManager: manager)
      self.discoverer = discoverer
      discoverer.delegate = self
      discoverer.startDiscovery(mediums: Self.media, completionHandler: startResult)
    }
  }

  private func startResult(_ error: Error?) {
    guard error != nil else { return }
    DispatchQueue.main.async { [weak self] in
      self?.finish("unavailable", "Nearby file discovery could not start. Check local network access.")
    }
  }

  func advertiser(
    _ advertiser: Advertiser, didReceiveConnectionRequestFrom endpointID: EndpointID,
    with context: Data, connectionRequestHandler: @escaping (Bool) -> Void
  ) {
    guard live, endpoint == nil, context == requestTag else {
      connectionRequestHandler(false)
      return
    }
    endpoint = endpointID
    connectionRequestHandler(true)
  }

  func discoverer(_ discoverer: Discoverer, didFind endpointID: EndpointID, with context: Data) {
    guard live, endpoint == nil, context == advertiserTag else { return }
    endpoint = endpointID
    discoverer.requestConnection(
      to: endpointID, using: requestTag, mediums: Self.media, completionHandler: startResult)
  }

  func discoverer(_ discoverer: Discoverer, didLose endpointID: EndpointID) {}

  func connectionManager(
    _ connectionManager: ConnectionManager, didReceive verificationCode: String,
    from endpointID: EndpointID, verificationHandler: @escaping (Bool) -> Void
  ) {
    guard live, endpoint == endpointID, connectResult != nil else {
      verificationHandler(false)
      return
    }
    authorize = verificationHandler
    localCode = verificationCode
    connectResult?(verificationCode)
    connectResult = nil
  }

  func verify(_ code: String?, _ result: @escaping FlutterResult) {
    guard let authorize, let code, code == localCode else {
      result(FlutterError(code: "unverified", message: "Nearby pairing did not match.", details: nil))
      return
    }
    self.authorize = nil
    verified = true
    verifyResult = result
    authorize(true)
  }

  func connectionManager(
    _ connectionManager: ConnectionManager, didChangeTo state: ConnectionState, for endpointID: EndpointID
  ) {
    guard live, endpoint == endpointID else { return }
    switch state {
    case .connected:
      guard verified else {
        finish("unverified", "Nearby pairing did not match.")
        return
      }
      connected = true
      advertiser?.stopAdvertising()
      discoverer?.stopDiscovery()
      verifyResult?(nil)
      verifyResult = nil
    case .rejected:
      finish("unavailable", "The nearby connection was rejected.")
    case .disconnected:
      // The peer may close as its final payload update is being delivered.
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
        guard let self, !self.copying, !self.done else { return }
        self.finish("disconnected", "The nearby rider disconnected.")
      }
    case .connecting:
      break
    @unknown default:
      finish("unavailable", "The nearby connection changed unexpectedly.")
    }
  }

  func moveFile(_ result: @escaping FlutterResult) {
    guard let endpoint, connected, transferResult == nil else {
      result(FlutterError(code: "unavailable", message: "The nearby file connection is unavailable.", details: nil))
      return
    }
    if done {
      result(nil)
      return
    }
    transferResult = result
    guard sending else { return }
    let length = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize
    guard let length, Int64(length) == size else {
      finish("failed", "The local file is unavailable.")
      return
    }
    let payloadID = Int64.random(in: 1...Int64.max)
    payload = payloadID
    cancellation = manager.sendResource(
      at: file, withName: Self.resourceName, to: [endpoint], id: payloadID
    ) { [weak self] error in
      guard error != nil else { return }
      DispatchQueue.main.async { [weak self] in
        self?.finish("failed", "The nearby file could not be sent.")
      }
    }
  }

  func connectionManager(
    _ connectionManager: ConnectionManager, didReceive data: Data,
    withID payloadID: PayloadID, from endpointID: EndpointID
  ) {
    if endpoint == endpointID { finish("failed", "Unexpected nearby payload.") }
  }

  func connectionManager(
    _ connectionManager: ConnectionManager, didReceive stream: InputStream, withID payloadID: PayloadID,
    from endpointID: EndpointID, cancellationToken token: CancellationToken
  ) {
    token.cancel()
    if endpoint == endpointID { finish("failed", "Unexpected nearby payload.") }
  }

  func connectionManager(
    _ connectionManager: ConnectionManager, didStartReceivingResourceWithID payloadID: PayloadID,
    from endpointID: EndpointID, at localURL: URL, withName name: String,
    cancellationToken token: CancellationToken
  ) {
    guard live, !sending, verified, connected, endpoint == endpointID, payload == nil,
      localURL.isFileURL
    else {
      token.cancel { _ in try? FileManager.default.removeItem(at: localURL) }
      if endpoint == endpointID { finish("failed", "Unexpected nearby payload.") }
      return
    }
    payload = payloadID
    cancellation = token
    source = localURL
  }

  func connectionManager(
    _ connectionManager: ConnectionManager, didReceiveTransferUpdate update: TransferUpdate,
    from endpointID: EndpointID, forPayload payloadID: PayloadID
  ) {
    guard live, endpoint == endpointID, payload == payloadID, !done, !copying else { return }
    switch update {
    case .success:
      if sending {
        complete()
      } else if let source {
        stage(source)
      }
    case .failure, .canceled:
      finish("failed", "The nearby file did not finish.")
    case .progress(let progress):
      if progress.totalUnitCount != size || progress.completedUnitCount > size {
        finish("failed", "The nearby file size does not match.")
      }
    @unknown default:
      finish("failed", "Unexpected nearby transfer update.")
    }
  }

  private func stage(_ source: URL) {
    copying = true
    Self.storage.async {
      let manager = FileManager.default
      let sourceSize = try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize
      var staged = false
      if let sourceSize, Int64(sourceSize) == self.size {
        do {
          try manager.moveItem(at: source, to: self.file)
          staged = true
        } catch {}
      }
      if !staged { try? manager.removeItem(at: source) }
      let success = staged
      DispatchQueue.main.async {
        self.copying = false
        self.source = nil
        if !self.live || !success { try? manager.removeItem(at: self.file) }
        if success { self.complete() } else { self.finish("failed", "The file could not be staged.") }
      }
    }
  }

  private func complete() {
    guard live else { return }
    done = true
    cancellation = nil
    transferResult?(nil)
    transferResult = nil
  }

  func finish(_ code: String, _ message: String) {
    guard live else { return }
    live = false
    authorize?(false)
    authorize = nil
    if let cancellation {
      if !copying, let source {
        cancellation.cancel { _ in try? FileManager.default.removeItem(at: source) }
      } else if !copying {
        cancellation.cancel()
      }
    }
    advertiser = nil
    discoverer = nil
    if let endpoint { manager.disconnect(from: endpoint) }
    let error = FlutterError(code: code, message: message, details: nil)
    connectResult?(error)
    verifyResult?(error)
    transferResult?(error)
    connectResult = nil
    verifyResult = nil
    transferResult = nil
    closed()
  }
}
