# Android APK handoff

## Toolchain

- Use Flutter 3.50.2 stable with Dart 3.14.2 and a full JDK 17 or later supported by Gradle. The project uses Java/Kotlin target 17, Android Gradle Plugin 9.3.1, and the Gradle 9.5.0 wrapper. A JDK 21 installation is an option for the Gradle runtime. [Android Gradle Plugin 9.3 compatibility](https://developer.android.com/build/releases/agp-9-3-0-release-notes).
- Install Android SDK Command-line Tools, Platform-Tools, SDK Platform 36, Build-Tools 36.0.0, and NDK `28.2.13676358`. The project takes its `minSdk`, `compileSdk`, and `targetSdk` from Flutter. In Flutter 3.50.2 those values are 24, 36, and 36. The Nearby file-transfer path requires API 29 (Android 10) or later and Google Play services.
- Set `ANDROID_HOME` to the installed SDK. Point Flutter at the real JDK if needed with `flutter config --jdk-dir="/path/to/jdk"`, replacing the example with the local path. Use Android Studio's SDK Manager or the command-line tools for SDK setup. The person configuring the SDK should review and accept the required licenses, then confirm Android toolchain readiness with `flutter doctor -v`. [Flutter Android setup](https://docs.flutter.dev/platform-integration/android/setup).

## Create a local APK

For a private development installer, run the following from `ridesync/mobile` with the SDK and JDK configured for the current shell.

```sh
flutter pub get
flutter build apk --debug --dart-define=RIDESYNC_SERVER_URL=ws://10.0.2.2:38147
```

Flutter writes `build/app/outputs/flutter-apk/app-debug.apk`. Copy it to the phone using USB file transfer and open it in Files. USB debugging is unnecessary for this method. After installing the standalone build, you can [share the APK from the phone](../../README.md#send-the-app-to-a-friend) using a local QR or the Android share sheet. Follow the [phone instructions](../../README.md#try-it-on-your-phones) to start a ride. The default address above is for an Android emulator. On a physical phone, set **More options → Ride server** to the address printed by the Wi-Fi launcher. Nearby mode works independently of that setting.

For release packaging, replace the example address below with a secure endpoint you control.

```sh
flutter build apk --release --dart-define=RIDESYNC_SERVER_URL=wss://rides.example.com
```

Flutter writes the APK to `build/app/outputs/flutter-apk/app-release.apk`. It is signed with the private release key described below. Without that key the build still finishes, but the APK is unsigned and phones refuse to install it.

## The release signing key

`android/app/build.gradle.kts` reads the key's location and password from `android/key.properties`, which Git ignores. Keep your keystore outside the repository.

1. Back up your keystore and signing settings somewhere private and offline, such as an encrypted USB drive. If the key or its password is lost, no future version can update the installed app.
2. On another build PC, copy the key there and create `android/key.properties` with `storeFile`, `storePassword`, `keyAlias` and `keyPassword`. [Flutter Android signing guide](https://docs.flutter.dev/deployment/android#sign-the-app).
3. After each release build, run `apksigner verify --print-certs` on the APK and compare the certificate fingerprint against your release certificate. [Android apksigner](https://developer.android.com/tools/apksigner).

**Changing from a debug build to a release build.** Android will not install one over the other because their keys differ. The debug app must be uninstalled first, which deletes the songs and ride history stored in it. Keep the original music files before switching. Phones that stay on debug builds can keep updating with newer debug builds from this PC.

Before relying on Online mode, confirm that the merged release manifest contains `android.permission.INTERNET`, which the main manifest now declares for WebSocket access. [Android network permissions](https://developer.android.com/develop/connectivity/network-ops/connecting).

Connectivity from a release APK and synchronized playback on physical devices remain unverified.
