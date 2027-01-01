// Sends or receives one song file on Android with Google Nearby Connections.
// local_file_transfer.dart calls connect, verify, transfer and cancel, in that
// order. The iPhone version is ios/Runner/Transfer/NearbyTransferPlugin.swift.

package com.ridesync.app.transfer

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.util.Base64
import com.google.android.gms.nearby.Nearby
import com.google.android.gms.nearby.connection.AdvertisingOptions
import com.google.android.gms.nearby.connection.BandwidthInfo
import com.google.android.gms.nearby.connection.ConnectionInfo
import com.google.android.gms.nearby.connection.ConnectionLifecycleCallback
import com.google.android.gms.nearby.connection.ConnectionResolution
import com.google.android.gms.nearby.connection.DiscoveredEndpointInfo
import com.google.android.gms.nearby.connection.DiscoveryOptions
import com.google.android.gms.nearby.connection.EndpointDiscoveryCallback
import com.google.android.gms.nearby.connection.Payload
import com.google.android.gms.nearby.connection.PayloadCallback
import com.google.android.gms.nearby.connection.PayloadTransferUpdate
import com.google.android.gms.nearby.connection.Strategy
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.Locale
import java.util.concurrent.Executors

class NearbyTransferPlugin(private val activity: Activity, messenger: BinaryMessenger) {
    private companion object {
        const val SERVICE = "com.ridesync.ridesync.file"
        const val PERMISSIONS = 4707
    }

    private val channel = MethodChannel(messenger, "ridesync/nearby_file_transfer")
    private val client by lazy { Nearby.getConnectionsClient(activity.applicationContext) }
    private val main = Handler(Looper.getMainLooper())
    private val storage = Executors.newSingleThreadExecutor()
    private var current: Transfer? = null
    private var requestingPermissions: Transfer? = null
    private var visible = false

    init {
        channel.setMethodCallHandler(::handle)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<String>("id")
        val active = current?.takeIf { it.id == id }
        when (call.method) {
            "connect" -> connect(call, result, id)
            "verify" -> if (active != null) active.verify(call.argument("code"), result)
                else result.error("cancelled", "This transfer is no longer active.", null)
            "transfer" -> if (active != null) active.moveFile(result)
                else result.error("cancelled", "This transfer is no longer active.", null)
            "cancel" -> {
                active?.finish("cancelled", "The nearby transfer was cancelled.")
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun connect(call: MethodCall, result: MethodChannel.Result, id: String?) {
        val path = call.argument<String>("path")
        val size = call.argument<Number>("size")?.toLong()
        val sending = call.argument<Boolean>("sending")
        val advertiserTag = call.argument<String>("advertiserTag")
        val requestTag = call.argument<String>("requestTag")
        if (id == null || path == null || size == null || size <= 0 || sending == null ||
            advertiserTag == null || requestTag == null) {
            result.error("invalid", "Invalid nearby transfer.", null)
            return
        }
        if (!visible || Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            result.error("unavailable", "Open RideSync on Android 10 or later to transfer files.", null)
            return
        }
        if (current != null || requestingPermissions != null) {
            result.error("busy", "Another nearby transfer is active.", null)
            return
        }
        val transfer = Transfer(id, File(path), size, sending, advertiserTag, requestTag, result)
        current = transfer
        val missing = requiredPermissions(sending).filter {
            activity.checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isEmpty()) {
            transfer.start()
        } else {
            requestingPermissions = transfer
            activity.requestPermissions(missing.toTypedArray(), PERMISSIONS)
        }
    }

    private fun requiredPermissions(sending: Boolean) = buildList {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            add(Manifest.permission.BLUETOOTH_CONNECT)
            add(Manifest.permission.BLUETOOTH_ADVERTISE)
            add(Manifest.permission.BLUETOOTH_SCAN)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            add(Manifest.permission.NEARBY_WIFI_DEVICES)
        } else {
            add(Manifest.permission.ACCESS_COARSE_LOCATION)
            add(Manifest.permission.ACCESS_FINE_LOCATION)
            if (!sending) add(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
        if (Build.VERSION.SDK_INT >= 37 && activity.applicationInfo.targetSdkVersion >= 37) {
            add("android.permission.ACCESS_LOCAL_NETWORK")
        }
    }

    fun permissionResult(requestCode: Int) {
        if (requestCode != PERMISSIONS) return
        val transfer = requestingPermissions ?: return
        requestingPermissions = null
        if (current !== transfer) return
        if (requiredPermissions(transfer.sending).all {
            activity.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED
        }) {
            transfer.start()
        } else {
            transfer.finish("permission_denied", "Nearby file permissions were denied.")
        }
    }

    fun setVisible(value: Boolean) {
        visible = value
        if (!value) current?.finish("cancelled", "Keep RideSync open to transfer files.")
    }

    fun dispose() {
        setVisible(false)
        channel.setMethodCallHandler(null)
        // Late SDK callbacks still own their received file; they can discard it
        // independently of the storage worker that copies completed payloads.
        storage.shutdown()
    }

    private fun discard(payload: Payload) {
        val uri = payload.asFile()?.asUri()
        runCatching { payload.close() }
        if (uri != null) runCatching { activity.contentResolver.delete(uri, null, null) }
    }

    // One file on its way. The three "waitingFor" results are the answers that Dart is
    // still waiting for: the code, the fast connection and the finished file.
    private inner class Transfer(
        val id: String,
        val file: File,
        val size: Long,
        val sending: Boolean,
        val advertiserTag: String,
        val requestTag: String,
        private var waitingForCode: MethodChannel.Result?,
    ) {
        private var waitingForNetwork: MethodChannel.Result? = null
        private var waitingForFile: MethodChannel.Result? = null
        private var endpoint: String? = null
        private var code: String? = null
        private var started = false
        private var verified = false
        private var connected = false
        private var highBandwidth = false
        private var moved = false
        private var copying = false
        private var received: Payload? = null
        private var outgoing: Payload? = null
        private val live get() = current === this
        private val networkTimeout = Runnable {
            finish("unavailable", "A high-speed nearby file connection is unavailable.")
        }

        fun start() {
            if (!live) return
            started = true
            try {
                val task = if (sending) {
                    client.startAdvertising(
                        advertiserTag.toByteArray(), SERVICE, lifecycle,
                        AdvertisingOptions.Builder().setStrategy(Strategy.P2P_POINT_TO_POINT).build(),
                    )
                } else {
                    client.startDiscovery(
                        SERVICE, discovery,
                        DiscoveryOptions.Builder().setStrategy(Strategy.P2P_POINT_TO_POINT).build(),
                    )
                }
                task.addOnFailureListener {
                    finish("unavailable", "Nearby discovery could not start.")
                }
            } catch (_: SecurityException) {
                finish("permission_denied", "Nearby file permissions are unavailable.")
            }
        }

        private val discovery = object : EndpointDiscoveryCallback() {
            override fun onEndpointFound(endpointId: String, info: DiscoveredEndpointInfo) {
                if (!live || endpoint != null || info.serviceId != SERVICE ||
                    !info.endpointInfo.contentEquals(advertiserTag.toByteArray())) return
                endpoint = endpointId
                client.requestConnection(requestTag.toByteArray(), endpointId, lifecycle)
                    .addOnFailureListener { finish("unavailable", "Nearby pairing could not start.") }
            }

            override fun onEndpointLost(endpointId: String) = Unit
        }

        private val lifecycle = object : ConnectionLifecycleCallback() {
            override fun onConnectionInitiated(endpointId: String, info: ConnectionInfo) {
                val expected = if (sending) requestTag else advertiserTag
                if (!live || (endpoint != null && endpoint != endpointId) ||
                    info.isIncomingConnection != sending ||
                    !info.endpointInfo.contentEquals(expected.toByteArray()) || code != null) {
                    client.rejectConnection(endpointId)
                    return
                }
                endpoint = endpointId
                // Match the pinned Swift Nearby SDK's rendering of the UKEY2 token.
                // Android's four-digit display code uses a different representation.
                val token = info.rawAuthenticationToken
                if (token == null || token.size < 4) {
                    finish("unverified", "Nearby pairing did not provide a verification token.")
                    return
                }
                code = Base64.encodeToString(token, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
                    .take(5).uppercase(Locale.ROOT)
                waitingForCode?.success(code)
                waitingForCode = null
            }

            override fun onConnectionResult(endpointId: String, resolution: ConnectionResolution) {
                if (!live || endpoint != endpointId) return
                if (!resolution.status.isSuccess) {
                    finish("unavailable", "The nearby connection was rejected.")
                    return
                }
                connected = true
                if (sending) client.stopAdvertising() else client.stopDiscovery()
                channelReady()
            }

            override fun onBandwidthChanged(endpointId: String, info: BandwidthInfo) {
                if (!live || endpoint != endpointId) return
                highBandwidth = info.quality == BandwidthInfo.Quality.HIGH
                if (!highBandwidth && waitingForFile != null && !moved) {
                    finish("unavailable", "The high-speed file connection was lost.")
                } else {
                    channelReady()
                }
            }

            override fun onDisconnected(endpointId: String) {
                if (!live || endpoint != endpointId || copying || moved) return
                // SUCCESS can be delivered immediately after the remote endpoint closes.
                main.postDelayed({ if (!copying && !moved) finish("disconnected", "The nearby rider disconnected.") }, 500)
            }
        }

        fun verify(peerCode: String?, result: MethodChannel.Result) {
            val peer = endpoint
            if (peer == null || peerCode == null || code != peerCode || verified) {
                result.error("unverified", "Nearby pairing did not match.", null)
                return
            }
            verified = true
            waitingForNetwork = result
            main.postDelayed(networkTimeout, 23_000)
            client.acceptConnection(peer, payloads).addOnFailureListener {
                finish("unavailable", "The nearby connection could not be accepted.")
            }
        }

        // Bluetooth alone is too slow for a song. Wait until the phones have switched to a
        // fast connection such as Wi-Fi.
        private fun channelReady() {
            if (!verified || !connected || !highBandwidth) return
            waitingForNetwork?.success(null)
            waitingForNetwork = null
            main.removeCallbacks(networkTimeout)
        }

        fun moveFile(result: MethodChannel.Result) {
            val peer = endpoint
            if (peer == null || !verified || !connected || !highBandwidth ||
                waitingForNetwork != null || waitingForFile != null) {
                result.error("unavailable", "A high-speed nearby file connection is unavailable.", null)
                return
            }
            if (moved) {
                result.success(null)
                return
            }
            waitingForFile = result
            if (!sending) return
            try {
                if (!file.isFile || file.length() != size) throw IOException()
                val descriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
                val payload = try {
                    Payload.fromFile(descriptor)
                } catch (error: Exception) {
                    descriptor.close()
                    throw error
                }
                outgoing = payload
                client.sendPayload(peer, payload).addOnFailureListener {
                    finish("failed", "The nearby file could not be sent.")
                }
            } catch (_: IOException) {
                finish("failed", "The local file is unavailable.")
            } catch (_: SecurityException) {
                finish("failed", "The local file cannot be opened.")
            }
        }

        private val payloads = object : PayloadCallback() {
            override fun onPayloadReceived(endpointId: String, payload: Payload) {
                if (!live || endpoint != endpointId || sending || !verified ||
                    !highBandwidth || received != null || moved ||
                    payload.type != Payload.Type.FILE || payload.asFile()?.size != size) {
                    if (live) client.cancelPayload(payload.id)
                    discard(payload)
                    if (live && endpoint == endpointId) finish("failed", "Unexpected nearby payload.")
                    return
                }
                received = payload
            }

            override fun onPayloadTransferUpdate(endpointId: String, update: PayloadTransferUpdate) {
                if (!live || endpoint != endpointId || moved || copying) return
                val payload = if (sending) outgoing else received
                if (payload?.id != update.payloadId) return
                if (update.totalBytes != size || update.bytesTransferred > size) {
                    finish("failed", "The nearby file size does not match.")
                    return
                }
                when (update.status) {
                    PayloadTransferUpdate.Status.SUCCESS -> {
                        if (update.bytesTransferred != size) {
                            finish("failed", "The nearby file is incomplete.")
                        } else if (sending) {
                            completeFile()
                        } else {
                            copyReceived(payload)
                        }
                    }
                    PayloadTransferUpdate.Status.FAILURE,
                    PayloadTransferUpdate.Status.CANCELED -> finish("failed", "The nearby file did not finish.")
                }
            }
        }

        private fun copyReceived(payload: Payload) {
            copying = true
            storage.execute {
                val copied = runCatching {
                    val uri = payload.asFile()?.asUri() ?: throw IOException()
                    val input = activity.contentResolver.openInputStream(uri) ?: throw IOException()
                    input.use { source ->
                        file.outputStream().use { target ->
                            val buffer = ByteArray(64 * 1024)
                            var bytes = 0L
                            while (true) {
                                val count = source.read(buffer)
                                if (count < 0) break
                                bytes += count
                                if (bytes > size) throw IOException()
                                target.write(buffer, 0, count)
                            }
                            if (bytes != size) throw IOException()
                        }
                    }
                }.isSuccess
                discard(payload)
                main.post {
                    copying = false
                    received = null
                    if (!live || !copied) file.delete()
                    if (copied) completeFile() else finish("failed", "The file could not be staged.")
                }
            }
        }

        private fun completeFile() {
            if (!live) return
            moved = true
            outgoing?.let { runCatching { it.close() } }
            outgoing = null
            waitingForFile?.success(null)
            waitingForFile = null
        }

        fun finish(reason: String, message: String) {
            if (!live) return
            current = null
            main.removeCallbacks(networkTimeout)
            if (started) {
                outgoing?.let {
                    if (!moved) client.cancelPayload(it.id)
                    runCatching { it.close() }
                }
                received?.let {
                    if (!copying) {
                        client.cancelPayload(it.id).addOnCompleteListener { _ -> discard(it) }
                    }
                }
                if (sending) client.stopAdvertising() else client.stopDiscovery()
                client.stopAllEndpoints()
            }
            waitingForCode?.error(reason, message, null)
            waitingForNetwork?.error(reason, message, null)
            waitingForFile?.error(reason, message, null)
            waitingForCode = null
            waitingForNetwork = null
            waitingForFile = null
        }
    }
}
