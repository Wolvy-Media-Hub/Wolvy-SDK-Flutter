import 'dart:async';

import 'package:flutter/services.dart';

import 'models.dart';

/// Where a download stands. [name] is the value every Wolvy SDK uses.
enum WolvyDownloadState {
  /// Waiting: for Wolvy's answer and the licence, for the network, or for another download.
  queued,
  downloading,

  /// Paused by [WolvyDownloads.pause].
  paused,

  /// On the phone: plays with or without a connection until [WolvyDownload.expiresAt].
  downloaded,

  /// The licence ended while the phone was offline. Online, the SDK renews it (or finds it revoked).
  expired,

  /// The account removed it, or the viewer may no longer download it: the files and licence are
  /// deleted. Call [WolvyDownloads.remove] to take it off the list.
  revoked,

  /// It stopped; [WolvyDownload.error] says why. [WolvyDownloads.download] again tries again.
  failed;

  static WolvyDownloadState fromValue(String? v) =>
      WolvyDownloadState.values.firstWhere((s) => s.name == v, orElse: () => WolvyDownloadState.failed);
}

/// One downloaded (or downloading) video, as [WolvyDownloads.list] and the download events give it.
class WolvyDownload {
  const WolvyDownload({
    required this.videoId,
    required this.accountId,
    required this.state,
    this.title,
    this.percent = 0,
    this.bytes = 0,
    this.height,
    this.expiresAt,
    this.error,
  });

  final String videoId;
  final int accountId;

  /// The video's title, when Wolvy gave one.
  final String? title;
  final WolvyDownloadState state;

  /// 0 to 100.
  final double percent;

  /// Bytes on the phone so far.
  final int bytes;

  /// The height of the downloaded quality (e.g. 720), once chosen.
  final int? height;

  /// When the licence ends unless it is renewed, in Unix seconds (see [expiresAtTime]). The SDK
  /// renews it by itself while the phone is online. Null before the licence is fetched.
  final int? expiresAt;

  /// For [WolvyDownloadState.failed] and [WolvyDownloadState.revoked]: why.
  final WolvyError? error;

  /// [expiresAt] as a local time.
  DateTime? get expiresAtTime => expiresAt == null ? null : DateTime.fromMillisecondsSinceEpoch(expiresAt! * 1000);

  static WolvyDownload fromMap(Map<dynamic, dynamic> m) => WolvyDownload(
        videoId: (m['videoId'] as String?) ?? '',
        accountId: (m['accountId'] as num?)?.toInt() ?? 0,
        title: m['title'] as String?,
        state: WolvyDownloadState.fromValue(m['state'] as String?),
        percent: (m['percent'] as num?)?.toDouble() ?? 0,
        bytes: (m['bytes'] as num?)?.toInt() ?? 0,
        height: (m['height'] as num?)?.toInt(),
        expiresAt: (m['expiresAt'] as num?)?.toInt(),
        error: m['error'] is Map ? WolvyError.fromMap(m['error'] as Map) : null,
      );

  @override
  String toString() => 'WolvyDownload($videoId, ${state.name}, ${percent.toStringAsFixed(1)} %'
      '${height == null ? '' : ', ${height}p'})';
}

/// Download events, on [WolvyDownloads.events]. [name] is the name every Wolvy SDK uses.
sealed class WolvyDownloadEvent {
  const WolvyDownloadEvent(this.name);
  final String name;

  static WolvyDownloadEvent? fromMap(Map<dynamic, dynamic> m) {
    final data = (m['data'] as Map?) ?? const {};
    WolvyDownload download() => WolvyDownload.fromMap((data['download'] as Map?) ?? const {});
    switch (m['name']) {
      case 'downloadProgress':
        return WolvyDownloadProgressEvent(download());
      case 'downloadState':
        return WolvyDownloadStateEvent(download());
      case 'downloadFailed':
        final d = download();
        final e = data['error'] is Map ? WolvyError.fromMap(data['error'] as Map) : d.error;
        return WolvyDownloadFailedEvent(d, e ?? const WolvyError(WolvyErrorCode.failed, ''));
      case 'downloadRemoved':
        return WolvyDownloadRemovedEvent((data['videoId'] as String?) ?? '');
    }
    return null;
  }
}

/// About once a second while a download runs.
class WolvyDownloadProgressEvent extends WolvyDownloadEvent {
  const WolvyDownloadProgressEvent(this.download) : super('downloadProgress');
  final WolvyDownload download;
}

/// The state changed, or the licence was renewed ([WolvyDownload.expiresAt] moved).
class WolvyDownloadStateEvent extends WolvyDownloadEvent {
  const WolvyDownloadStateEvent(this.download) : super('downloadState');
  final WolvyDownload download;
}

/// It failed or was revoked; [download] has the new state. [WolvyError.reason] says why:
/// `offline_not_allowed`, `download_not_allowed`, `device_limit`, `attestation_required`,
/// `download_not_supported`, `download_revoked`, `hardware_drm_required`, `licence_refused`,
/// `storage_full`, `network`, `viewer_token_required`.
class WolvyDownloadFailedEvent extends WolvyDownloadEvent {
  const WolvyDownloadFailedEvent(this.download, this.error) : super('downloadFailed');
  final WolvyDownload download;
  final WolvyError error;
}

/// [WolvyDownloads.remove] finished: the files and the licence are gone.
class WolvyDownloadRemovedEvent extends WolvyDownloadEvent {
  const WolvyDownloadRemovedEvent(this.videoId) : super('downloadRemoved');
  final String videoId;
}

/// The app's offline downloads: a viewer downloads a video and plays it without a connection
/// until its licence ends. The downloads belong to the native side, so they go on when no
/// Flutter screen shows them (and, on iOS, when the app is in the background).
///
/// ```dart
/// final downloads = WolvyDownloads.instance;
/// // Renewals need a fresh token that allows downloads when the one kept with the download has expired.
/// downloads.tokenProvider = (video) => myServer.viewerToken(video.videoId, download: true);
/// downloads.events.listen((e) { if (e is WolvyDownloadStateEvent) refreshList(); });
/// await downloads.download(WolvyVideo(videoId: id, accountId: 42, viewerToken: tokenWithAllowDownload));
///
/// // Later, online or not: WolvyPlayerController.load plays the downloaded copy.
/// await player.load(WolvyVideo(videoId: id, accountId: 42, viewerToken: anyToken));
/// ```
///
/// Wolvy decides who may download: the account turns offline on, your server allows it per
/// viewer (`allow_download` on the viewer token), and only proven apps download (app
/// protection). On Android, declare the download service in `AndroidManifest.xml` (README).
/// Methods throw [WolvyError]; refusals during a download arrive as [WolvyDownloadFailedEvent].
class WolvyDownloads {
  WolvyDownloads._() {
    _channel.setMethodCallHandler(_fromNative);
  }

  /// The app's downloads.
  static final WolvyDownloads instance = WolvyDownloads._();

  /// The quality [download] takes when none is named.
  static const int defaultMaxHeight = 720;

  static const MethodChannel _channel = MethodChannel('net.wolvy.player/downloads');

  late final StreamController<WolvyDownloadEvent> _events = StreamController<WolvyDownloadEvent>.broadcast(
    // The native side opens the downloads (and starts sending events) on its first call.
    onListen: () => _invoke('listen').catchError((Object _) => null),
  );
  final Map<String, WolvyVideo> _videos = {};
  WolvyTokenProvider? _tokenProvider;

  /// Download events. A broadcast stream: listen as many times as you like.
  Stream<WolvyDownloadEvent> get events => _events.stream;

  /// Asked for a viewer token that allows downloads (`allow_download`) when a renewal needs one
  /// and the token kept with the download has expired. Fetch it from your server. Without it, a
  /// licence is renewed only while that token is valid, or when the video is played with a token
  /// that allows downloads.
  WolvyTokenProvider? get tokenProvider => _tokenProvider;
  set tokenProvider(WolvyTokenProvider? provider) {
    _tokenProvider = provider;
    _invoke('setTokenProvider', {'enabled': provider != null}).catchError((Object _) => null);
  }

  /// Downloads [video] (or continues it, or renews its licence when it is due): the tallest
  /// quality at or under [maxHeight] (720 by default; 480 at most on an Android phone with
  /// software DRM), its audio and captions. The licence comes first, so a refusal costs no
  /// bandwidth. The viewer token must allow downloads (`allow_download`).
  Future<void> download(WolvyVideo video, {int maxHeight = defaultMaxHeight}) async {
    _videos[video.videoId] = video;
    await _invoke('download', {
      'videoId': video.videoId,
      'accountId': video.accountId,
      'viewerToken': video.viewerToken,
      'hasTokenProvider': video.tokenProvider != null,
      'maxHeight': maxHeight,
    });
  }

  Future<void> pause(String videoId) => _invoke('pause', {'videoId': videoId});
  Future<void> resume(String videoId) => _invoke('resume', {'videoId': videoId});

  /// Deletes the files and the licence, and tells Wolvy (now or when next online), which frees
  /// the viewer's device.
  Future<void> remove(String videoId) => _invoke('remove', {'videoId': videoId});
  Future<void> removeAll() => _invoke('removeAll');

  /// Every download, newest first.
  Future<List<WolvyDownload>> list() async =>
      ((await _invoke('list') as List?) ?? const []).map((e) => WolvyDownload.fromMap(e as Map)).toList();

  Future<WolvyDownload?> get(String videoId) async {
    final m = await _invoke('get', {'videoId': videoId});
    return m == null ? null : WolvyDownload.fromMap(m as Map);
  }

  /// Sends offline plays, deletes revoked downloads and renews due licences. The SDK also does it
  /// at start, when the network comes back and after each play.
  Future<void> sync() => _invoke('sync');

  Future<Object?> _fromNative(MethodCall call) async {
    final args = (call.arguments as Map?) ?? const {};
    switch (call.method) {
      case 'event':
        final e = WolvyDownloadEvent.fromMap(args);
        if (e != null && !_events.isClosed) _events.add(e);
        return null;
      case 'fetchViewerToken':
        final videoId = (args['videoId'] as String?) ?? '';
        final known = _videos[videoId];
        final provider = known?.tokenProvider ?? _tokenProvider;
        if (provider == null) return null;
        // A failure here reaches the native side as an error: the renewal waits for the next sync.
        return provider(known ??
            WolvyVideo(
              videoId: videoId,
              accountId: (args['accountId'] as num?)?.toInt() ?? 0,
              viewerToken: (args['viewerToken'] as String?) ?? '-',
            ));
    }
    throw MissingPluginException(call.method);
  }

  Future<Object?> _invoke(String method, [Map<String, Object?>? args]) async {
    try {
      return await _channel.invokeMethod<Object?>(method, args);
    } on PlatformException catch (e) {
      final details = e.details is Map ? e.details as Map : const {};
      throw WolvyError(WolvyErrorCode.fromValue(e.code), e.message ?? '', reason: details['reason'] as String?);
    }
  }
}
