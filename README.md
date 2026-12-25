# AirMessage Server

AirMessage Server runs in the Mac menu bar and connects clients directly to Messages on that Mac. This fork requires **an Apple silicon Mac running macOS 12 or later**. It uses the AirMessage 5.5 protocol over TCP with a mandatory password challenge and encrypted message traffic.

![AirMessage clients connected to AirMessage Server](README/overview.png)

## How it connects

The server listens for incoming client connections. It has no hosted sign-in, relay, third-party push delivery, telemetry, or online update checks. macOS handles message delivery through Messages and, if enabled, calls through FaceTime. Keep the client connected to receive live updates. Install future server builds manually.

The app stores the server password and a random installation ID in the Mac’s Keychain. The ID lets authenticated clients recognize the server. Local diagnostic logs go to the macOS log and `~/Library/Application Support/co.kolya.AirMessageServer/logs/`. Review them before sharing.

Existing direct installations of this fork keep their settings. Other installations go through password setup. The bundle identifier `co.kolya.AirMessageServer` keeps preferences, Keychain entries, and application support files separate from the upstream app.

## Build and test

Open `AirMessage.xcodeproj` in Xcode and select the shared **AirMessage** scheme. The project was tested with Xcode 27 and Swift 6.4 in Swift 5 language mode. The test target requires macOS 14 or later. Xcode resolves SQLite.swift on the first build using the version in [Package.resolved](AirMessage.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved).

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
2. Launch AirMessage, select **Set Server Password…** and set a strong, unique server password.
3. Allow Automation for Messages and grant AirMessage Full Disk Access to read message history and attachments. Restart AirMessage if macOS prompts you to do so.
4. In a compatible client, use the Mac’s address, the server password and TCP port `1359` by default. The listener accepts connections on all IPv4 interfaces. Restrict access to a trusted LAN or VPN and keep the port off the public internet.

For the web client, run its local WebSocket-to-TCP bridge on the computer running the browser. Configure the bridge to reach this Mac on the selected TCP port. On the same Mac the bridge can use `127.0.0.1:1359`. Browsers cannot connect to a raw TCP socket directly.

You can address a single recipient or an existing conversation. **Create new group chats in Messages on the Mac first.** The old workaround sent repeated Command-Return keystrokes to the foreground window and has been removed.

FaceTime support is experimental and depends on the current FaceTime interface. Enabling it requires Accessibility and Automation access for System Events. You can leave it off for messaging.

## Verification before distribution

The test host skips normal server startup. Tests use synthetic Messages databases and attachments, known protocol fixtures and a loopback TCP listener. They also cover password enforcement, the setup UI and migration of existing direct settings. No Messages account is required.

Before distributing a build, test with a dedicated Mac account and a compatible client. Check permission prompts, history sync, direct and existing-group sends, attachments and reconnects. Include the oldest supported macOS in testing. Exercise FaceTime separately if enabled, then sign and notarize the release.
