# RideSync

RideSync lets a group listen to the same track while each rider uses their own phone and headphones. The host controls playback. Each device checks its local copy of the track before the group starts.

- **Nearby rides** use Bluetooth for playback control. Sharing a missing track requires the recipient to accept it.
- **Online rides** use a WebSocket server to coordinate phones and browser players.
- **Solo rides** support playlists and optional GPS recording on the device.

## Get started

[Set up RideSync](ridesync/README.md) or explore the [feature guide](ridesync/FEATURES.md) and [code walkthrough](ridesync/CODE-GUIDE.md).

```sh
git clone https://github.com/SurajMhz/RideSync.git
cd RideSync/ridesync
```

| Component | Where to start |
| --- | --- |
| Flutter app | [Android setup](ridesync/mobile/deploy/android.md) and [iOS setup](ridesync/mobile/deploy/ios.md) |
| Ride server and browser player | [Local setup](ridesync/README.md) and [server source](ridesync/server/) |
| Website and session player | [Website guide](ridesync/website/README.md) |

## Development status

This repository contains source code. Bring your own development environment and keep test servers on a trusted network. No hosted service or signed installer is provided. Configure rides while parked.

Keep signing keys, passwords, private invites, GPS recordings and personal audio out of commits. Only the project's demo tracks belong in the bundled assets.

## Contributors

[SurajMhz](https://github.com/SurajMhz) leads RideSync. [OpenAI Codex](https://github.com/codex), an AI coding agent, contributed to development, testing, documentation and preparation of the public repository.
