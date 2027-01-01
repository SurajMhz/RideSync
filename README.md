# RideSync

RideSync lets a group listen to the same track while each rider uses their own phone and headphones. The host controls playback. Each device checks its local copy of the track before the group starts.

- **Nearby rides** use Bluetooth for playback control. Sharing a missing track requires the recipient to accept it.
- **Online rides** use a WebSocket server to coordinate phones and browser players.
- **Solo rides** support playlists and optional GPS recording on the device.

## Explore the source

The initial implementation is split into stacked branches for review. [Browse the complete source and setup guide](https://github.com/SurajMhz/RideSync/tree/docs/setup-and-features/ridesync) or check it out locally.

```sh
git clone --branch docs/setup-and-features https://github.com/SurajMhz/RideSync.git
cd RideSync/ridesync
```

| Branch | Changes |
| --- | --- |
| `feature/ride-server` | Room coordination, browser playback and Windows launchers |
| `feature/mobile-sync` | Flutter audio, local library, native transports and file transfers |
| `feature/solo-and-sharing` | Solo recording, ride history and app sharing |
| `feature/ride-screens` | App entry point, setup, invites, library, lobby and group player |
| `feature/website` | Product website, music previews and QR tools |
| `docs/setup-and-features` | Build instructions, code walkthrough and feature guide |

## Development status

This repository contains source code. Bring your own development environment and keep test servers on a trusted network. No hosted service or signed installer is provided. Configure rides while parked.

Keep signing keys, passwords, private invites, GPS recordings and personal audio out of commits. Only the project's demo tracks belong in the bundled assets.

## Contributors

[SurajMhz](https://github.com/SurajMhz) leads RideSync. [OpenAI Codex](https://github.com/codex), an AI coding agent, contributed to development, testing, documentation and preparation of the public repository.
