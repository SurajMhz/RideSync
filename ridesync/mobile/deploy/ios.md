# iOS archive handoff

## Toolchain and signing

- Use a Mac or an authorized private macOS runner with the full Xcode installation and iOS SDK. iOS compilation, signing, and archiving cannot run in the Windows workspace. Use Flutter 3.50.2 with Dart 3.14.2. This Flutter tool requires Xcode 15 or newer and recommends 16 or newer. The Runner project sets iOS 15.0 as its deployment target. Resolve dependencies with Swift Package Manager, including the pinned Google Nearby Connections package already referenced by the project. [Flutter iOS setup](https://docs.flutter.dev/platform-integration/ios/setup).
- In Xcode, use a signing team authorized for the Runner bundle ID `com.ridesync.ridesync`, or configure a private team-owned identifier. Enable automatic signing for that team or supply a matching signing certificate and provisioning profile. A physical device also needs to be trusted, have Developer Mode enabled, and be covered by the profile. For a private ad hoc export, use the team's distribution certificate and a profile that includes each registered device. [Apple device signing and distribution](https://developer.apple.com/documentation/xcode/distributing-apps-to-your-development-devices).

## Local Network permission

On an iPhone, allow Local Network access for Online rides that connect to a private WebSocket server on the LAN and for Nearby file transfers. iOS shows the prompt the first time RideSync attempts to use the local network while open. If you denied access, go to **Settings → Privacy & Security → Local Network**, turn on **RideSync**, and retry the connection or transfer. RideSync explains both uses in `NSLocalNetworkUsageDescription` in `Info.plist`. [Apple Local Network privacy](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy), [Apple’s iPhone permission settings](https://support.apple.com/en-us/102229).

## Run and archive locally

From `ridesync/mobile` on macOS, resolve Flutter dependencies and run against a local server. An iOS simulator can reach a server on the same Mac through loopback. A physical iPhone uses the server's reachable private LAN address.

```sh
flutter pub get
flutter run --dart-define=RIDESYNC_SERVER_URL=ws://127.0.0.1:8080
```

For the archive, generate the Flutter release configuration with the intended private endpoint, then open the workspace. Replace the example LAN IP with the server's actual private address.

```sh
flutter build ios --release --no-codesign --config-only --dart-define=RIDESYNC_SERVER_URL=ws://192.168.1.10:8080
open ios/Runner.xcworkspace
```

1. In the **Runner** target, configure **Signing & Capabilities** and let Xcode resolve the Swift packages.
2. Select the **Runner** scheme and a physical or build-only iOS device destination such as **Any iOS Device (arm64)**. Choose **Product → Archive**. The shared scheme uses Release for Archive.
3. Keep the `.xcarchive` from the Xcode Organizer locally. If an authorized private device install needs an `.ipa`, export from Organizer using the team's registered-device method and matching signing assets. [Apple archive workflow](https://developer.apple.com/documentation/technotes/tn3109-resolving-common-archiving-issues).

For Nearby file transfers, keep both devices on the same Wi-Fi LAN. Internet access is unnecessary for the transfer. Grant Bluetooth access for nearby playback control. Physical-device pairing, background playback, timing, and final archive signing remain unverified.
