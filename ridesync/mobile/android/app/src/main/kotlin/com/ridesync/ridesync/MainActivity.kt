// Where Android starts the app. It connects the Dart code to three Kotlin helpers:
// RideBlePlugin (Bluetooth), NearbyTransferPlugin (files) and sharing the app.

package com.ridesync.ridesync

import com.ryanheise.audioservice.AudioServiceActivity
import com.ridesync.app.ble.RideBlePlugin
import com.ridesync.app.transfer.NearbyTransferPlugin
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : AudioServiceActivity() {
    private var nearby: RideBlePlugin? = null
    private var transfer: NearbyTransferPlugin? = null
    private var appShare: MethodChannel? = null
    private var visible = false

    override fun onStart() {
        super.onStart()
        visible = true
        nearby?.setVisible(true)
        transfer?.setVisible(true)
    }

    override fun onStop() {
        visible = false
        nearby?.setVisible(false)
        transfer?.setVisible(false)
        super.onStop()
    }

    // A MethodChannel is a named line between Dart and Kotlin. Both use the same name.
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        nearby = RideBlePlugin(this, flutterEngine.dartExecutor.binaryMessenger)
        nearby?.setVisible(visible)
        transfer = NearbyTransferPlugin(this, flutterEngine.dartExecutor.binaryMessenger)
        transfer?.setVisible(visible)
        appShare?.setMethodCallHandler(null)
        appShare = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "ridesync/app_share")
        appShare?.setMethodCallHandler { call, result ->
            when (call.method) {
                "installer" -> result.success(AppInstaller.find(this)?.let {
                    mapOf("path" to it.file.path, "version" to it.version)
                })
                "shareInstaller" -> shareInstaller(result)
                else -> result.notImplemented()
            }
        }
    }

    private fun shareInstaller(result: MethodChannel.Result) {
        if (!visible || isFinishing || isDestroyed) {
            result.error("not_visible", "Open RideSync to share the installer.", null)
            return
        }
        val installer = AppInstaller.find(this)
        if (installer == null) {
            result.error("unavailable", "This installation has no standalone APK.", null)
            return
        }
        try {
            startActivity(installer.chooser())
            result.success(null)
        } catch (_: RuntimeException) {
            result.error("share_failed", "Could not open the Android share sheet.", null)
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        nearby?.permissionResult(requestCode, grantResults)
        transfer?.permissionResult(requestCode)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        appShare?.setMethodCallHandler(null)
        appShare = null
        nearby?.dispose()
        nearby = null
        transfer?.dispose()
        transfer = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
