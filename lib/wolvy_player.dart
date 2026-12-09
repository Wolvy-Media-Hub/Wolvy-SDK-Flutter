/// Plays Wolvy's DRM-protected video in Flutter apps: Widevine through the native Wolvy
/// Android SDK and FairPlay through the Wolvy iOS SDK, with the viewer watermark, screen-capture
/// protection and the account's quality rules, the same methods and events as Wolvy's web Player
/// API, and offline downloads ([WolvyDownloads]).
library;

export 'src/controller.dart' show WolvyPlayerController;
export 'src/downloads.dart';
export 'src/events.dart';
export 'src/models.dart';
export 'src/view.dart' show WolvyPlayerView;
