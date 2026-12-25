# AirMessage Server

AirMessage Server runs in the Mac menu bar and connects AirMessage clients to Messages on that Mac.

![AirMessage for Android and AirMessage for web connected to AirMessage Server](README/overview.png)

[Android client](https://github.com/airmessage/airmessage-android) ·
[Web client](https://github.com/airmessage/airmessage-web) ·
[Community Connect server](https://github.com/airmessage/airmessage-connect-java)

## What changed in this fork

The [October 2022 baseline](https://github.com/airmessage/airmessage-server/commit/0cb840029046661da408814e1e1189575919177a) targeted Xcode 13, used a manual OpenSSL 3.0.5 build and depended on a WebSocket fork for older Macs. This fork requires **a Mac with Apple silicon running macOS 12 or later** and uses CryptoKit, CommonCrypto, URLSession and the system zlib. It keeps the AirMessage 5.5 packet format and Connect protocol 1.

Direct connections work without service credentials. Connect, crash reporting and update checks are disabled by default. The app uses its own bundle identifier, `co.kolya.AirMessageServer`, with separate preferences, application support files and Keychain entries. Set up the fork separately if you previously used the upstream app.

## Build and test

Open `AirMessage.xcodeproj` in Xcode and select the shared **AirMessage** scheme. The project was tested with Xcode 27 and Swift 6.4 in Swift 5 language mode. The test target requires macOS 14 or later. Xcode downloads the Swift packages on the first build using the versions in [Package.resolved](AirMessage.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved).

From the repository root, run the tests and build the Release app. Both configurations target `arm64` only.

```sh
xcodebuild -project AirMessage.xcodeproj -scheme AirMessage \
  -derivedDataPath build -disableAutomaticPackageResolution \
  -destination 'platform=macOS,arch=arm64' -configuration Debug test

xcodebuild -project AirMessage.xcodeproj -scheme AirMessage \
  -derivedDataPath build -disableAutomaticPackageResolution \
  -destination 'generic/platform=macOS' -configuration Release ARCHS=arm64 build
```

The app is at `build/Build/Products/Release/AirMessage.app`. Local builds use ad hoc signing. For a persistent installation, choose a stable signing identity and place the app in its final location before granting permissions. Rebuilding with ad hoc signing can require granting access again.

## Set up a direct connection

1. Sign in to Messages on your Mac and make sure you can send and receive messages.
2. Launch AirMessage, select **Configure Manually** and set a strong, unique server password.
3. Allow Automation for Messages and grant AirMessage Full Disk Access to read message history and attachments. Restart AirMessage if macOS prompts you to do so.
4. In a compatible client, use the Mac’s address, the server password and TCP port `1359` by default. The listener accepts connections on all IPv4 interfaces. Restrict access to a trusted LAN or VPN and keep the port off the public internet.

You can address a single recipient or an existing conversation. **Create new group chats in Messages on the Mac first.** The old workaround sent repeated Command-Return keystrokes to the foreground window and has been removed.

FaceTime support is experimental and depends on the current FaceTime interface. Enabling it requires Accessibility and Automation access for System Events. You can leave it off for messaging.

## Optional services

[Configuration.xcconfig](AirMessage/Configuration.xcconfig) contains the defaults. To override them locally, create `AirMessage/Secrets.xcconfig`, which Git ignores, and rebuild. Values are embedded in the app bundle. Only use credentials suitable for a distributed desktop client.

| Service | Settings |
| --- | --- |
| Connect | Set `FIREBASE_API_KEY`, `GOOGLE_OAUTH_CLIENT_ID`, `GOOGLE_OAUTH_CLIENT_SECRET` and a secure WebSocket `CONNECT_ENDPOINT`. Use a Google desktop OAuth client and enable Google sign-in for the Firebase project. Configure clients for the same relay and project. Please keep unofficial builds off the official AirMessage servers. |
| Crash reporting | Set `SENTRY_DSN` for Release builds. The build does not upload symbols automatically. |
| Updates | Set `UPDATE_BASE_URL` to an HTTPS directory hosting `server.json` and optionally `server-beta.json`. Users open the HTTPS download in a browser and install it manually. Clients cannot trigger an unattended installation. |

In an xcconfig file, `//` starts a comment. Use an empty build setting expansion to preserve the URL.

```xcconfig
CONNECT_ENDPOINT = wss:/$()/relay.example.org
UPDATE_BASE_URL = https:/$()/updates.example.org/airmessage
```

## Verification before distribution

The test host skips normal server startup. Tests use synthetic Messages databases and attachments, known protocol fixtures and a loopback TCP listener. They do not require a Messages account or service credentials.

Before distributing a build, test with a dedicated Mac account and a compatible client. Check permission prompts, history sync, direct and existing-group sends, attachments and reconnects. Include the oldest supported macOS in testing. Exercise any enabled relay, FaceTime and update settings separately, then sign and notarize the release.
