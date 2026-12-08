// The Wolvy Flutter SDK's example: paste the embed_url that your server gets from
// POST /v1/videos/{id}/playback-tokens and press Play. In a real app the three values come from
// your own server, and the viewer token is never made in the app. Download needs a token made
// with allow_download, offline on for the account and app protection set up for this app.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wolvy_player/wolvy_player.dart';

void main() => runApp(const MaterialApp(title: 'Wolvy Flutter example', home: ExamplePage()));

class ExamplePage extends StatefulWidget {
  const ExamplePage({super.key});
  @override
  State<ExamplePage> createState() => _ExamplePageState();
}

class _ExamplePageState extends State<ExamplePage> {
  final _player = WolvyPlayerController();
  final _downloads = WolvyDownloads.instance;
  final _input = TextEditingController();
  final _log = <String>[];
  StreamSubscription<WolvyEvent>? _sub;
  StreamSubscription<WolvyDownloadEvent>? _downloadSub;
  bool _fullscreen = false;

  @override
  void initState() {
    super.initState();
    _sub = _player.events.listen((e) {
      final line = switch (e) {
        WolvyReadyEvent(:final state) => 'ready, ${state.duration.toStringAsFixed(0)} s',
        WolvyProgressEvent(:final progress) => 'progress ${progress.percent} % (${progress.seconds} s)',
        WolvyQualityChangeEvent(:final qualities) =>
          'quality ${qualities.available}, picked ${qualities.selected ?? 'auto'}, playing ${qualities.playing}',
        WolvyErrorEvent(:final error) => 'error ${error.code.value} (${error.reason}): ${error.message}',
        WolvyFullscreenChangeEvent(:final fullscreen) => _setFullscreen(fullscreen),
        WolvyTimeUpdateEvent() || WolvyCaptionCueEvent() => null,
        _ => e.name,
      };
      if (line != null) _add(line);
    });
    _downloadSub = _downloads.events.listen((e) {
      final line = switch (e) {
        WolvyDownloadProgressEvent(:final download) => '⇣ ${_describe(download)}',
        WolvyDownloadStateEvent(:final download) => '⇣ ${_describe(download)}',
        WolvyDownloadFailedEvent(:final download, :final error) =>
          '⇣ ✗ ${download.videoId} ${error.reason ?? error.code.value}: ${error.message}',
        WolvyDownloadRemovedEvent(:final videoId) => '⇣ removed $videoId',
      };
      _add(line);
    });
  }

  String _describe(WolvyDownload d) {
    final ends = d.expiresAtTime?.toString().substring(0, 16) ?? '–';
    final mb = (d.bytes / 1e6).toStringAsFixed(1);
    return '${d.videoId} ${d.state.name} ${d.percent.toStringAsFixed(1)} % $mb MB'
        '${d.height == null ? '' : ' ${d.height}p'} ends $ends${d.error == null ? '' : ' (${d.error!.reason})'}';
  }

  String _setFullscreen(bool on) {
    setState(() => _fullscreen = on);
    SystemChrome.setEnabledSystemUIMode(on ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations(
        on ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight] : DeviceOrientation.values);
    return 'fullscreen $on';
  }

  void _add(String line) {
    final t = DateTime.now().toIso8601String().substring(11, 19);
    setState(() => _log.insert(0, '$t  $line'));
  }

  WolvyVideo? _video() {
    try {
      // A real app passes tokenProvider: (video) => myServer.freshViewerToken(video.videoId)
      return WolvyVideo.fromEmbedUrl(_input.text);
    } on FormatException catch (e) {
      _add('not an embed URL with a viewer token: ${e.message}');
      return null;
    }
  }

  /// Plays the downloaded copy when there is one, unless [stream].
  Future<void> _play({bool stream = false}) async {
    final video = _video();
    if (video == null) return;
    try {
      final local = !stream && (await _downloads.get(video.videoId))?.state == WolvyDownloadState.downloaded;
      await _player.load(video, preferDownload: !stream);
      _add('load ${video.videoId}${stream ? ' (stream)' : local ? ' (the downloaded copy)' : ''}');
    } on WolvyError catch (e) {
      _add('error ${e.code.value} (${e.reason}): ${e.message}');
    }
  }

  Future<void> _download() async {
    final video = _video();
    if (video == null) return;
    await _try(() => _downloads.download(video), 'download ${video.videoId}');
  }

  Future<void> _remove() async {
    final video = _video();
    if (video == null) return;
    await _try(() => _downloads.remove(video.videoId), 'remove ${video.videoId}');
  }

  Future<void> _list() async {
    try {
      final all = await _downloads.list();
      _add('downloads: ${all.length}');
      for (final d in all) {
        _add('   ${_describe(d)}');
      }
    } on WolvyError catch (e) {
      _add('list: ${e.code.value} ${e.message}');
    }
  }

  Future<void> _try(Future<Object?> Function() call, String label) async {
    try {
      final r = await call();
      _add(r == null ? label : '$label → $r');
    } on WolvyError catch (e) {
      _add('$label: ${e.code.value} ${e.message}');
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    _downloadSub?.cancel();
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final playerView = WolvyPlayerView(controller: _player);
    return PopScope(
      canPop: !_fullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _fullscreen) _setFullscreen(false);
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Column(children: [
            if (!_fullscreen) ...[
              Padding(
                padding: const EdgeInsets.all(8),
                child: TextField(
                  controller: _input,
                  autocorrect: false,
                  style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(
                    hintText: 'embed_url from your server (https://embed.wolvy.stream/…?vt=…)',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              Wrap(spacing: 8, children: [
                ElevatedButton(onPressed: _play, child: const Text('Play')),
                OutlinedButton(onPressed: () => _play(stream: true), child: const Text('Stream')),
                OutlinedButton(onPressed: () => _try(_player.pause, 'pause()'), child: const Text('Pause')),
                OutlinedButton(
                    onPressed: () => _try(() async => (await _player.getState()).currentTime, 'currentTime'),
                    child: const Text('Time')),
                OutlinedButton(
                    onPressed: () => _try(() async {
                          final s = await _player.getState();
                          return _player.seek(s.currentTime + 10);
                        }, 'seek +10'),
                    child: const Text('+10 s')),
              ]),
              Wrap(spacing: 8, children: [
                OutlinedButton(onPressed: _download, child: const Text('Download')),
                OutlinedButton(onPressed: _remove, child: const Text('Remove')),
                OutlinedButton(onPressed: _list, child: const Text('List')),
                OutlinedButton(onPressed: () => _try(_downloads.sync, 'sync'), child: const Text('Sync')),
              ]),
            ],
            Expanded(flex: _fullscreen ? 1 : 3, child: playerView),
            if (!_fullscreen)
              Expanded(
                flex: 2,
                child: ListView(
                  padding: const EdgeInsets.all(8),
                  children: [for (final l in _log) SelectableText(l, style: const TextStyle(color: Colors.white70, fontSize: 11))],
                ),
              ),
          ]),
        ),
      ),
    );
  }
}
