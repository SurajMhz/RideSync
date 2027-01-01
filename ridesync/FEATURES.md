# RideSync features and modules

[First coding lesson](CODE-GUIDE.md#first-lesson-follow-next) · [Setup and device instructions](README.md) · [Checks and debugging](#checks-and-debugging)

This guide describes the behavior implemented in this checkout. Read one feature at a time. Click a file link and search for the method name beside it.

| I want to understand… | Start here |
| --- | --- |
| What happens when the app opens | [Startup and Home](#startup-and-home) |
| Where a song goes after import | [Library and file matching](#library-and-file-matching) |
| Shuffle, repeat, recording and ride history | [Solo rides](#solo-rides) |
| Creating, joining and sharing an invitation | [Group setup](#group-setup) |
| A disabled Start button or missing song | [Lobby and file offers](#lobby-and-file-offers) |
| Play, Pause, Seek, Next and the shared clock | [Group playback](#group-playback) |
| Reconnecting, changing host or leaving | [Recovery and ending](#recovery-and-ending) |
| Sending the app, using the browser or editing the site | [Sharing and web modules](#sharing-and-web-modules) |

## Startup and Home

[main.dart](mobile/lib/main.dart) creates one audio engine and gives it to both the library and the ride controller. This explains why starting a group ride must block solo commands. Two independent players would compete for the same earphones.

1. `main()` builds the repository, engine, library and system audio handler. The handler receives callbacks so a headset can use the same controls as the app.
2. It creates [RideController](mobile/lib/core/ride/ride_controller.dart), starts retrying pending Online departures in the background, refreshes the library and restores the solo queue. The library loads first so the app can drop songs that no longer exist.
3. [RideSyncApp](mobile/lib/app.dart) applies [the theme](mobile/lib/ride_theme.dart), opens [HomeScreen](mobile/lib/features/home/home_screen.dart) and calls `controller.onResume()` when the app returns to the foreground.
4. Home keeps short-lived choices such as selected IDs and progress text. It listens for ride, library and recorder changes. Reopening an active recording keeps the existing playlist. An active group returns to its lobby.

**Where to put a change.** A screen decides how to display a button. A controller decides whether the action can run. A repository handles files. A transport delivers messages. For example, changing the wording on Start belongs in the lobby. Changing who can start requires checking the controller and both group implementations.

## Library and file matching

Follow the **+** action in [MusicLibraryScreen](mobile/lib/features/library/music_library_screen.dart) through `RideController.importLocalTracks`, [LibraryController.importFiles](mobile/lib/features/library/library_controller.dart) and [TrackRepository.importFiles](mobile/lib/features/library/track_repository.dart).

- The picker accepts MP3, AAC and M4A. The repository checks the file and stages a private copy, computes its SHA-256 fingerprint and reuses a matching copy if possible.
- A successful import stores audio and `track.json` together under `tracks/<hash>/` in app support storage. The library refreshes. Selecting songs and tapping **Done** updates Home’s selection.
- [TrackInfo.toJson](mobile/lib/core/models/track_info.dart) shares the ID, title, artist, duration, size and fingerprint. The private `localPath` stays on the phone. A title alone cannot establish a match.
- `synchronizedQueue` tries to measure missing durations. A song with unknown duration can play locally but blocks creation of a synchronized queue.

**Example.** Two riders pick files named `Ride.mp3`. One file was re-encoded. Even if the titles and durations agree, different bytes produce different fingerprints. Importing the same copy on both devices resolves the mismatch.

## Solo rides

[HomeScreen._rideSolo](mobile/lib/features/home/home_screen.dart) prepares a selection and opens [SoloRideScreen](mobile/lib/features/solo/solo_ride_screen.dart). Solo needs no server or invite. Music and recording are independent. An empty selection still allows recording.

| Action | Expected result | Code to read |
| --- | --- | --- |
| Play or pause | The local engine responds directly. Solo commands wait their turn and are ignored during a group ride. | [LibraryController](mobile/lib/features/library/library_controller.dart) → `submitLocalPlaybackAction`, `_runLocally` |
| Shuffle or repeat | Shuffle keeps the current song first. Repeat one applies to natural completion. A manual skip can move on. Repeat off stops at the end. | [SoloQueue](mobile/lib/features/library/solo_queue.dart) → `shuffle`, `next`, then `LibraryController._playNextSong` |
| Previous | After more than three seconds, restart this song. Otherwise move back according to the queue. | `LibraryController.previous` |
| Reopen the app | Recover the saved songs, current song, position, shuffle setting and repeat mode from `solo.json`. Missing files drop out. | [SoloMemory](mobile/lib/features/library/solo_queue.dart) → `load`, then `LibraryController.restoreSolo` |

### GPS, directions and history

1. **Record this ride** calls [RideRecorder.start](mobile/lib/features/solo/ride_recorder.dart). It checks location access and opens a CSV file in the app’s `rides/` directory. Back leaves the recording active. Finish it before creating or joining a group.
2. `_add` ignores fixes with accuracy worse than 30 metres. [RideStats.add](mobile/lib/features/solo/ride_log.dart) filters small movements and implausible jumps. Accepted points contain time, latitude, longitude and speed. A 5-metre wobble should add no distance.
3. **Finish recording** closes the file and discards zero-distance recordings. [RideHistoryScreen](mobile/lib/features/solo/ride_history_screen.dart) lists saved routes, opens the last recorded location, exports GPX or deletes a recording. History can recover complete points already written before an interruption.
4. **Directions** opens a maps app. **Share my location** prepares a map link for the system share sheet. The ride server receives no GPS history.

## Group setup

**Create ride.** [HomeScreen._setup](mobile/lib/features/home/home_screen.dart) opens [RideSetupSheet](mobile/lib/features/home/ride_setup_sheet.dart). Nearby is the initial choice. After confirmation, `_create` calls [RideController.createRide](mobile/lib/core/ride/ride_controller.dart). It checks the selected files, prepares the timed queue and chooses a connection. Success opens the lobby. A failed attempt leaves setup available for a retry.

**Join ride.** [ScanRideScreen](mobile/lib/features/invites/scan_ride_screen.dart) reads the camera, a saved QR image or manual input. [RideInvite.tryParse](mobile/lib/features/invites/ride_invite.dart) recognizes an Online code, Online link or Nearby invite. Parsing alone opens no connection. Home asks for confirmation before changing the saved [ride server](mobile/lib/core/ride/ride_server.dart). A bare 22-character code uses the selected server.

| Question | Online | Nearby |
| --- | --- | --- |
| Who coordinates? | [RoomManager](server/src/room_manager.ts) in a running Node process | The host phone in [OfflineBleTransport](mobile/lib/core/transport/offline_ble_transport.dart) |
| How does mobile connect? | [OnlineRideCoordinator](mobile/lib/core/ride/online_ride_coordinator.dart) calls [OnlineRideTransport](mobile/lib/core/transport/online_ride_transport.dart) over WebSocket | [NearbyIdentity](mobile/lib/core/transport/nearby_identity.dart) and [NativeBleBridge](mobile/lib/core/transport/native_ble_bridge.dart) handle identity and Bluetooth messages |
| What limits matter? | Up to eight members including the host. A reserved backup can hold a place. New invites expire after one hour and rooms last at most twelve hours. | The host checks unique track IDs and an 8 KiB queue metadata limit. Bluetooth access and a working host link are required. |
| How do friends join? | Use the same server and a private code or link. A browser can join. | Use the full Nearby invitation in the app while close to the host. |

The [invite panel](mobile/lib/features/invites/ride_invite_panel.dart) and [QR sharing widget](mobile/lib/features/sharing/shareable_qr.dart) display or share an invitation. Keep it private. A new participant still has to match the song.

## Lobby and file offers

[RideLobbyScreen](mobile/lib/features/ride_lobby/ride_lobby_screen.dart) reads `RideControllerState`. Look at `_buildState` in [RideController](mobile/lib/core/ride/ride_controller.dart) to understand its two main buttons.

- **Start ride** requires a paused ride, a fresh connection, an available audio output, a timed local match and every active rider ready for the current song. A running output check also blocks Start. Any connected rider who passes these checks can request playback.
- **Open player** becomes available after the group is playing and this phone has applied the matching epoch and sequence, has the local file and is playing in sync. A successful request alone cannot open the player.
- **Play sample** plays three seconds on this phone while paused. If output changes during playback, reconnect the earphones, check the output in phone settings and tap **Rejoin playback**. Volume changes affect only this phone.

### How the lobby decides who is ready

[LocalTrackAvailability](mobile/lib/features/ride_lobby/track_readiness.dart) clears the previous report, scans with `verifiedHashes` and sends the matching hashes. The coordinator returns [readyTrackIndexes](mobile/lib/core/models/ride_snapshot.dart) for each rider. `TrackReadiness.status` translates that information into ready, checking, missing, transferring or declined.

For queue `[A, B, C]`, a report of `[0, 2]` means the rider has A and C. The group can start A. **Next** waits for B. The host can remove a missing noncurrent song while paused. Removing B leaves `[A, C]` and that rider’s indexes become `[0, 1]`. Playback stays on A and everyone keeps their local files.

### How a missing file reaches a phone

Online riders import the matching file themselves. In a paused Nearby ride the host and a directly connected rider can also exchange a file.

1. **Offer file** calls `RideController.offerTrack` and [TrackTransferService.offer](mobile/lib/features/library/track_transfer_service.dart). BLE carries the offer and response.
2. The recipient chooses to accept or decline. Acceptance calls `receive`. [LocalFileTransfer](mobile/lib/core/transport/local_file_transfer.dart) handles the separate file connection. Keep the app in the foreground.
3. `TrackRepository.importReceivedFile` checks the size and fingerprint before saving. The usual availability scan confirms readiness. A declined, cancelled or failed offer leaves the song unavailable until a matching copy is present.

For device-specific problems, compare the Bluetooth plugins on [Android](mobile/android/app/src/main/kotlin/com/ridesync/app/ble/RideBlePlugin.kt) and [iOS](mobile/ios/Runner/BLE/RideBlePlugin.swift), or the separate transfer plugins on [Android](mobile/android/app/src/main/kotlin/com/ridesync/app/transfer/NearbyTransferPlugin.kt) and [iOS](mobile/ios/Runner/Transfer/NearbyTransferPlugin.swift).

## Group playback

Read [the player](mobile/lib/features/ride_player/ride_player_screen.dart) or [the system audio handler](mobile/lib/core/audio/ride_audio_handler.dart) to see where a tap begins. Both call `RideController.submitPlaybackAction`. A [PlaybackCommand](mobile/lib/core/models/playback_command.dart) describes the action. A [RideSnapshot](mobile/lib/core/models/ride_snapshot.dart) describes the whole ride at a point in time.

| Action | Result when accepted |
| --- | --- |
| Play | Resume the current song, or restart at zero if it ended. Every active rider must have it. |
| Pause | Hold the position the group will reach at the scheduled time. |
| Seek | Jump to a nonnegative position in milliseconds. Seeking beyond the duration stops at the end. A paused ride stays paused. |
| Next | Check readiness for the destination, move to position zero and preserve the play state at execution time. The last song wraps to the first. The app disables Next for a single song. |

Group playback stops when a song finishes. There is no automatic advance. If the group is already paused at the end, use **Next**, then **Play**.

### From a request to sound

1. The controller checks the connection and the relevant song. Even for Next it sends the **current** track ID. This lets the coordinator reject an old tap if the group already moved on.
2. The active mode determines who makes the decision.
   - **Online** uses [server.ts](server/src/server.ts) → `playbackRequestFrom` → [RoomManager.submitCommand](server/src/room_manager.ts). The server chooses the sequence and time. [protocol.ts](server/src/protocol.ts) shows the fields in a request and the extra information in the accepted command.
   - **Nearby** uses [OfflineBleTransport](mobile/lib/core/transport/offline_ble_transport.dart) → `_order` → `_accept`. The host measures how quickly peers reply, projects playback to a future time, calls [planPlayback](mobile/lib/core/ride/group_playback.dart) and coordinates with the participating backup through `_replicateChange`.
3. Both paths deliver a [RideCommandEvent](mobile/lib/core/transport/ride_transport.dart) to the controller. It ignores commands from another session, a different host epoch or an old sequence. A new snapshot can bring a rider up to date after a missed message.
4. `_reconcile` compares the group position to the local engine. `_applyTimeline` checks the file and asks [JustAudioEngine](mobile/lib/core/audio/just_audio_engine.dart) to load, play, pause or seek. Mobile checks again every two seconds and tolerates up to 250 ms of position drift when playback otherwise matches.

**Clock example.** Suppose the server receives Play at 1,000 ms and chooses a start time of 1,400 ms. It receives Pause at 3,000 ms and schedules it for 3,400 ms. The song plays for 3,400 − 1,400 = **2,000 ms**. You can step through this with the fake clock in [rooms.test.js](server/tests/rooms.test.js). Nearby measures its own delay. The 400 ms rule belongs to Online.

### Reading the Online messages

| Message | Meaning |
| --- | --- |
| `create_room`, `join_room`, `resume_room` → `room_entered` | Establish membership and receive the initial snapshot and timing. |
| `report_tracks` → `room_snapshot` when readiness changes | Tell the server which queued files match and refresh the lobby. |
| `submit_command` → `command_accepted` | Tell everyone, including the sender, which song, position and time to use. |
| `request_ok` or `request_error` | Answer the sender’s specific request using its `requestId`. The group follows the accepted command for playback. |
| `heartbeat`, `clock_probe`, `clock_reply` | Keep membership active and estimate room time. |
| `remove_queue_track`, `leave_room`, `end_room` | Remove a shared queue entry, leave individually or end the room for all riders. |

## Recovery and ending

**Online.** [OnlineRideTransport._scheduleRetry](mobile/lib/core/transport/online_ride_transport.dart) reconnects after signal loss. [RoomManager](server/src/room_manager.ts) marks a rider offline after ten seconds without contact. If the host is gone, an online backup takes priority, followed by the earliest active member. The host epoch increases. An ordinary disconnected rider has a two-minute window from last contact before their place can be reclaimed. A returning rider reports file matches again. Restarting the server clears all rooms.

**Nearby.** [BackupHostController](mobile/lib/core/ride/backup_host_controller.dart) watches for host loss. A designated backup needs a current rider list to take over. Once a backup is participating, the primary stops hosting after ten seconds without authenticated contact with it. During handoff, group controls may pause. [RideRecovery](mobile/lib/features/ride_lobby/ride_recovery.dart) offers discovery retry when available.

**Leave or end.** `RideController.leave` exits on this phone. Only the host can call `endRide` for everyone. Online sends `room_closed`. Nearby waits for confirmations. If ending is unconfirmed, retry while parked and in range. Leaving locally can leave other phones playing.

## Sharing and web modules

| User goal | Module and expected behavior |
| --- | --- |
| Get the Android installer | [ShareAppScreen](mobile/lib/features/app_share/share_app_screen.dart) uses [AppInstaller](mobile/lib/features/app_share/app_installer.dart) for the APK and [ApkServer](mobile/lib/features/app_share/apk_server.dart) for a temporary download on trusted Wi-Fi. Stop sharing, leave the screen or wait ten minutes to close the link. |
| Send a browser player address | [PlayerShare](mobile/lib/features/app_share/player_share.dart) shares access to the running player. The rider still needs an invitation to enter a particular room. |
| Play in a browser | [launch.mjs](server/launch.mjs) starts the Windows player on port 38147. [app.js](server/web/app.js) handles controls and `applyTimeline`, [files.js](server/web/files.js) reads local files, [room.js](server/web/room.js) handles Online messages and [invites.js](server/web/invites.js) handles links and QR codes. |
| Edit the product website | [App.jsx](website/src/App.jsx) selects the page. [usePlayer.js](website/src/player/usePlayer.js) runs the music preview. [SharePage.jsx](website/src/sharing/SharePage.jsx) can display an existing invite as a QR. [release.js](website/src/release.js) determines whether a download is configured. The site runs independently and creates no ride rooms. See the [website guide](website/README.md). |

## Checks and debugging

Start in the folder shown. These commands assume the dependencies in the [README](README.md) are installed.

| Feature | First check | What it covers |
| --- | --- | --- |
| Home and setup | `mobile` → `flutter test test/home_screen_test.dart` | Small screens, active rides, retry and solo navigation |
| Solo | `mobile` → `flutter test test/solo_queue_test.dart test/ride_log_test.dart` | Playlist order and recorded ride calculations |
| Invites and Nearby login | `mobile` → `flutter test test/scan_ride_screen_test.dart test/nearby_login_test.dart` | Scanning flow and login checks |
| Lobby | `mobile` → `flutter test test/track_readiness_test.dart test/ride_lobby_screen_test.dart` | Checking versus missing files and how the lobby responds |
| Group rules | `mobile` → `flutter test test/group_playback_test.dart` | Nearby decisions without Bluetooth |
| Online rules and messages | `server` → `npm.cmd test` | TypeScript build, in-memory rooms and localhost WebSocket tests |
| Product website | `website` → `npm.cmd run build` then `npm.cmd test` | Static pages, QR inputs and music preview data |

**If Start is disabled**, inspect `snapshot.currentTrack`, `readyTrackIndexes`, `stateControlsConnected` and `_engine.blocked` in `_buildState`. **If Start succeeds but this phone is silent**, inspect `_acceptCommand`, `_reconcile` and `_applyTimeline` in that order. Compare the local hash and position to the current song and room time.

**Before changing a rule**, add an example that describes the expected outcome. Run both group suites when changing playback. If the message format changes, also check the browser player and the Dart models. Edit `server/src/` and `website/src/` directly. Their `dist/` folders are generated.

**Device checks remain separate.** While parked, use two phones to check pairing, file acceptance, headphone output, screen lock, host loss and reconnection. The automated tests simulate parts of those flows and cannot establish how two physical devices sound together.
