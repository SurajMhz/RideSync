# RideSync

RideSync synchronizes playback of local MP3 and AAC/M4A files across a group of riders. Each phone plays through its own audio output. The host chooses Online or Nearby when creating a ride. Riders join with a private invite, and playback starts once active riders have an exact file match for the current track.

New to the code? Start with the [first lesson in the code guide](CODE-GUIDE.md#first-lesson-follow-next). Run a test, follow a button press and see how the player decides which song comes next. Use the [feature and module guide](FEATURES.md) to find the files, expected behavior and checks for each feature.

## Try it on your phones

- **Android** — Follow the [Android setup](mobile/deploy/android.md) to build your own debug APK. Transfer it by USB to your test phone and open it in Files to install.
- **Two Android phones** — The app comes with three matching songs. While parked, connect each rider’s earphones to their own phone and turn on Bluetooth. Allow Nearby permissions when prompted.
  1. The host taps **Create ride**. Keep **Nearby** selected, tap **Create nearby ride**, then **Show ride QR**. **Backup host** is optional.
  2. Friends tap **Join ride**, scan the invite and confirm **Join nearby**. If the host sends the QR via **Share QR**, choose **Open QR image** to read the saved PNG or JPEG. For a text invite choose **Enter code**.
  3. Once everyone is ready, the host taps **Start ride**.
- **iPhone or mixed groups** — Connect the PC and phones to the same trusted Wi-Fi. On this PC run [RideSync Wi-Fi.cmd](RideSync%20Wi-Fi.cmd), choose the shared connection, and keep the window open. Choose **Open on phone** in the player to share its address. To connect the group, the host chooses **Create ride → Share QR**. Friends scan with their phone camera and tap **Join ride** in the browser. The printed address and a private code still work for manual joining. This browser option depends on the PC and the local network. The Windows launcher needs Node.js and the server dependencies described below.

For Android and the browser to use the same server, paste the printed Wi-Fi address into **More options → Ride server** on Android. Choose **Create ride → Online → Create online ride**. Keep that address and ride invites within your group. The local connection uses plain HTTP and WebSocket. Anyone on the network who can reach the server can load the player. [Start RideSync.cmd](Start%20RideSync.cmd) opens a separate player accessible only on this PC.

## Ride alone

Tap **Ride solo** to use the current selection. To choose songs first, tap the music icon at the top of Home, select tracks in **Music library**, then tap **Done**. Clear the selection to record without music. Solo rides work without a server, Bluetooth pairing or a QR code.

- **Music** — Songs follow each other with the screen locked. Use shuffle, repeat (all, one or off), previous and next on screen or the skip buttons on the lock screen. Tap the song title on Home to reopen your saved playlist, or use the play button there to resume. The **+** button in **Music library** adds several files at once.
- **Record this ride** — GPS measures speed, distance and moving time until you tap **Finish recording**. Use **Back to recording** on Home if you close the player. Finish recording before starting or joining a group. **More options → Ride history** lists your rides, shows where you parked and shares a route as GPX for other ride apps. If the app is closed mid-ride, the part already recorded stays in the history.
- Open **Ride tools** for **Directions** and **Share my location** — The first opens your maps app with a destination. The second sends a map link through an app you choose.

RideSync does not detect crashes or call for help. Group rides still stop after each song until someone taps **Next**.

## Send the app to a friend

On Home, tap the three dots for **More options → Share app**. During a ride, use the share icon at the top of the lobby. Choose one of these options while parked.

- **Show QR** — On Android, connect both phones to the same trusted Wi-Fi or hotspot. Select that connection on the sending phone and tap **Show QR**. Have your friend use their phone’s regular camera, open the link, tap **Download APK**, then open the file to install it. Use **Share QR** to send the image or **Copy link** if the camera has trouble. Keep the sharing screen open until the download finishes.
- **Send APK** — Pick a compatible app from Android’s share sheet to send the installer directly. This also works when the network blocks devices from reaching each other. Available options depend on the phone.
- **Share the web player** — For iPhone or a phone without a standalone APK, enter the address from **RideSync Wi-Fi.cmd** and tap **Show QR** or **Share link**. Keep the PC running. This opens the player in a browser and leaves your ride server setting alone.

The Android download uses unencrypted HTTP on the selected network. Use it only with people and networks you trust. Anyone on that network with the link can download the installer, including its built-in songs. Your imported music and private ride details stay on your phone. Tap **Stop sharing** or leave the screen to close the link. It also expires automatically after 10 minutes.

Once everyone has the app, use **Show ride QR** in the lobby to invite them to the ride.

## Sharing an invite

Tap **Join ride** in RideSync to scan a Bluetooth invite. For online rides, scan in the app or use the camera to open the browser player. If an online code has no server address, first set **More options → Ride server** to the same endpoint on each phone. Confirm the address before switching servers. The online server accepts new joins for an hour after creation, while the ride remains open.

A ride QR contains a private invitation. Anyone who receives a copy can try to join, so keep it within the group. Each phone still needs the same track. On supported Nearby devices, send music separately using the file offer and acceptance flow.

To display an invite on a larger screen, choose **How it works → Show your ride QR on a bigger screen** on the [product website](website/README.md), or open `/share/` directly. The **Share app** option shares the website until a GitHub APK release is configured.

## Architecture and privacy

- `mobile/` is the Flutter app with Kotlin and Swift integrations. Its Android application ID and iOS Runner bundle ID are `com.ridesync.ridesync`.
- `server/` is a Node.js/TypeScript WebSocket service for Online rides. It keeps room and membership state, invite and reconnect data, queue metadata, SHA-256 readiness hashes and playback commands in memory. Each phone keeps the rolling clock samples. Rooms expire, and a server restart clears live sessions. RideSync uses random, opaque participant IDs and private invites. It has no user accounts, persisted ride history, or GPS tracking. Solo ride recordings never reach it.
- The server accepts JSON protocol messages and rejects binary WebSocket messages. Queue metadata can include track titles, artists, duration, size, and hashes. Audio stays on each phone or moves directly between nearby phones after the recipient accepts a file offer. In Online mode, each rider imports the exact same file locally and must match its SHA-256 hash.
- Nearby mode uses authenticated Bluetooth Low Energy (BLE) links for ride commands and Google Nearby Connections for direct file transfers. A file can move in either direction between the host and an authenticated rider directly connected to that host. Riders without that direct link must import the same file locally. RideSync does not stream music or send music over BLE.

Solo code is in `mobile/lib/features/solo/` (screens, GPS recorder and ride files) and `mobile/lib/features/library/solo_queue.dart` (play order). GPS runs only while a ride is being recorded or a location is being shared. Recordings are stored unencrypted in the app’s private storage. Android excludes them from cloud backup. On iOS they are part of a device backup.

RideSync requests backup exclusion for its private music and import staging directory on iOS. Android backup and device transfer rules exclude that directory and secure preferences. Received files are staged in temporary app storage. The system picker, transfer SDK, original files and backups made before these exclusions are outside RideSync’s control. Remove a RideSync copy from **Music library** to repair it. While parked in a paused ride, a failed match can also be removed from the lobby and imported again.

Online departure proofs are stored in device-secure storage. On launch the app retries release of abandoned memberships only at the configured server. Each lookup expires after 13 hours and the index holds at most 16 records. The server limits rooms to 12 hours. Reconnect to the private server and relaunch if the index fills.

## Parked checks and recovery

- Check the selected earphones and play the three-second sample from the lobby. iOS can report the current output. Android lists available devices, so confirm the selected output in phone settings. Clock sampling and correction cannot measure the delay inside an earphone. If the output disconnects, reconnect and explicitly confirm it before group playback resumes.
- From the player, return to parked setup to import or share a missing file. The host can remove a missing later item from the paused queue without changing the current playhead.
- When Nearby discovery stops, restore Bluetooth and permissions, open both phones while parked and retry. Followers check the original host and the designated successor. Once the backup is participating, the primary retires after losing authenticated contact with it for ten seconds. A retired primary rejoins as a rider. A backup that lacks a current roster cannot take over. If the group cannot recover, leave locally and create a fresh ride while parked.
- Nearby End waits for acknowledgments from connected peers and the participating backup. Retry an unconfirmed end while everyone is nearby. Leaving on this phone alone does not end other riders’ sessions. Phones that were already out of range may continue locally. Use matching app and server revisions for these protocol changes.

On Android, Nearby file transfer requires Android 10 or later, a supported device with Google Play services, and runtime permissions. Keep RideSync in the foreground while granting permissions and transferring. The app cancels a transfer if it leaves the foreground. Android can ask for Bluetooth permissions on Android 12+, Nearby Wi-Fi on Android 13+, and location and receiving-file storage permissions on older versions. On iOS, the file link uses only a shared Wi-Fi LAN and requires Local Network access. The phones can use that LAN without internet access. Bluetooth permission is also needed for Nearby ride control. [Google's Android setup](https://developers.google.com/nearby/connections/android/get-started?hl=en), [Google's iOS setup](https://developers.google.com/nearby/connections/swift/get-started).

Google documents usage analytics for the Google Play services Nearby SDK. These cover discovery and connection latency, reliability and throughput, along with device model, country, build version, and app package name. Android users control this collection in **Settings → Google → Usage & diagnostics**. RideSync does not send audio content to analytics. [Google's Nearby Connections data collection documentation](https://developers.google.com/nearby/connections/overview#data_collection).

## Run the mobile app locally

Use Flutter 3.50.2 stable with its bundled Dart 3.14.2 for this handoff. The mobile lockfile requires Flutter 3.47.0 or newer and Dart `>=3.14.2 <4.0.0`. See the [Android APK notes](mobile/deploy/android.md) and [iOS archive notes](mobile/deploy/ios.md) for platform setup and signing.

From `ridesync/mobile` with an Android emulator already running:

```sh
flutter pub get
flutter run --dart-define=RIDESYNC_SERVER_URL=ws://10.0.2.2:8080
```

`RIDESYNC_SERVER_URL` sets the initial Online server. With the define omitted, the app defaults to `ws://10.0.2.2:8080`, where `10.0.2.2` reaches the Android emulator host. Use **More options → Ride server** on the phone to save a different address without rebuilding. To change the compiled default, edit a local copy of [`.env.example`](mobile/.env.example) and pass `--dart-define-from-file=.env` in place of the single define. Keep credentials out of build defines.

For a physical phone, replace `10.0.2.2` with the server computer's reachable private LAN address and allow that port only on the trusted local network. A physical iPhone needs Local Network access to connect to that server. An iOS simulator can use `ws://127.0.0.1:8080` when the server runs on the same Mac. Use `ws://` only for local development on a trusted network. Nearby rides need no WebSocket server. [iPhone permission setup](mobile/deploy/ios.md#local-network-permission).

## Run the WebSocket service locally

Use Node.js 24 or newer with npm. From `ridesync/server`:

```sh
npm ci
npm run build
node dist/server.js
```

`npm test` builds the server and checks the join, host, takeover and ending rules, the usage limits and the network protections. In `mobile/`, `flutter test` includes the Nearby login checks.

The server allows 32 connections and 8 open rides per network address, and 256 connections and 100 rides in total. A connection that sends far more messages than a rider needs is closed.

The server defaults to `HOST=127.0.0.1` and `PORT=8080`. To set these explicitly, copy [`.env.example`](server/.env.example) to `.env`, set the address and port, and start with `node --env-file=.env dist/server.js`. The Windows launchers use port `38147`. For Wi-Fi, bind only to the chosen private interface and restrict access to the trusted LAN.

For a local Docker engine, run these commands from `ridesync/server`:

```sh
docker build -t ridesync-server:local .
docker run --rm -p 127.0.0.1:8080:8080 ridesync-server:local
```

The Dockerfile uses Node 24 and the npm lockfile, compiles the server in a build stage, and runs the compiled service as a non-root user. The port mapping above binds to host loopback. For a physical phone on the same trusted LAN, replace `127.0.0.1` with the host's specific private LAN address and restrict access with the firewall. Keep the image local and avoid WAN port forwarding.

Any future public service would require authorization and a separate operations setup. Terminate TLS at a WebSocket-capable reverse proxy and point clients at a trusted `wss://` endpoint. Keep the Node listener private and plan firewall rules. The built-in limits count by network address, so read the rider's real address from the proxy first. Also plan secrets-safe logging, health monitoring, updates, and restarts. Run a single room-owning process unless room routing and state are redesigned. A restart ends existing rooms.

## Release status

Build, signing, and platform setup instructions are in [Android APK](mobile/deploy/android.md) and [iOS archive](mobile/deploy/ios.md). Real-device pairing, background and lock-screen playback, earbud controls, sync and reconnect timing, and final release signing remain unverified. This source preview includes no signed release or hosted ride service.

## Product website

See the [RideSync website guide](website/README.md) for the React and Node.js site, local music preview and GitHub download placeholder. It runs independently of the ride server.
