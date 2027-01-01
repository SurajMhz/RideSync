// The Bluetooth radio on Android. native_ble_bridge.dart sends the orders
// (startHost, joinHost, sendMessage, stop) and gets events back. The iPhone version
// is ios/Runner/BLE/RideBlePlugin.swift, and both must behave the same.
//
// This file only moves encrypted messages. It does not know what a ride or a song
// is. The host is the "server": it advertises and riders connect to it.
// A rider is the "client": it scans, connects and subscribes.

@file:Suppress("DEPRECATION")

package com.ridesync.app.ble

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.bluetooth.*
import android.bluetooth.le.*
import android.content.*
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Base64
import android.os.ParcelUuid
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.util.ArrayDeque
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

@SuppressLint("MissingPermission")
class RideBlePlugin(private val activity: Activity, messenger: BinaryMessenger) :
    EventChannel.StreamHandler, MethodChannel.MethodCallHandler {
    private val methods = MethodChannel(messenger, "com.ridesync/ble")
    private val events = EventChannel(messenger, "com.ridesync/ble/events")
    private val main = Handler(Looper.getMainLooper())
    private val manager = activity.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
    private val adapter: BluetoothAdapter get() = manager?.adapter ?: error("Bluetooth unavailable")
    // Bluetooth devices offer services, and a service has characteristics: small
    // mailboxes to write to and listen to. We use one mailbox for everything.
    private val characteristicId = UUID.fromString("af9142e0-a7b9-4af2-91cc-d7ff9c0a1ac3")
    private val cccd = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
    private var serviceId: UUID? = null
    private var alternativeServiceId: UUID? = null
    private var foundSuccessor = false
    private var key: SecretKeySpec? = null
    private var run = ""
    private var host = false
    private var pendingPermission = false
    private var permissionRun: String? = null
    private var permissionForScan = false
    private var receiverRegistered = false
    private var sink: EventChannel.EventSink? = null
    private var scan: ScanCallback? = null
    private var advertise: AdvertiseCallback? = null
    private var server: BluetoothGattServer? = null
    private var client: BluetoothGatt? = null
    private var clientSubscribed = false
    private var clientReady = false
    private var joinDeadline: Runnable? = null
    private var knownAddress: String? = null
    private var tryingKnown = false
    private var visible = false
    private var characteristic: BluetoothGattCharacteristic? = null
    private var inFlight: String? = null
    private var watchdog: Runnable? = null
    private val peers = linkedMapOf<String, Peer>()
    private class Peer(val device: BluetoothDevice) {
        var mtu = 23
        var subscribed = false
        var input: ByteArrayOutputStream? = null
        val frames = ArrayDeque<ByteArray>()
        var cursor = 0
        var sentBytes = 0
        var queuedBytes = 0
        var refusedSince: Long? = null
    }
    private var radioPausedRun: String? = null
    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val adapterState = intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, -1)
            if (adapterState == BluetoothAdapter.STATE_OFF || adapterState == BluetoothAdapter.STATE_TURNING_OFF) {
                if (run.isNotEmpty()) {
                    state("bluetoothDisabled")
                    stop(waitForRadio = true)
                }
            } else if (adapterState == BluetoothAdapter.STATE_ON) {
                val token = radioPausedRun ?: return
                radioPausedRun = null
                sink?.success(mapOf("type" to "permissionStateChanged", "run" to token,
                    "state" to "radioRestored"))
            }
        }
    }
    init {
        methods.setMethodCallHandler(this)
        events.setStreamHandler(this)
    }
    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) { sink = events }
    override fun onCancel(arguments: Any?) { sink = null }

    private fun emit(type: String, vararg extras: Pair<String, Any>) {
        if (run.isNotEmpty()) sink?.success(mapOf("type" to type, "run" to run, *extras))
    }
    private fun state(value: String) = emit("permissionStateChanged", "state" to value)
    // Android calls us back from other threads and sometimes too late. This moves the
    // work to the main thread and skips it if it belongs to an older ride.
    private fun guarded(token: String, action: () -> Unit) {
        main.post {
            if (token == run && token.isNotEmpty()) {
                try { action() } catch (_: SecurityException) {
                    state("permissionDenied")
                    stop()
                } catch (_: IllegalStateException) {
                    state("unavailable")
                    stop()
                }
            }
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "startHost", "joinHost" -> {
                    stop()
                    val session = requireNotNull(call.argument<String>("sessionId"))
                    val scope = call.argument<String>("discoveryScope") ?: session
                    knownAddress = call.argument<String>("knownPeerId")
                    val secret = requireNotNull(call.argument<String>("sessionSecret"))
                    val flags = Base64.URL_SAFE or Base64.NO_WRAP
                    val inviteBytes = Base64.decode(secret, flags)
                    require(validInviteBytes(inviteBytes) && Base64.encodeToString(inviteBytes, flags) == secret)
                    run = requireNotNull(call.argument<String>("run"))
                    host = call.method == "startHost"
                    fun discoveryId(name: String): UUID {
                        val digest = ByteBuffer.wrap(MessageDigest.getInstance("SHA-256")
                            .digest(("RideSync BLE discovery v1\u0000" + name).toByteArray()))
                        return UUID(digest.long, digest.long)
                    }
                    serviceId = discoveryId(scope)
                    alternativeServiceId = call.argument<String>("alternativeScope")?.let { discoveryId(it) }
                    foundSuccessor = false
                    val mac = Mac.getInstance("HmacSHA256")
                    mac.init(SecretKeySpec(secret.toByteArray(), "HmacSHA256"))
                    key = SecretKeySpec(mac.doFinal(("RideSync BLE AES-GCM v1\u0000" + session).toByteArray()), "AES")
                    askOrStart()
                }
                "sendMessage" -> {
                    val envelope = JSONObject(requireNotNull(call.argument<String>("json")))
                    require(run.isNotEmpty() && envelope.getString("run") == run)
                    val id = envelope.getString("peerId")
                    if (envelope.optBoolean("ready")) {
                        require(!host && peers[id]?.subscribed == true)
                        clientReady = true
                        tryingKnown = false
                        cancelJoinDeadline()
                    } else if (envelope.optBoolean("close")) drop(id)
                    else enqueue(id, envelope.getString("data"))
                }
                "stop" -> stop()
                else -> { result.notImplemented(); return }
            }
            result.success(null)
        } catch (_: SecurityException) {
            state("permissionDenied")
            result.error("permissionDenied", "Bluetooth permission is required", null)
        } catch (_: Exception) {
            result.error("unavailable", "Nearby operation could not be completed", null)
        }
    }

    private fun validInviteBytes(bytes: ByteArray): Boolean {
        if (bytes.size != 32 || bytes.toSet().size < 8) return false
        if ((1..16).any { period -> (0 until 32 - period).all { bytes[it] == bytes[it + period] } }) return false
        val delta = (bytes[1] - bytes[0]) and 255
        return !(0 until 31).all { ((bytes[it + 1] - bytes[it]) and 255) == delta }
    }
    private fun askOrStart() {
        val required = when {
            Build.VERSION.SDK_INT >= 31 && host -> arrayOf(Manifest.permission.BLUETOOTH_CONNECT,
                Manifest.permission.BLUETOOTH_ADVERTISE)
            Build.VERSION.SDK_INT >= 31 -> arrayOf(Manifest.permission.BLUETOOTH_CONNECT)
            else -> emptyArray()
        }
        if (permissionsAvailable(required, forScan = false)) startRadio()
    }
    private fun permissionsAvailable(required: Array<String>, forScan: Boolean): Boolean {
        val missing = required.filter { activity.checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (missing.isEmpty()) return true
        pendingPermission = true
        permissionForScan = forScan
        if (permissionRun == null) {
            permissionRun = run
            activity.requestPermissions(missing.toTypedArray(), 47851)
        }
        return false
    }
    fun permissionResult(code: Int, grants: IntArray) {
        if (code != 47851) return
        val requested = permissionRun
        permissionRun = null
        if (!pendingPermission || run.isEmpty()) return
        pendingPermission = false
        guarded(run) {
            if (requested != run) {
                if (permissionForScan) startScan() else askOrStart()
            } else if (grants.isEmpty() || grants.any { it != PackageManager.PERMISSION_GRANTED }) {
                state("permissionDenied")
                stop()
            } else if (permissionForScan) startScan() else startRadio()
        }
    }
    private fun startRadio() {
        if (manager?.adapter == null) { state("unavailable"); return }
        if (!receiverRegistered) {
            activity.registerReceiver(receiver, IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED))
            receiverRegistered = true
        }
        if (!adapter.isEnabled) {
            state("bluetoothDisabled")
            stop(waitForRadio = true)
            return
        }
        val known = knownAddress
        if (host) startServer()
        else if (known != null && BluetoothAdapter.checkBluetoothAddress(known)) {
            val token = run
            tryingKnown = true
            waitForKnown(known, 6500)
            connectDevice(adapter.getRemoteDevice(known), token)
        } else startScan()
    }

    fun setVisible(value: Boolean) {
        visible = value
        if (!value && Build.VERSION.SDK_INT in 29..30 && scan != null) {
            state("parkedForegroundRecovery")
            stop()
        }
    }

    private fun connectDevice(d: BluetoothDevice, token: String) {
        emit("peerFound", "peerId" to d.address)
        peers[d.address] = Peer(d)
        client = d.connectGatt(activity, false, clientCallback(token), BluetoothDevice.TRANSPORT_LE)
        if (client == null) lostClient(d.address)
    }

    private fun cancelJoinDeadline() {
        joinDeadline?.let { main.removeCallbacks(it) }
        joinDeadline = null
    }

    private fun waitForJoin(delay: Long, action: () -> Unit) {
        cancelJoinDeadline()
        val token = run
        val deadline = object : Runnable {
            override fun run() = guarded(token) {
                if (joinDeadline === this && !clientReady) action()
            }
        }
        joinDeadline = deadline
        main.postDelayed(deadline, delay)
    }

    private fun waitForKnown(id: String, delay: Long) = waitForJoin(delay) {
        if (tryingKnown) lostClient(id)
    }

    private fun startScan() {
        if (Build.VERSION.SDK_INT in 29..30 && !visible) {
            state("parkedForegroundRecovery")
            stop()
            return
        }
        val permission = if (Build.VERSION.SDK_INT >= 31) Manifest.permission.BLUETOOTH_SCAN
            else Manifest.permission.ACCESS_FINE_LOCATION
        if (!permissionsAvailable(arrayOf(permission), forScan = true)) return
        val token = run
        val scanner = adapter.bluetoothLeScanner ?: run { state("unavailable"); return }
        val callback = object : ScanCallback() {
            override fun onScanResult(callbackType: Int, result: ScanResult) = guarded(token) {
                if (scan !== this || client != null) return@guarded
                scanner.stopScan(this)
                scan = null
                connectDevice(result.device, token)
            }
            override fun onScanFailed(errorCode: Int) = guarded(token) {
                if (scan === this) {
                    state("unavailable")
                    stop()
                }
            }
        }
        scan = callback
        val filters = listOfNotNull(serviceId, alternativeServiceId).map {
            ScanFilter.Builder().setServiceUuid(ParcelUuid(it)).build()
        }
        scanner.startScan(filters,
            ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(), callback)
        state("discovering")
        waitForJoin(30000) {
            state("parkedForegroundRecovery")
            stop()
        }
    }

    private fun clientCallback(token: String) = object : BluetoothGattCallback() {
        override fun onConnectionStateChange(g: BluetoothGatt, status: Int, newState: Int) = guarded(token) {
            if (client !== g) return@guarded
            if (status != BluetoothGatt.GATT_SUCCESS || newState == BluetoothProfile.STATE_DISCONNECTED) {
                lostClient(g.device.address)
            } else if (newState == BluetoothProfile.STATE_CONNECTED && !g.discoverServices()) lostClient(g.device.address)
        }
        override fun onServicesDiscovered(g: BluetoothGatt, status: Int) = guarded(token) {
            if (client !== g) return@guarded
            val successor = alternativeServiceId?.let { g.getService(it) }
            foundSuccessor = successor != null
            val c = (successor ?: g.getService(serviceId))?.getCharacteristic(characteristicId)
            val descriptor = c?.getDescriptor(cccd)
            if (status != 0 || c == null || descriptor == null || !g.setCharacteristicNotification(c, true)) {
                lostClient(g.device.address); return@guarded
            }
            characteristic = c
            descriptor.value = BluetoothGattDescriptor.ENABLE_INDICATION_VALUE
            if (!g.writeDescriptor(descriptor)) lostClient(g.device.address)
        }
        override fun onDescriptorWrite(g: BluetoothGatt, d: BluetoothGattDescriptor, status: Int) = guarded(token) {
            if (client !== g || d.uuid != cccd) return@guarded
            if (status != 0) { lostClient(g.device.address); return@guarded }
            clientSubscribed = true
            // MTU negotiation precedes application traffic. Default ATT payload still works.
            if (!g.requestMtu(247)) connected(g.device.address)
            else main.postDelayed({ if (run == token && client === g) connected(g.device.address) }, 1500)
        }
        override fun onMtuChanged(g: BluetoothGatt, mtu: Int, status: Int) = guarded(token) {
            if (client === g) {
                if (status == 0) peers[g.device.address]?.mtu = mtu
                if (clientSubscribed) connected(g.device.address)
            }
        }
        override fun onCharacteristicWrite(g: BluetoothGatt, c: BluetoothGattCharacteristic, status: Int) = guarded(token) {
            if (client === g && c.uuid == characteristicId) sent(g.device.address, status)
        }
        override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic) {
            if (Build.VERSION.SDK_INT >= 33) return
            val bytes = c.value?.clone() ?: return
            guarded(token) { if (client === g && c.uuid == characteristicId) receive(g.device.address, bytes) }
        }
        override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic, value: ByteArray) {
            if (Build.VERSION.SDK_INT < 33) return
            guarded(token) { if (client === g && c.uuid == characteristicId) receive(g.device.address, value) }
        }
    }
    private fun lostClient(id: String) {
        val c = client
        client = null
        clientSubscribed = false
        clientReady = false
        cancelJoinDeadline()
        c?.disconnect()
        c?.close()
        val wasSubscribed = peers[id]?.subscribed == true
        forget(id, recovering = tryingKnown)
        if (tryingKnown) {
            tryingKnown = false
            startScan()
        } else if (!wasSubscribed) state("connectionFailed")
    }
    private fun connected(id: String) {
        val p = peers[id] ?: return
        if (!p.subscribed) {
            p.subscribed = true
            if (!host && tryingKnown) waitForKnown(id, 18000)
            emit("peerConnected", "peerId" to id, "successor" to foundSuccessor)
        }
    }

    private fun startServer() {
        val token = run
        val advertiser = adapter.bluetoothLeAdvertiser ?: run { state("unavailable"); return }
        val c = BluetoothGattCharacteristic(characteristicId,
            BluetoothGattCharacteristic.PROPERTY_WRITE or BluetoothGattCharacteristic.PROPERTY_INDICATE,
            BluetoothGattCharacteristic.PERMISSION_WRITE_ENCRYPTED)
        c.addDescriptor(BluetoothGattDescriptor(cccd,
            BluetoothGattDescriptor.PERMISSION_READ_ENCRYPTED or BluetoothGattDescriptor.PERMISSION_WRITE_ENCRYPTED))
        characteristic = c
        val service = BluetoothGattService(serviceId!!, BluetoothGattService.SERVICE_TYPE_PRIMARY)
        service.addCharacteristic(c)
        val callback = object : BluetoothGattServerCallback() {
            override fun onServiceAdded(status: Int, service: BluetoothGattService) = guarded(token) {
                if (status != 0) { state("unavailable"); return@guarded }
                val cb = object : AdvertiseCallback() {
                    override fun onStartSuccess(settings: AdvertiseSettings) = guarded(token) { state("advertising") }
                    override fun onStartFailure(errorCode: Int) = guarded(token) { state("unavailable") }
                }
                advertise = cb
                advertiser.startAdvertising(AdvertiseSettings.Builder().setConnectable(true)
                    .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_BALANCED).build(),
                    AdvertiseData.Builder().addServiceUuid(ParcelUuid(serviceId!!)).build(), cb)
            }
            override fun onConnectionStateChange(d: BluetoothDevice, status: Int, newState: Int) = guarded(token) {
                if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                    val retired = quarantined[d.address]
                    if (retired != null) {
                        retired.disconnected = true
                        releaseRetired(d.address, retired)
                    } else if (inFlight == d.address) {
                        quarantined[d.address] = Retired(awaitingCompletion = true, disconnected = true)
                    }
                    forget(d.address)
                }
                else if (status != 0) drop(d.address)
                else if (newState == BluetoothProfile.STATE_CONNECTED && !peers.containsKey(d.address)) {
                    if (peers.size >= 7 || d.address in quarantined) { server?.cancelConnection(d); return@guarded }
                    val p = Peer(d)
                    peers[d.address] = p
                    emit("peerFound", "peerId" to d.address)
                    main.postDelayed({
                        if (token == run && peers[d.address] === p && !p.subscribed) drop(d.address)
                    }, 30000)
                }
            }
            override fun onMtuChanged(d: BluetoothDevice, mtu: Int) = guarded(token) { peers[d.address]?.mtu = mtu }
            override fun onDescriptorReadRequest(d: BluetoothDevice, request: Int, offset: Int,
                descriptor: BluetoothGattDescriptor) = guarded(token) {
                val enabled = peers[d.address]?.subscribed == true
                val value = if (enabled) BluetoothGattDescriptor.ENABLE_INDICATION_VALUE else BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE
                val ok = descriptor.uuid == cccd && offset in 0..value.size
                server?.sendResponse(d, request, if (ok) 0 else BluetoothGatt.GATT_FAILURE, offset,
                    if (ok) value.copyOfRange(offset, value.size) else null)
            }
            override fun onDescriptorWriteRequest(d: BluetoothDevice, request: Int, desc: BluetoothGattDescriptor,
                prepared: Boolean, response: Boolean, offset: Int, value: ByteArray) = guarded(token) {
                val enable = value.contentEquals(BluetoothGattDescriptor.ENABLE_INDICATION_VALUE)
                val disable = value.contentEquals(BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE)
                val ok = desc.uuid == cccd && !prepared && offset == 0 && peers.containsKey(d.address) && (enable || disable)
                if (response) server?.sendResponse(d, request, if (ok) 0 else BluetoothGatt.GATT_FAILURE, 0, null)
                if (ok && enable) connected(d.address)
                if (ok && disable) drop(d.address)
            }
            override fun onCharacteristicWriteRequest(d: BluetoothDevice, request: Int, chr: BluetoothGattCharacteristic,
                prepared: Boolean, response: Boolean, offset: Int, value: ByteArray) = guarded(token) {
                val ok = chr.uuid == characteristicId && !prepared && offset == 0 && peers[d.address]?.subscribed == true
                if (response) server?.sendResponse(d, request, if (ok) 0 else BluetoothGatt.GATT_FAILURE, 0, null)
                if (ok) receive(d.address, value)
            }
            override fun onNotificationSent(d: BluetoothDevice, status: Int) = guarded(token) { sent(d.address, status) }
        }
        server = manager?.openGattServer(activity, callback)
        if (server?.addService(service) != true) state("unavailable")
    }

    // Sending: encrypt the message, put it in this phone's line, send it in pieces.
    private fun enqueue(id: String, json: String) {
        val p = requireNotNull(peers[id])
        val data = json.toByteArray()
        require(p.subscribed && data.size in 1..32740 && p.queuedBytes + data.size + 28 <= 65536)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key)
        val frame = cipher.iv + cipher.doFinal(data)
        p.frames.add(frame)
        p.queuedBytes += frame.size
        pump()
    }
    // A single outstanding GATT operation also protects the mutable legacy
    // Android characteristic value. Rotate peers after each acknowledged slice.
    private fun pump() {
        if (inFlight != null) return
        val entry = peers.entries.firstOrNull { it.value.frames.isNotEmpty() } ?: return
        val (id, p) = entry
        val frame = p.frames.first
        val count = minOf(frame.size - p.cursor, p.mtu.coerceIn(23, 515) - 4)
        val end = p.cursor + count
        // A Bluetooth packet is small, so a message is cut into pieces. The first byte says
        // which piece it is: 1 = first, 2 = last, 3 = both, 0 = in the middle.
        val flags = (if (p.cursor == 0) 1 else 0) or (if (end == frame.size) 2 else 0)
        val bytes = byteArrayOf(flags.toByte()) + frame.copyOfRange(p.cursor, end)
        val c = requireNotNull(characteristic)
        c.value = bytes
        inFlight = id
        p.sentBytes = count
        val accepted = if (host) server?.notifyCharacteristicChanged(p.device, c, true) == true
            else { c.writeType = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT; client?.writeCharacteristic(c) == true }
        if (!accepted) {
            // Some stacks remain briefly busy while a failed connection drains.
            // Let each healthy peer retry before considering that peer lost.
            clearFlight()
            val now = SystemClock.elapsedRealtime()
            val since = p.refusedSince ?: now
            p.refusedSince = since
            if (now - since >= 1500) {
                drop(id)
            } else {
                peers.remove(id)
                peers[id] = p
                val token = run
                main.postDelayed({ if (run == token) pump() }, 40)
            }
            return
        }
        p.refusedSince = null
        // Android's server completion has no operation ID. An unresolved
        // completion belongs to the retired connection, even after disconnect.
        val timeout = Runnable {
            if (inFlight == id && peers[id] === p) {
                drop(id)
            }
        }
        watchdog = timeout
        main.postDelayed(timeout, 1500)
    }
    private class Retired(var awaitingCompletion: Boolean, var disconnected: Boolean)
    private val quarantined = mutableMapOf<String, Retired>()
    private fun releaseRetired(id: String, state: Retired) {
        if (state.disconnected && !state.awaitingCompletion) quarantined.remove(id)
    }
    private fun clearFlight() {
        watchdog?.let { main.removeCallbacks(it) }
        watchdog = null
        inFlight = null
    }
    private fun sent(id: String, status: Int) {
        val retired = quarantined[id]
        if (retired != null) {
            retired.awaitingCompletion = false
            releaseRetired(id, retired)
            return
        }
        if (inFlight != id) return
        clearFlight()
        val p = peers[id] ?: return
        if (status != 0) { drop(id); return }
        p.cursor += p.sentBytes
        if (p.cursor == p.frames.first.size) {
            p.queuedBytes -= p.frames.removeFirst().size
            p.cursor = 0
        }
        peers.remove(id)
        peers[id] = p
        pump()
    }
    // Receiving: collect the pieces, decrypt the whole message, pass it to Dart.
    private fun receive(id: String, value: ByteArray) {
        val p = peers[id] ?: return
        try {
            require(p.subscribed && value.size >= 2)
            val flags = value[0].toInt()
            require(flags in 0..3)
            if (flags and 1 != 0) p.input = ByteArrayOutputStream()
            val input = requireNotNull(p.input)
            require(input.size() + value.size - 1 <= 32768)
            input.write(value, 1, value.size - 1)
            if (flags and 2 == 0) return
            p.input = null
            val frame = input.toByteArray()
            require(frame.size > 28)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, frame, 0, 12))
            val clear = cipher.doFinal(frame, 12, frame.size - 12).toString(Charsets.UTF_8)
            emit("messageReceived", "peerId" to id, "json" to clear)
        } catch (_: Exception) {
            state("authenticationFailed")
            drop(id)
        }
    }
    private fun forget(id: String, recovering: Boolean = false) {
        if (peers.remove(id) == null) return
        if (inFlight == id) clearFlight()
        emit("peerDisconnected", "peerId" to id, "recovering" to recovering)
        pump()
    }
    private fun drop(id: String) {
        val p = peers[id] ?: return
        if (!host) lostClient(id)
        else {
            // Disconnect and indication completion can arrive in either order.
            // An address with unresolved callback debt cannot acquire a new
            // frame cursor during this GATT server generation.
            quarantined[id] = Retired(awaitingCompletion = inFlight == id, disconnected = false)
            server?.cancelConnection(p.device)
            forget(id)
        }
    }
    private fun stop(waitForRadio: Boolean = false) {
        radioPausedRun = if (waitForRadio) run else null
        run = ""
        pendingPermission = false
        cancelJoinDeadline()
        scan?.let { runCatching { adapter.bluetoothLeScanner?.stopScan(it) } }
        advertise?.let { runCatching { adapter.bluetoothLeAdvertiser?.stopAdvertising(it) } }
        runCatching { client?.disconnect() }
        runCatching { client?.close() }
        runCatching { server?.close() }
        if (receiverRegistered && !waitForRadio) {
            activity.unregisterReceiver(receiver)
            receiverRegistered = false
        }
        scan = null
        advertise = null
        client = null
        clientSubscribed = false
        clientReady = false
        knownAddress = null
        tryingKnown = false
        server = null
        characteristic = null
        key = null
        peers.clear()
        clearFlight()
        quarantined.clear()
    }
    fun dispose() {
        state("unavailable")
        stop()
        events.setStreamHandler(null)
        methods.setMethodCallHandler(null)
    }
}
