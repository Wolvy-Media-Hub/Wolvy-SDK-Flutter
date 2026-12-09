## 1.0.0

- **The first stable release.** From here the public API follows semantic versioning: nothing breaks before 2.0.0.
- Needs Flutter 3.50 or later, the version the plugin's Android and iOS builds are made and tested with.
- **Offline downloads**, from the Wolvy Android SDK 1.0.0 and iOS SDK 1.0.0. `WolvyDownloads.instance`: `download(video, maxHeight: 720)`, `pause`, `resume`, `remove`, `removeAll`, `list`, `get`, `sync`, a `tokenProvider` for renewals, and `events` (`WolvyDownloadProgressEvent`, `WolvyDownloadStateEvent`, `WolvyDownloadFailedEvent`, `WolvyDownloadRemovedEvent`). A download is encrypted, plays only on that phone, and ends with its licence unless the SDK renews it online. The account turns offline on, the viewer token allows it (`allow_download`), and only proven apps download.
- `WolvyPlayerController.load(video, preferDownload: true)` plays the downloaded copy when there is one, online or not; `preferDownload: false` streams.
- Android apps that download declare `net.wolvy.player.WolvyDownloadService` and its permissions (README). On iOS the plugin passes the background session's events to the SDK: nothing to add.
- A player's token request for a video that `load()` has since replaced gets an error, never the new video's token.
- Download renewals no longer send the token kept with a download to Dart: the token provider gets the video id, the account id and `viewerToken: '-'`. `WolvyDownloads` keeps no viewer tokens in memory, and `remove()` and `removeAll()` forget the video's own token provider.
- Download token providers stay in Dart: the native side asks Dart with the video id, and Dart picks the video's own provider or `WolvyDownloads.tokenProvider`. When a Flutter engine detaches, only its own provider is dropped on the native side (another engine's stays), and token requests still waiting fail at once.
- iOS: the plugin now hears when its Flutter engine goes away, so its players are released and its download token provider is dropped.
- `dispose()` while the native player is still being created no longer leaves the controller (and its video's token) reachable.
- After a hot restart, the first new player releases the players of the Dart code before it.
- On Android, an app that has downloaded before opens its downloads when the plugin starts, as on iOS: unfinished downloads go on, and offline plays are sent and due licences renewed from the app's start, not only once the app first uses `WolvyDownloads`.
- `WolvyScreenCaptureChangeEvent` (iOS): the screen started or stopped being recorded, mirrored or captured.
- `WolvyCaptionCueEvent` comes on iOS too; its doc said Android only.
- A change of `WolvyPlayerView.showControls` applies to the view on screen; it was read only when the native view was made.
- `WolvyVideo.fromEmbedUrl` throws only `FormatException`, as documented: a URL whose video id, account id or token the constructor refuses no longer throws `ArgumentError`.
- `WolvyVideoInfo.playerColor` is a positive 0xAARRGGBB on Android too (it was negative there), as on iOS: ready for `Color(playerColor!)`.
- Android: `download_service_missing` is given only when `WolvyDownloadService` is not declared; other errors arrive as `failed` with their message.
- iOS core copy: Wolvy-SDK-iOS 1.0.0 (`ios/wolvy_player/CORE_VERSION`).

## 0.3.0

- **App protection**, from the Wolvy Android SDK 0.2.0 and iOS SDK 0.2.0. When the account sets up protection for the app (dashboard: Settings → Protection → Allowed apps → Protection), the app proves it is genuine before playback: on Android with the customer's own Google Play Integrity, on iOS with Apple's App Attest. A proven app signs its requests and plays like Wolvy Player. Without the setup, or when the proof fails, it plays as before, unless the account only allows proven apps. There's nothing to code.
- `WolvyState.attested` (in `ready` and `getState()`). New error reasons: `attestation_required`, `device_compromised` (Android, `device_not_supported`), `app_not_genuine`, `attestation_failed`.
- iOS core copy: Wolvy-SDK-iOS 0.2.0 (`ios/wolvy_player/CORE_VERSION`).

## 0.2.0

- **iOS**: the same Dart API on the Wolvy iOS SDK 0.1.0 (AVPlayer and FairPlay), shown in a UIKit view. Works with Swift Package Manager and with CocoaPods; iOS 15 or later.
- The Wolvy iOS SDK's sources are carried in the package (`ios/wolvy_player/CORE_VERSION`), since CocoaPods trunk takes no new pods.
- `setQuality` on iOS sets a ceiling; captions, chapters, the watermark, fullscreen and the token provider work as on Android.

## 0.1.0

- `WolvyPlayerController` and `WolvyPlayerView` on the Wolvy Android SDK 0.1.0: Widevine playback through `app_render_video`, the web Player API's methods, events and error codes, a viewer-token provider for short-lived tokens, hybrid composition only.
- The player belongs to the controller, not the view: playback goes on when the view is rebuilt (fullscreen, a new layout).
- Android only.
