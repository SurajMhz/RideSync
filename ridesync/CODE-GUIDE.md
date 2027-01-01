# How the RideSync code works

Start with one button. Once you can follow it, use the [feature and module guide](FEATURES.md) to pick another part of the project.

## First lesson: follow Next

Imagine two riders playing song 1. The host has all three songs. The guest has only song 1. **Can either rider skip to song 2?** Predict the answer, then try the test. No phone, music file or running ride server is needed.

Run either example in PowerShell from the folder that contains `ridesync`. On a fresh checkout, follow the [mobile setup](README.md#run-the-mobile-app-locally) through `flutter pub get` or the [server setup](README.md#run-the-websocket-service-locally) through `npm ci` first.

**Dart and Flutter** — Open [group_playback_test.dart](mobile/test/group_playback_test.dart). Run the five examples with the project’s dependencies installed.

```powershell
Set-Location .\ridesync\mobile
flutter test --no-pub test/group_playback_test.dart
```

**JavaScript and TypeScript** — Open [rooms.test.js](server/tests/rooms.test.js). In a fresh terminal, build the server and run just the matching example.

```powershell
Set-Location .\ridesync\server
npm.cmd run build
node --test --test-name-pattern="Next checks" tests/rooms.test.js
```

Both examples are called **Next checks the destination song before changing the queue position**. Read the Dart test first.

1. `ride(guestFiles: {0})` sets up a guest who has the first song. A list starts at index 0, so song 2 has index 1.
2. `request(PlaybackAction.next)` describes the tap. It has no power to change the ride by itself.
3. [planPlayback](mobile/lib/core/ride/group_playback.dart) looks up [nextTrack](mobile/lib/core/models/ride_snapshot.dart) and calls `everyoneReady` for **song 2**. The guest lacks index 1, so the function throws a `StateError`. The test expects that error. The group stays on song 1.
4. The second half sets up `{0, 1}`. Now both riders have song 2. The result starts at position 0 and keeps playing. The last assertion shows that the original snapshot still says song 1. The host can check a proposed change before publishing it.

**Try one edit in the test.** Replace `guestFiles: {0, 1}` with `guestFiles: {0, 2}` and run the Dart command again. The first test should fail because song 3 cannot fill the gap for song 2. Restore `{0, 1}` and rerun. Leave the playback code unchanged for this exercise.

To follow the same action in the app, search for `PlaybackAction.next` in the [group player](mobile/lib/features/ride_player/ride_player_screen.dart). Follow `submitPlaybackAction` in the [controller](mobile/lib/core/ride/ride_controller.dart), then compare the [Nearby host](mobile/lib/core/transport/offline_ble_transport.dart) and [Online server](server/src/room_manager.ts). Both use a function called `planPlayback`. The app checks early to explain a problem to the rider. The host or server checks again because another phone may have joined since the tap.

## 1. The big idea

Each phone plays its own copy of the song. **The music itself is never streamed.** The ride connection carries small messages such as “play song 2 at this time”. If a file is missing, import it locally or accept a separate Nearby transfer before playing it together.

So the app must solve three problems:

| Problem | Answer in the code |
| --- | --- |
| Does everyone have exactly the same song? | Each file gets a fingerprint (SHA-256). Same fingerprint means same file. |
| Phone clocks are not equal. When is "now"? | Everyone uses one shared clock, called **room time**. |
| Who decides when two people press a button? | One boss puts the commands in order: the server (online) or the host phone (Bluetooth). |

## 2. The three programs

| Folder | What it is | Language | Starts in |
| --- | --- | --- | --- |
| `mobile/` | The phone app | Dart (Flutter), with some Kotlin for Android and Swift for iPhone | [main.dart](mobile/lib/main.dart) |
| `server/` | The boss for online rides, and a music player for the browser | TypeScript, JavaScript | [server.ts](server/src/server.ts), [app.js](server/web/app.js) |
| `website/` | The public website about the app | JavaScript (React) | [main.jsx](website/src/main.jsx) |

The website does not talk to the app or the ride server. You can read it on its own.

```text
        ONLINE RIDE                       NEARBY RIDE

          server                           host phone
        /   |    \                        /    |     \
   phone  phone  browser              phone  phone  phone

   messages over the internet         messages over Bluetooth
   or Wi-Fi                           no internet needed
```

## 3. What happens when you press Play

This is the most important path in the app. Open the files next to this list and follow along.

**In an online ride:**

1. You tap Play. The [player screen](mobile/lib/features/ride_player/ride_player_screen.dart) calls `submitPlaybackAction` in [ride_controller.dart](mobile/lib/core/ride/ride_controller.dart). The music does not start yet.
2. It checks that everyone has the song, makes a `PlaybackCommand` and gives it to the connection.
3. `send` in [online_ride_transport.dart](mobile/lib/core/transport/online_ride_transport.dart) sends it to the server as text (JSON).
4. The server receives it in `socket.on("message")` in [server.ts](server/src/server.ts) and calls `submitCommand` in [room_manager.ts](server/src/room_manager.ts).
5. `submitCommand` checks the request, picks a moment 400 ms ahead and calls `planPlayback`. Once the checks pass, it broadcasts `command_accepted` to every connected rider, including you.
6. On each phone, `_listen` uses [RideEvent.fromJson](mobile/lib/core/transport/ride_transport.dart) to turn the message into a `RideCommandEvent`. In the controller, `_handleRideEvent` calls `_acceptCommand`, which updates the snapshot through `_acceptSnapshot`.
7. `_reconcile` compares the snapshot with local playback. When needed, `_applyTimeline` checks the file, loads it and calls `playAt` in [just_audio_engine.dart](mobile/lib/core/audio/just_audio_engine.dart).
8. Every 2 seconds, `_reconcile` checks that this phone is still in step. If it is more than a quarter of a second off, it is corrected.

**In a Nearby ride** the host phone orders requests in `_order` and measures delivery time in `_accept` in [offline_ble_transport.dart](mobile/lib/core/transport/offline_ble_transport.dart). It calls [planPlayback](mobile/lib/core/ride/group_playback.dart) and coordinates with the backup if one is participating. The controller still receives a `RideCommandEvent`.

**When you listen alone**, step 1 goes to [library_controller.dart](mobile/lib/features/library/library_controller.dart), which starts the music right away.

## 4. Words you will see everywhere

| Word | Meaning |
| --- | --- |
| host | The rider in charge. Only the host can end the ride or remove a song. |
| backup | The rider who becomes host if the host disappears. |
| participant, actor, peer | Words for one rider or their phone. |
| snapshot | A full picture of the ride at one moment. A phone that missed messages only needs the newest one. |
| epoch | A number that goes up by 1 when the host changes. |
| sequence | A number that increases for each accepted playback command or shared queue removal. It helps phones ignore older commands. |
| anchor | The moment when the position in a snapshot was exactly right. Position now = that position + the time since. |
| transport | A connection to the ride. There are two: online and Bluetooth. |
| heartbeat | A small "I am still here" message every few seconds. |
| ready | This rider has the song. |
| token, secret, nonce | A long random text that nobody can guess. |
| generation, revision | A counter. Slow work remembers the number and stops if it has changed, because newer work has started. |
| BLE | Bluetooth Low Energy, the kind of Bluetooth used for messages. |

## 5. Code you may not know yet

| You see | It means |
| --- | --- |
| `Future<int>` (Dart), `Promise` (JavaScript) | A value that comes later |
| `await` | Wait for that value, without freezing the app |
| `Stream` | Values that keep arriving, one by one. `listen` runs code for each one |
| `Completer` | A promise that another part of the code will fulfil later |
| `String?` | A text, or nothing (`null`) |
| `a?.b` | Take `b`, but only if `a` is not null |
| `a ?? b` | Use `a`, or `b` if `a` is null |
| `_name` in Dart, `#name` in JavaScript | Private to the Dart library or the JavaScript class |
| `final`, `const` in Dart | Assign a `final` variable once. A `const` value must also be known at compile time. |
| `{0, 1}` and `[0, 1]` in Dart | A set of distinct values and an ordered list. The app uses sets for ready indexes and lists for the queue. |
| `expect(actual, expected)` | A test checks whether the result matches the prediction. `throwsStateError` checks for an expected rejection. |
| `switch (event) { case ... }` | Choose what to do by the kind of value |
| `Timer(...)`, `setTimeout(...)` | Run this code later |
| `notifyListeners()`, `setState(...)` | Something changed, redraw the screen |

## 6. In which order to read the code

Start small. Read the note at the top of each file first.

1. [track_info.dart](mobile/lib/core/models/track_info.dart), [playback_command.dart](mobile/lib/core/models/playback_command.dart) and [ride_snapshot.dart](mobile/lib/core/models/ride_snapshot.dart): the data
2. [protocol.ts](server/src/protocol.ts): the same data on the server
3. [group_playback.dart](mobile/lib/core/ride/group_playback.dart) and [room_manager.ts](server/src/room_manager.ts) implement the same playback rules in two languages. Read [rooms.test.js](server/tests/rooms.test.js) next to the server code to see how membership changes the result
4. [server.ts](server/src/server.ts): how messages reach those rules
5. [main.dart](mobile/lib/main.dart), then [home_screen.dart](mobile/lib/features/home/home_screen.dart): how the app starts and what you see
6. [ride_controller.dart](mobile/lib/core/ride/ride_controller.dart): the brain of the app
7. [just_audio_engine.dart](mobile/lib/core/audio/just_audio_engine.dart): the player

Leave these for last. They are hard for experienced developers too:

- [native_ble_bridge.dart](mobile/lib/core/transport/native_ble_bridge.dart): the secure login over Bluetooth
- [offline_ble_transport.dart](mobile/lib/core/transport/offline_ble_transport.dart): a ride without a server, with a backup host
- `RideBlePlugin.kt` and `RideBlePlugin.swift`: the Bluetooth radio

## 7. Where is what

### Phone app: `mobile/lib/`

| Folder | What is in it |
| --- | --- |
| `main.dart`, `app.dart`, `ride_theme.dart` | App startup, light and dark themes and text styles |
| `core/models/` | The data: song, command, snapshot |
| `core/audio/` | The player, the lock screen and earphone buttons |
| `core/ride/` | The controller, the server address and the backup host |
| `core/transport/` | The connections: online, Bluetooth and file transfer |
| `features/home/` | Home, the ride setup sheet and the illustrated cover |
| `features/library/` | Music picker, local songs, the playlist and song sharing |
| `features/ride_lobby/` | The waiting room and who has which song |
| `features/ride_player/` | The player screen in a group ride |
| `features/solo/` | Riding alone, GPS recording and ride history |
| `features/invites/`, `features/sharing/` | Invites and QR codes |
| `features/app_share/` | Sending the app to a friend |

`core` works behind the screens. `features` holds the screens and the code that belongs to them. The Kotlin code is in `mobile/android/app/src/main/kotlin/`, the Swift code in `mobile/ios/Runner/`.

### Server: `server/`

| Folder | What is in it |
| --- | --- |
| `src/` | The server: messages, clock, ride rules |
| `web/` | The browser player: `app.js` (page), `room.js` (connection), `files.js` (reading songs), `invites.js` (links and QR), `music.js` and `art.js` (built-in songs and covers) |
| `tests/` | Checks of the rules and the network protection |
| `launch.mjs` | Used by the two `.cmd` files to start the server on Windows |

### Website: `website/`

| Folder | What is in it |
| --- | --- |
| `src/sections/` | The parts of the home page, one file for each part |
| `src/components/` | Header, footer, logo and download button |
| `src/player/` | The music player on the home page |
| `src/sharing/` | The page with the big QR code |
| `src/styles/` | The look |
| `scripts/build.js`, `server.js` | Building the site and showing it on your PC |

## 8. Try a website change

Try something small and safe, then look at the result.

1. Open [Faq.jsx](website/src/sections/Faq.jsx) and change one answer.
2. In `ridesync/website`, run `npm run dev` and open the address it prints.
3. Change the text again and save. The page updates by itself.

After changing code, run the checks for that part. A failing test usually tells you which rule you broke.

| Part | Run in | Command |
| --- | --- | --- |
| Server | `ridesync/server` | `npm test` |
| Website | `ridesync/website` | `npm run build`, then `npm test` |
| Phone app | `ridesync/mobile` | `flutter analyze`, then `flutter test` |

Three things to remember:

- The app and the server share the same messages. If you change one in `protocol.ts`, change it in `mobile/lib/core/models/` and `server/web/room.js` too.
- `RideBlePlugin.kt` and `RideBlePlugin.swift` must behave the same, or Android and iPhone cannot ride together.
- Never put passwords or keys in the code. `.gitignore` already keeps the signing files out of Git.
