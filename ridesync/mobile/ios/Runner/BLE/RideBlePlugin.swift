// The Bluetooth radio on iPhone. native_ble_bridge.dart sends the orders
// (startHost, joinHost, sendMessage, stop) and gets events back. The Android version
// is RideBlePlugin.kt, and both must behave the same.
//
// This file only moves encrypted messages. It does not know what a ride or a song
// is. The host is the "peripheral": it advertises and riders connect to it.
// A rider is the "central": it scans, connects and subscribes.

import CoreBluetooth
import CryptoKit
import Flutter
import Foundation

final class RideBlePlugin: NSObject, FlutterPlugin, FlutterStreamHandler,
    CBCentralManagerDelegate, CBPeripheralManagerDelegate, CBPeripheralDelegate {
    private static let channel = "com.ridesync/ble"
    private let characteristicID = CBUUID(string: "AF9142E0-A7B9-4AF2-91CC-D7FF9C0A1AC3")
    private var serviceID: CBUUID?
    private var alternativeServiceID: CBUUID?
    private var foundSuccessor = false
    private var discoveryServices: [CBUUID] { [serviceID, alternativeServiceID].compactMap { $0 } }
    private var key: SymmetricKey?
    private var run = ""
    private var sink: FlutterEventSink?
    private var central: CBCentralManager?
    private var peripheral: CBPeripheralManager?
    private var remote: CBPeripheral?
    private var retiringRemote: CBPeripheral?
    private var remoteControl: CBCharacteristic?
    private var localControl: CBMutableCharacteristic?
    private var awaitingRadio = false
    private var active = false
    private var discoveryDeadline: DispatchWorkItem?
    private var knownPeripheral: UUID?
    private var tryingKnown = false
    private var clientReady = false
    private var writing = false
    private var peers: [String: Peer] = [:]
    private var order: [String] = []

    private final class Peer {
        var subscribed: CBCentral?
        var frames: [Data] = []
        var queued = 0
        var cursor = 0
        var sent = 0
        var input: Data?
    }
    private enum LinkError: Error { case invalid }

    static func register(with registrar: FlutterPluginRegistrar) {
        let plugin = RideBlePlugin()
        let methods = FlutterMethodChannel(name: channel, binaryMessenger: registrar.messenger())
        let events = FlutterEventChannel(name: channel + "/events", binaryMessenger: registrar.messenger())
        registrar.addMethodCallDelegate(plugin, channel: methods)
        events.setStreamHandler(plugin)
    }
    func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        sink = events
        return nil
    }
    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        sink = nil
        return nil
    }
    private func emit(_ type: String, _ extras: [String: Any] = [:]) {
        guard !run.isEmpty else { return }
        var body = extras
        body["type"] = type
        body["run"] = run
        sink?(body)
    }
    private func state(_ value: String) {
        emit("permissionStateChanged", ["state": value])
    }
    func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let args = call.arguments as? [String: String]
        do {
            switch call.method {
            case "startHost", "joinHost":
                stop()
                guard let session = args?["sessionId"], let secret = args?["sessionSecret"],
                      let token = args?["run"] else { throw LinkError.invalid }
                let standard = secret.replacingOccurrences(of: "-", with: "+")
                    .replacingOccurrences(of: "_", with: "/")
                guard let invite = Data(base64Encoded: standard), validInviteBytes(invite),
                      invite.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                        .replacingOccurrences(of: "/", with: "_") == secret else { throw LinkError.invalid }
                run = token
                if let known = args?["knownPeerId"] { knownPeripheral = UUID(uuidString: known) }
                let discoveryScope = args?["discoveryScope"] ?? session
                func discoveryID(_ scope: String) -> CBUUID {
                    let name = Data(("RideSync BLE discovery v1\0" + scope).utf8)
                    return CBUUID(data: Data(SHA256.hash(data: name).prefix(16)))
                }
                serviceID = discoveryID(discoveryScope)
                alternativeServiceID = args?["alternativeScope"].map(discoveryID)
                foundSuccessor = false
                let material = Data(("RideSync BLE AES-GCM v1\0" + session).utf8)
                let digest = HMAC<SHA256>.authenticationCode(for: material,
                    using: SymmetricKey(data: Data(secret.utf8)))
                key = SymmetricKey(data: Data(digest))
                if call.method == "startHost" {
                    peripheral = CBPeripheralManager(delegate: self, queue: .main)
                } else {
                    central = CBCentralManager(delegate: self, queue: .main)
                }
            case "sendMessage":
                guard let raw = args?["json"], let e = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
                      !run.isEmpty, e["run"] as? String == run, let id = e["peerId"] as? String else { throw LinkError.invalid }
                if e["ready"] as? Bool == true {
                    guard central != nil, peers[id] != nil else { throw LinkError.invalid }
                    clientReady = true
                    tryingKnown = false
                    discoveryDeadline?.cancel()
                } else if e["close"] as? Bool == true { drop(id) }
                else {
                    guard let data = e["data"] as? String else { throw LinkError.invalid }
                    try enqueue(id, Data(data.utf8))
                }
            case "stop": stop()
            default: result(FlutterMethodNotImplemented); return
            }
            result(nil)
        } catch {
            result(FlutterError(code: "unavailable", message: "Nearby operation could not be completed", details: nil))
        }
    }

    private func validInviteBytes(_ bytes: Data) -> Bool {
        guard bytes.count == 32, Set(bytes).count >= 8 else { return false }
        for period in 1...16 {
            if (0..<(32 - period)).allSatisfy({ bytes[$0] == bytes[$0 + period] }) { return false }
        }
        let delta = bytes[1] &- bytes[0]
        return !(0..<31).allSatisfy { (bytes[$0 + 1] &- bytes[$0]) == delta }
    }
    private func clearLinks() {
        for id in Array(peers.keys) { forget(id) }
        writing = false
        remote?.delegate = nil
        remote = nil
        retiringRemote = nil
        remoteControl = nil
        localControl = nil
        clientReady = false
        discoveryDeadline?.cancel()
    }
    private func stop() {
        run = ""
        if let manager = central, manager.state == .poweredOn {
            manager.stopScan()
            if let p = remote { manager.cancelPeripheralConnection(p) }
        }
        if let manager = peripheral, manager.state == .poweredOn {
            manager.stopAdvertising()
            manager.removeAllServices()
        }
        central?.delegate = nil
        peripheral?.delegate = nil
        clearLinks()
        central = nil
        peripheral = nil
        key = nil
        active = false
        awaitingRadio = false
        tryingKnown = false
        knownPeripheral = nil
    }
    private func ready(_ status: CBManagerState) -> Bool {
        switch status {
        case .poweredOn:
            if awaitingRadio {
                awaitingRadio = false
                state("radioRestored")
                return false
            }
            return !active
        case .unknown: return false
        case .unauthorized: state("permissionDenied")
        case .poweredOff:
            awaitingRadio = true
            state("bluetoothDisabled")
        default: state("unavailable")
        }
        active = false
        clearLinks()
        return false
    }
    func centralManagerDidUpdateState(_ manager: CBCentralManager) {
        guard manager === central, ready(manager.state) else { return }
        active = true
        if let id = knownPeripheral, let cached = manager.retrievePeripherals(withIdentifiers: [id]).first {
            tryingKnown = true
            waitForKnown(id.uuidString, 6.5)
            connect(manager, cached)
        } else {
            startScan(manager)
        }
    }
    private func startScan(_ manager: CBCentralManager) {
        guard serviceID != nil else { return }
        manager.scanForPeripherals(withServices: discoveryServices)
        state("discovering")
        waitForJoin(30) { plugin in
            plugin.state("discoveryTimeout")
            plugin.stop()
        }
    }
    private func waitForJoin(_ delay: TimeInterval, _ action: @escaping (RideBlePlugin) -> Void) {
        discoveryDeadline?.cancel()
        let token = run
        let timeout = DispatchWorkItem { [weak self] in
            guard let self = self, self.run == token, !self.clientReady else { return }
            action(self)
        }
        discoveryDeadline = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: timeout)
    }
    private func waitForKnown(_ id: String, _ delay: TimeInterval) {
        waitForJoin(delay) { plugin in
            if plugin.tryingKnown { plugin.lostRemote(id) }
        }
    }
    func centralManager(_ manager: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard manager === central, remote == nil,
              p.identifier != retiringRemote?.identifier else { return }
        manager.stopScan()
        connect(manager, p)
    }
    private func connect(_ manager: CBCentralManager, _ p: CBPeripheral) {
        remote = p
        p.delegate = self
        emit("peerFound", ["peerId": p.identifier.uuidString])
        manager.connect(p)
    }
    func centralManager(_ manager: CBCentralManager, didConnect p: CBPeripheral) {
        guard manager === central, p === remote, serviceID != nil else { return }
        p.discoverServices(discoveryServices)
    }
    func centralManager(_ manager: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        endedConnection(manager, p)
    }
    func centralManager(_ manager: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        endedConnection(manager, p)
    }
    private func endedConnection(_ manager: CBCentralManager, _ p: CBPeripheral) {
        guard manager === central else { return }
        if p.identifier == retiringRemote?.identifier {
            retiringRemote = nil
            // A filtered scan can suppress a peripheral already reported
            // during retirement. Start a fresh scan after its last callback.
            if remote == nil, active, manager.state == .poweredOn {
                manager.stopScan()
                startScan(manager)
            }
            return
        }
        if p === remote { lostRemote(p.identifier.uuidString) }
    }
    private func lostRemote(_ id: String) {
        let wasSubscribed = peers[id] != nil
        if let p = remote {
            p.delegate = nil
            remote = nil
            if p.state != .disconnected {
                if tryingKnown { retiringRemote = p }
                central?.cancelPeripheralConnection(p)
            }
        }
        remoteControl = nil
        writing = false
        clientReady = false
        discoveryDeadline?.cancel()
        forget(id, recovering: tryingKnown)
        if tryingKnown, let manager = central {
            tryingKnown = false
            startScan(manager)
        } else if !wasSubscribed { state("connectionFailed") }
    }
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard p === remote else { return }
        let successor = p.services?.first(where: { $0.uuid == alternativeServiceID })
        foundSuccessor = successor != nil
        guard error == nil, let s = successor ?? p.services?.first(where: { $0.uuid == serviceID }) else {
            lostRemote(p.identifier.uuidString); return
        }
        p.discoverCharacteristics([characteristicID], for: s)
    }
    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard p === remote else { return }
        guard error == nil, let c = service.characteristics?.first(where: { $0.uuid == characteristicID }),
              c.properties.contains(.write), c.properties.contains(.indicate) else {
            lostRemote(p.identifier.uuidString); return
        }
        remoteControl = c
        p.setNotifyValue(true, for: c)
    }
    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard p === remote, c === remoteControl else { return }
        let id = p.identifier.uuidString
        guard error == nil, c.isNotifying else { lostRemote(id); return }
        guard peers[id] == nil else { return }
        peers[id] = Peer()
        order.append(id)
        if tryingKnown { waitForKnown(id, 18) }
        emit("peerConnected", ["peerId": id, "successor": foundSuccessor])
    }
    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard p === remote, c === remoteControl else { return }
        guard error == nil, let data = c.value else { lostRemote(p.identifier.uuidString); return }
        receive(p.identifier.uuidString, data)
    }
    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        guard p === remote, c === remoteControl, writing else { return }
        writing = false
        let id = p.identifier.uuidString
        guard error == nil, let peer = peers[id] else { lostRemote(id); return }
        advance(peer)
        pump()
    }

    func peripheralManagerDidUpdateState(_ manager: CBPeripheralManager) {
        guard manager === peripheral, ready(manager.state), let serviceID = serviceID else { return }
        active = true
        let c = CBMutableCharacteristic(type: characteristicID,
            properties: [.write, .indicateEncryptionRequired], value: nil,
            permissions: [.writeEncryptionRequired])
        localControl = c
        let service = CBMutableService(type: serviceID, primary: true)
        service.characteristics = [c]
        manager.add(service)
    }
    func peripheralManager(_ manager: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard manager === peripheral else { return }
        guard error == nil, let serviceID = serviceID else { state("unavailable"); return }
        manager.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [serviceID]])
    }
    func peripheralManagerDidStartAdvertising(_ manager: CBPeripheralManager, error: Error?) {
        guard manager === peripheral else { return }
        state(error == nil ? "advertising" : "unavailable")
    }
    func peripheralManager(_ manager: CBPeripheralManager, central c: CBCentral,
                           didSubscribeTo characteristic: CBCharacteristic) {
        guard manager === peripheral, characteristic === localControl else { return }
        let id = c.identifier.uuidString
        guard peers[id] == nil, peers.count < 7 else { return }
        let peer = Peer()
        peer.subscribed = c
        peers[id] = peer
        order.append(id)
        emit("peerFound", ["peerId": id])
        emit("peerConnected", ["peerId": id])
    }
    func peripheralManager(_ manager: CBPeripheralManager, central c: CBCentral,
                           didUnsubscribeFrom characteristic: CBCharacteristic) {
        if manager === peripheral && characteristic === localControl { forget(c.identifier.uuidString) }
    }
    func peripheralManager(_ manager: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard manager === peripheral, let first = requests.first else { return }
        guard requests.allSatisfy({ r in r.characteristic === localControl && r.offset == 0 &&
            r.value != nil && peers[r.central.identifier.uuidString] != nil }) else {
            manager.respond(to: first, withResult: .writeNotPermitted)
            return
        }
        manager.respond(to: first, withResult: .success)
        for r in requests { if let data = r.value { receive(r.central.identifier.uuidString, data) } }
    }
    func peripheralManagerIsReady(toUpdateSubscribers manager: CBPeripheralManager) {
        if manager === peripheral { pump() }
    }

    // Sending: encrypt the message, put it in this phone's line, send it in pieces.
    private func enqueue(_ id: String, _ data: Data) throws {
        guard let peer = peers[id], let key = key, (1...32740).contains(data.count),
              peer.queued + data.count + 28 <= 65536,
              let frame = try AES.GCM.seal(data, using: key).combined else { throw LinkError.invalid }
        peer.frames.append(frame)
        peer.queued += frame.count
        pump()
    }
    private func slice(_ peer: Peer, _ capacity: Int) -> Data {
        let frame = peer.frames[0]
        let end = min(frame.count, peer.cursor + max(1, capacity - 1))
        // The first byte says which piece it is: 1 = first, 2 = last, 3 = both, 0 = middle.
        let flags: UInt8 = (peer.cursor == 0 ? 1 : 0) | (end == frame.count ? 2 : 0)
        peer.sent = end - peer.cursor
        return Data([flags]) + frame[peer.cursor..<end]
    }
    private func advance(_ peer: Peer) {
        peer.cursor += peer.sent
        if peer.cursor == peer.frames[0].count {
            peer.queued -= peer.frames.removeFirst().count
            peer.cursor = 0
        }
    }
    private func pump() {
        if let manager = peripheral, let c = localControl {
            while let id = order.first(where: { peers[$0]?.frames.isEmpty == false }),
                  let peer = peers[id], let target = peer.subscribed {
                let bytes = slice(peer, target.maximumUpdateValueLength)
                guard manager.updateValue(bytes, for: c, onSubscribedCentrals: [target]) else { return }
                advance(peer)
                order.removeAll { $0 == id }
                order.append(id)
            }
        } else if let p = remote, let c = remoteControl, !writing,
                  let peer = peers[p.identifier.uuidString], !peer.frames.isEmpty {
            writing = true
            // With-response maximum may include long writes, which peripherals
            // are not required to accept. Stay within a single ATT packet.
            let cap = min(p.maximumWriteValueLength(for: .withResponse),
                          p.maximumWriteValueLength(for: .withoutResponse))
            p.writeValue(slice(peer, cap), for: c, type: .withResponse)
        }
    }
    // Receiving: collect the pieces, decrypt the whole message, pass it to Dart.
    private func receive(_ id: String, _ bytes: Data) {
        guard let peer = peers[id], let key = key else { return }
        do {
            guard bytes.count >= 2, let flags = bytes.first, flags <= 3 else { throw LinkError.invalid }
            if flags & 1 != 0 { peer.input = Data() }
            guard let count = peer.input?.count, count + bytes.count - 1 <= 32768 else { throw LinkError.invalid }
            peer.input?.append(contentsOf: bytes.dropFirst())
            guard flags & 2 != 0, let frame = peer.input else { return }
            peer.input = nil
            let sealed = try AES.GCM.SealedBox(combined: frame)
            let data = try AES.GCM.open(sealed, using: key)
            guard let text = String(data: data, encoding: .utf8) else { throw LinkError.invalid }
            emit("messageReceived", ["peerId": id, "json": text])
        } catch {
            state("authenticationFailed")
            drop(id)
        }
    }
    private func forget(_ id: String, recovering: Bool = false) {
        guard peers.removeValue(forKey: id) != nil else { return }
        order.removeAll { $0 == id }
        emit("peerDisconnected", ["peerId": id, "recovering": recovering])
    }
    private func drop(_ id: String) {
        if central != nil { lostRemote(id) }
        else {
            // CoreBluetooth peripherals cannot forcibly disconnect a central.
            // Revoking its slot also rejects subsequent writes until resubscription.
            forget(id)
        }
    }
}
