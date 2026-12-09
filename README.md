# Wolvy Flutter SDK (`wolvy_player`)

**1.0.0.** Android and iOS, with offline downloads.

Plays Wolvy's DRM-protected video in Flutter apps with the viewer watermark, screen-capture protection and the account's quality rules, and the same methods and events as Wolvy's web Player API. Built on the [Wolvy Android SDK](https://github.com/Wolvy-Media-Hub/Wolvy-SDK-Android) (Widevine) and the [Wolvy iOS SDK](https://github.com/Wolvy-Media-Hub/Wolvy-SDK-iOS) (FairPlay): this package holds no playback logic of its own, and the same Dart code runs on both.

- Your app's package name (Android) and bundle id (iOS) must be on your account's **Allowed apps** (Wolvy dashboard → Settings → Apps), each with its platform.
- The viewer token is signed on **your server** (`POST /v1/videos/{id}/playback-tokens`, or the [PHP](https://github.com/Wolvy-Media-Hub/Wolvy-SDK-PHP) and [Node.js](https://github.com/Wolvy-Media-Hub/Wolvy-SDK-Node) SDKs). Keep it short-lived and give a `tokenProvider`.

## Install

```bash
flutter pub add wolvy_player
```

Flutter 3.50 or later.

- **Android:** the Wolvy Android SDK (`net.wolvy:wolvy-player`) comes from Maven Central with it. `minSdk` 24.
- **iOS:** iOS 15 or later (with CocoaPods, `platform :ios, '15.0'` in `ios/Podfile`). The Wolvy iOS SDK is inside the package (a pinned copy of its sources, see `ios/wolvy_player/CORE_VERSION`), so it works with Swift Package Manager and with CocoaPods alike.

## Use

```dart
final player = WolvyPlayerController();

player.events.listen((e) {
  switch (e) {
    case WolvyProgressEvent(:final progress) when progress.percent >= 90:
      markLessonComplete();               // seconds actually watched, each once
    case WolvyErrorEvent(:final error):
      log('${error.code.value} ${error.reason}');
    default:
  }
});

// In build():
WolvyPlayerView(controller: player)

// Then:
await player.load(WolvyVideo(
  videoId: videoId,
  accountId: accountId,
  viewerToken: tokenFromYourServer,
  tokenProvider: (video) => myServer.freshViewerToken(video.videoId),
));
```

`WolvyVideo.fromEmbedUrl(url)` reads the three values from the `embed_url` that the playback-tokens call returns.

| Controller | |
|---|---|
| `load(video, autoplay: true, preferDownload: true)` | Plays the downloaded copy when there is one (see below); `preferDownload: false` streams |
| `play()`, `pause()`, `seek(seconds)`, `mute()`, `unmute()`, `setVolume(0..1)` | |
| `setPlaybackRate(rate)` | 0.5, 0.75, 1, 1.25, 1.5 or 2 |
| `setQuality(height or null)`, `setCaptions(language or null)` | null = automatic / off |
| `getState()`, `getQualities()`, `getCaptions()`, `getProgress()`, `getVideoInfo()` | |
| `retry()` | after an error |
| `events` | `WolvyReadyEvent`, `WolvyPlayEvent`, `WolvyPauseEvent`, `WolvyEndedEvent`, `WolvySeekedEvent`, `WolvyTimeUpdateEvent`, `WolvyProgressEvent`, `WolvyVolumeChangeEvent`, `WolvyRateChangeEvent`, `WolvyQualityChangeEvent`, `WolvyCaptionsChangeEvent`, `WolvyFullscreenChangeEvent`, `WolvyErrorEvent`, `WolvyCaptionCueEvent`, `WolvyScreenCaptureChangeEvent` (iOS) |

Errors are `WolvyError` with the web codes (`network_error`, `playback_error`, `device_not_supported`, `not_ready`, `invalid_argument`, `destroyed`, `failed`) and a `reason` (`app_not_allowed`, `viewer_token_required`, `hardware_drm_required`…).

## Offline downloads

A viewer downloads a video in your app and watches it without a connection until its licence ends. The video stays encrypted in the app's private storage and plays only on that phone. Wolvy decides who may download, never the app:

- **Your account** turns offline on in the dashboard (every Multi-DRM plan) and sets how many days a download plays (7 by default, up to 30), how many devices a viewer may hold downloads on (2 by default) and whether Android phones with software DRM may download (off by default; then 480p at most).
- **Your server** allows it per viewer: `allow_download: true` (or a number of days) on `POST /v1/videos/{id}/playback-tokens`.
- **Only proven apps** download: set up app protection first (below). A sideloaded, re-signed or modified app is refused (`attestation_required`).

**Android:** declare the Wolvy Android SDK's download service in `android/app/src/main/AndroidManifest.xml` (apps that only stream need nothing):

```xml
<uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
<uses-permission android:name="android.permission.FOREGROUND_SERVICE_DATA_SYNC" />
<uses-permission android:name="android.permission.POST_NOTIFICATIONS" />
<application …>
    <service
        android:name="net.wolvy.player.WolvyDownloadService"
        android:exported="false"
        android:foregroundServiceType="dataSync" />
</application>
```

On Android 13 and later, ask for the notification permission before the first download so its progress notification shows (for example with the `permission_handler` plugin). Downloads run without it, with no notification.

**iOS:** nothing to add. Downloads go on in the background, and the plugin hands iOS's background session events to the SDK. FairPlay downloads need a real iPhone or iPad.

```dart
final downloads = WolvyDownloads.instance;
// Renewals need a fresh token that allows downloads when the one kept with the download has expired.
downloads.tokenProvider = (video) => myServer.viewerToken(video.videoId, download: true);
downloads.events.listen((e) {
  switch (e) {
    case WolvyDownloadProgressEvent(:final download):
      showProgress(download.videoId, download.percent);
    case WolvyDownloadFailedEvent(:final error):
      showError(error.reason);              // device_limit, download_not_allowed…
    default:
      refreshList();
  }
});
await downloads.download(WolvyVideo(videoId: id, accountId: 42, viewerToken: tokenWithAllowDownload)); // 720p by default

// Later, online or not: the downloaded copy plays.
await player.load(WolvyVideo(videoId: id, accountId: 42, viewerToken: anyToken));
```

| `WolvyDownloads.instance` | |
|---|---|
| `download(video, maxHeight: 720)` | The tallest quality at or under `maxHeight` (480 at most on an Android phone with software DRM), its audio and captions. The licence is asked for first, so a refused download uses no bandwidth. Calling it again continues a stopped download or renews a due licence |
| `pause(videoId)`, `resume(videoId)` | |
| `remove(videoId)`, `removeAll()` | Deletes the files and the licence, and tells Wolvy (now or when next online), which frees the viewer's device |
| `list()`, `get(videoId)` | `WolvyDownload`: `state` (`queued`, `downloading`, `paused`, `downloaded`, `expired`, `revoked`, `failed`), `percent`, `bytes`, `height`, `expiresAt` (Unix seconds; `expiresAtTime`), `error` |
| `sync()` | Sends offline plays, deletes revoked downloads and renews due licences. The SDK also does it when the app starts, when the network comes back and after each play |
| `tokenProvider` | For renewals, see above |
| `events` | `WolvyDownloadProgressEvent` (about once a second), `WolvyDownloadStateEvent`, `WolvyDownloadFailedEvent` (with `error`), `WolvyDownloadRemovedEvent` |

- **Licence time** counts from the download (or the last renewal), played or not. While the phone is online, the SDK renews it by itself with a token that allows downloads: the one kept with the download while it is valid, the one the video is played with, or `tokenProvider`'s. A phone that stays offline past the end gets `download_expired` until it is online again.
- **Revocation:** when you remove a viewer's downloads (dashboard, or `DELETE /v1/viewers/{viewer_id}/downloads`), the SDK finds it the next time the phone is online and deletes the files (`revoked`).
- **Analytics:** a download is not a view. Plays of a downloaded video are kept on the phone and sent when it is online.
- **Failure reasons** (`WolvyError.reason`): `offline_not_allowed`, `download_not_allowed`, `device_limit`, `attestation_required`, `download_not_supported`, `download_revoked`, `hardware_drm_required`, `licence_refused`, `storage_full`, `network`; `download_service_missing` when the Android service is not declared.

## Good to know

- **Android: hybrid composition.** `WolvyPlayerView` embeds the native player with hybrid composition, the only way a hardware-protected (Widevine L1) picture shows in Flutter: the default texture layer draws native views into a texture, and a protected picture there is black (tested on phones). Scrolling a page around the player costs a little more on older Android versions.
- **iOS: a UIKit view.** The view takes every touch in its area for its own controls. FairPlay needs a real iPhone or iPad: the simulator shows the steps up to the licence only.
- **The controller owns the player.** `WolvyPlayerView` only shows it, so playback goes on when Flutter rebuilds the view in another place (fullscreen, a new layout). On Android nothing plays until a view is on screen. Call `controller.dispose()` when you are done (it releases the native player).
- **Screen capture.** Android: the whole window is protected from screenshots and recordings while a player view is on screen (FLAG_SECURE). iOS: iOS keeps the FairPlay picture out of screenshots, recordings and mirroring by itself (the picture is black there); `WolvyScreenCaptureChangeEvent` says when a recording or mirroring starts or stops, if you want to do more (pause, cover).
- **Quality.** Android follows Wolvy's licence server: hardware DRM gets every quality, software DRM 480p and below, and nothing at all when the account has App-Only on. iOS has hardware DRM on every device; `setQuality` sets a ceiling there (AVPlayer adapts below it).
- **Fullscreen**: the player's button sends `WolvyFullscreenChangeEvent`; your app resizes the view (the example shows how).
- **App protection.** Set it up once per app in the dashboard (Settings → Apps → Allowed apps → Protection):
  - **Android:** the app signing key's SHA-256 and your own Play Integrity keys;
  - **iOS:** your Apple team id.

  The app then proves it is genuine before playback, and plays like Wolvy Player (with App-Only on, also on Android phones without hardware DRM). Only your published app is proven: sideloaded or re-signed copies, rooted phones and emulators are refused. There's nothing to code. `WolvyState.attested` says whether it applies.

## Develop

Run `flutter test`, and in `example/`: `flutter build apk --release` (Android) or `flutter build ios --simulator` / `flutter build ios --release --no-codesign` (iOS). Add `net.wolvy.player.flutter.example` to a test account's Allowed apps, platform Android and platform iOS. The example's **Download**, **Remove**, **List** and **Sync** buttons try offline downloads (the account needs offline on, the token `allow_download`, and the app's protection set up).

To update the Wolvy iOS SDK inside the package: `tool/sync_ios_core.sh ../Wolvy-SDK-iOS` (a checkout at the wanted tag), then build and test; CI checks the copy against the commit in `ios/wolvy_player/CORE_VERSION`. `spike/` is an early test app.

To try changes to the Wolvy Android SDK, build it into your local Maven repository and set `wolvy.useMavenLocal=true` in the app's `android/gradle.properties`:

```bash
git clone https://github.com/Wolvy-Media-Hub/Wolvy-SDK-Android && cd Wolvy-SDK-Android && ./gradlew :wolvy-player:publishToMavenLocal
```

## Licence

Apache License 2.0 ([LICENSE](LICENSE)).
