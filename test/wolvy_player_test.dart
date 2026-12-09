import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wolvy_player/wolvy_player.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const plugin = MethodChannel('net.wolvy.player');
  const channel = MethodChannel('net.wolvy.player/player_7');
  const codec = StandardMethodCodec();

  group('WolvyVideo', () {
    test('reads the embed_url that the API returns', () {
      final v = WolvyVideo.fromEmbedUrl('https://embed.wolvy.stream/a1b2c3d4e5f60718293a/NDI=?vt=eyJ2aWQiOiJ1In0.sig%2B');
      expect(v.videoId, 'a1b2c3d4e5f60718293a');
      expect(v.accountId, 42);
      expect(v.viewerToken, 'eyJ2aWQiOiJ1In0.sig+');
      expect(WolvyVideo.fromEmbedUrl('https://embed.wolvy.stream/v1/NDI?vt=x').accountId, 42); // unpadded
    });

    test('refuses URLs without the three values', () {
      expect(() => WolvyVideo.fromEmbedUrl('https://embed.wolvy.stream/v1/NDI='), throwsFormatException);
      expect(() => WolvyVideo.fromEmbedUrl('https://embed.wolvy.stream/v1?vt=x'), throwsFormatException);
      expect(() => WolvyVideo.fromEmbedUrl('https://embed.wolvy.stream/v1/bm90IGEgbnVtYmVy?vt=x'), throwsFormatException);
      // Values the constructor refuses are a FormatException here too, never an ArgumentError.
      for (final url in [
        'https://embed.wolvy.stream/bad%20id/NDI=?vt=x', // a video id with a space
        'https://embed.wolvy.stream/v1/MA==?vt=x', // account 0
        'https://embed.wolvy.stream/v1/LTE=?vt=x', // account -1
        'https://embed.wolvy.stream/v1/NDI=?vt=%20', // a blank token
        'https://embed.wolvy.stream/v1/NDI=?vt=%E0%A4%A', // a broken escape
      ]) {
        expect(() => WolvyVideo.fromEmbedUrl(url), throwsFormatException, reason: url);
      }
      expect(() => WolvyVideo(videoId: 'bad id!', accountId: 1, viewerToken: 't'), throwsArgumentError);
      expect(() => WolvyVideo(videoId: 'v', accountId: 1, viewerToken: ' '), throwsArgumentError);
    });

    test('toString never shows the token', () {
      expect(WolvyVideo(videoId: 'v', accountId: 7, viewerToken: 'secret-value').toString(), isNot(contains('secret')));
    });
  });

  group('WolvyDownloads', () {
    const downloadsChannel = MethodChannel('net.wolvy.player/downloads');
    final downloads = WolvyDownloads.instance;
    late List<MethodCall> calls;
    late Object? Function(MethodCall) answer;

    setUp(() {
      calls = [];
      answer = (_) => null;
      messenger.setMockMethodCallHandler(downloadsChannel, (call) async {
        calls.add(call);
        return answer(call);
      });
    });
    tearDown(() async {
      messenger.setMockMethodCallHandler(downloadsChannel, null);
      downloads.tokenProvider = null;
      await downloads.removeAll().catchError((Object _) {}); // forgets the videos' own providers
    });

    Future<Object?> fromNative(String method, Object? args) async {
      Object? result;
      await messenger.handlePlatformMessage(downloadsChannel.name, codec.encodeMethodCall(MethodCall(method, args)), (data) {
        result = data == null ? null : codec.decodeEnvelope(data);
      });
      return result;
    }

    const downloaded = {
      'videoId': 'vid', 'accountId': 42, 'title': null, 'state': 'downloaded', 'percent': 100.0,
      'bytes': 7800000, 'height': 720, 'expiresAt': 1765900000, 'error': null,
    };

    test('download sends the video, its token and the height', () async {
      await downloads.download(WolvyVideo(videoId: 'vid', accountId: 42, viewerToken: 'tok'));
      await downloads.download(WolvyVideo(videoId: 'vid', accountId: 42, viewerToken: 'tok', tokenProvider: (_) async => 'x'), maxHeight: 480);
      expect(calls.map((c) => c.method), ['download', 'download']);
      expect(calls[0].arguments, {'videoId': 'vid', 'accountId': 42, 'viewerToken': 'tok', 'hasTokenProvider': false, 'maxHeight': 720});
      expect((calls[1].arguments as Map)['hasTokenProvider'], true);
      expect((calls[1].arguments as Map)['maxHeight'], 480);
    });

    test('list and get read the native answers', () async {
      answer = (c) => switch (c.method) {
            'list' => [
                downloaded,
                {
                  'videoId': 'v2', 'accountId': 42, 'state': 'revoked', 'percent': 0, 'bytes': 0,
                  'error': {'code': 'network_error', 'message': 'This download was removed.', 'reason': 'download_revoked'},
                },
              ],
            'get' => (c.arguments as Map)['videoId'] == 'vid' ? downloaded : null,
            _ => null,
          };
      final all = await downloads.list();
      expect(all.map((d) => d.state), [WolvyDownloadState.downloaded, WolvyDownloadState.revoked]);
      expect(all[0].height, 720);
      expect(all[0].bytes, 7800000);
      expect(all[0].expiresAtTime, DateTime.fromMillisecondsSinceEpoch(1765900000 * 1000));
      expect(all[1].error?.reason, 'download_revoked');
      expect((await downloads.get('vid'))?.percent, 100);
      expect(await downloads.get('other'), isNull);
      await downloads.pause('vid');
      await downloads.resume('vid');
      await downloads.remove('vid');
      await downloads.removeAll();
      await downloads.sync();
      expect(calls.skip(3).map((c) => c.method), ['pause', 'resume', 'remove', 'removeAll', 'sync']);
      expect(calls[5].arguments, {'videoId': 'vid'});
    });

    test('an unknown state reads as failed', () {
      expect(WolvyDownloadState.fromValue('something new'), WolvyDownloadState.failed);
      expect(WolvyDownloadState.values.map((s) => s.name),
          ['queued', 'downloading', 'paused', 'downloaded', 'expired', 'revoked', 'failed']);
    });

    test('native errors become WolvyError with the reason', () async {
      answer = (_) => throw PlatformException(code: 'failed', message: 'no service', details: {'reason': 'download_service_missing'});
      await expectLater(
          downloads.download(WolvyVideo(videoId: 'vid', accountId: 42, viewerToken: 'tok')),
          throwsA(isA<WolvyError>()
              .having((e) => e.code, 'code', WolvyErrorCode.failed)
              .having((e) => e.reason, 'reason', 'download_service_missing')));
    });

    test('native events arrive typed on the stream', () async {
      final got = <WolvyDownloadEvent>[];
      final sub = downloads.events.listen(got.add);
      await Future<void>.delayed(Duration.zero);
      expect(calls.single.method, 'listen'); // the native side starts sending events
      await fromNative('event', {'name': 'downloadProgress', 'data': {'download': {...downloaded, 'state': 'downloading', 'percent': 29.6}}});
      await fromNative('event', {'name': 'downloadState', 'data': {'download': downloaded}});
      await fromNative('event', {
        'name': 'downloadFailed',
        'data': {
          'download': {...downloaded, 'state': 'failed'},
          'error': {'code': 'network_error', 'message': 'Too many devices.', 'reason': 'device_limit'},
        },
      });
      await fromNative('event', {'name': 'downloadRemoved', 'data': {'videoId': 'vid'}});
      await fromNative('event', {'name': 'something new', 'data': {}});
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(got.map((e) => e.name), ['downloadProgress', 'downloadState', 'downloadFailed', 'downloadRemoved']);
      expect((got[0] as WolvyDownloadProgressEvent).download.percent, 29.6);
      expect((got[2] as WolvyDownloadFailedEvent).error.reason, 'device_limit');
      expect((got[3] as WolvyDownloadRemovedEvent).videoId, 'vid');
    });

    test('renewal tokens: the video\'s own provider first, then tokenProvider', () async {
      final seen = <String>[];
      expect(await fromNative('fetchViewerToken', {'videoId': 'nobody', 'accountId': 42}), isNull);
      downloads.tokenProvider = (v) async {
        seen.add('global ${v.videoId} ${v.accountId} ${v.viewerToken}');
        return 'from-global';
      };
      expect(calls.last.method, 'setTokenProvider');
      expect(calls.last.arguments, {'enabled': true});
      expect(await fromNative('fetchViewerToken', {'videoId': 'stored', 'accountId': 42}), 'from-global');
      await downloads.download(WolvyVideo(videoId: 'own', accountId: 42, viewerToken: 't', tokenProvider: (v) async {
        seen.add('own ${v.videoId} ${v.accountId} ${v.viewerToken}');
        return 'from-own';
      }));
      expect(await fromNative('fetchViewerToken', {'videoId': 'own', 'accountId': 42}), 'from-own');
      // The providers get a placeholder, never a token: the kept one stays on the native side.
      expect(seen, ['global stored 42 -', 'own own 42 -']);
      // The native side keeps asking while a video has its own provider.
      downloads.tokenProvider = null;
      expect(calls.last.arguments, {'enabled': true});
      expect(await fromNative('fetchViewerToken', {'videoId': 'stored', 'accountId': 42}), isNull);
      await downloads.remove('own');
      expect(calls.map((c) => c.method).skip(calls.length - 2), ['setTokenProvider', 'remove']);
      expect(calls[calls.length - 2].arguments, {'enabled': false});
    });

    test('a video\'s own provider stays in Dart; the native side asks while there is any', () async {
      Map<dynamic, dynamic> args(String method) => calls.lastWhere((c) => c.method == method).arguments as Map;
      await downloads.download(WolvyVideo(videoId: 'a', accountId: 42, viewerToken: 't', tokenProvider: (_) async => 'from-a'));
      expect(args('download')['hasTokenProvider'], true);
      // Another video without its own: the native side still asks, and Dart answers for 'a' only.
      await downloads.download(WolvyVideo(videoId: 'b', accountId: 42, viewerToken: 't'));
      expect(args('download')['hasTokenProvider'], true);
      expect(await fromNative('fetchViewerToken', {'videoId': 'a', 'accountId': 42}), 'from-a');
      expect(await fromNative('fetchViewerToken', {'videoId': 'b', 'accountId': 42}), isNull);
      // 'a' again without its own provider: none is left.
      await downloads.download(WolvyVideo(videoId: 'a', accountId: 42, viewerToken: 't'));
      expect(args('download')['hasTokenProvider'], false);
      expect(calls.where((c) => c.method == 'setTokenProvider'), isEmpty);
      await downloads.remove('a');
      expect(calls.where((c) => c.method == 'setTokenProvider'), isEmpty); // nothing changed
    });

    test('remove and removeAll forget the videos\' own providers', () async {
      final seen = <String>[];
      downloads.tokenProvider = (v) async {
        seen.add('global ${v.videoId}');
        return 'from-global';
      };
      for (final id in ['a', 'b', 'c']) {
        await downloads.download(WolvyVideo(videoId: id, accountId: 42, viewerToken: 'secret', tokenProvider: (v) async {
          seen.add('own ${v.videoId}');
          return 'from-$id';
        }));
      }
      expect(await fromNative('fetchViewerToken', {'videoId': 'a', 'accountId': 42}), 'from-a');
      await downloads.remove('a');
      expect(calls.last.method, 'remove');
      expect(await fromNative('fetchViewerToken', {'videoId': 'a', 'accountId': 42}), 'from-global');
      // A download again without its own provider drops the earlier one.
      await downloads.download(WolvyVideo(videoId: 'b', accountId: 42, viewerToken: 'secret'));
      expect(await fromNative('fetchViewerToken', {'videoId': 'b', 'accountId': 42}), 'from-global');
      expect(await fromNative('fetchViewerToken', {'videoId': 'c', 'accountId': 42}), 'from-c');
      await downloads.removeAll();
      expect(calls.last.method, 'removeAll');
      expect(await fromNative('fetchViewerToken', {'videoId': 'c', 'accountId': 42}), 'from-global');
      expect(seen, ['own a', 'global a', 'global b', 'own c', 'global c']);
    });
  });

  group('WolvyPlayerController', () {
    late List<MethodCall> calls;
    late List<MethodCall> pluginCalls;
    late Object? Function(MethodCall) answer;

    setUp(() {
      calls = [];
      pluginCalls = [];
      answer = (_) => null;
      messenger.setMockMethodCallHandler(plugin, (call) async {
        pluginCalls.add(call);
        return call.method == 'create' ? 7 : null;
      });
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return answer(call);
      });
    });
    tearDown(() {
      messenger.setMockMethodCallHandler(plugin, null);
      messenger.setMockMethodCallHandler(channel, null);
    });

    test('the controller creates its native player first, without waiting for a view', () async {
      final c = WolvyPlayerController();
      await c.load(WolvyVideo(videoId: 'vid', accountId: 42, viewerToken: 'tok'), autoplay: false);
      expect(pluginCalls.map((e) => e.method), ['create']);
      expect(calls.single.method, 'load');
      expect(calls.single.arguments,
          {'videoId': 'vid', 'accountId': 42, 'viewerToken': 'tok', 'hasTokenProvider': false, 'autoplay': false, 'preferDownload': true});
    });

    test('load plays the downloaded copy unless preferDownload is false', () async {
      final c = WolvyPlayerController();
      await c.load(WolvyVideo(videoId: 'vid', accountId: 42, viewerToken: 'tok'), preferDownload: false);
      expect((calls.single.arguments as Map)['preferDownload'], false);
    });

    test('one native player for the life of the controller (views come and go)', () async {
      final c = WolvyPlayerController();
      expect(await c.playerId, 7);
      expect(await c.playerId, 7);
      await c.play();
      await c.pause();
      expect(pluginCalls.where((e) => e.method == 'create').length, 1);
    });

    test('maps the web API methods and their answers', () async {
      final c = WolvyPlayerController();
      answer = (call) => switch (call.method) {
            'seek' => 12.5,
            'getQualities' => {'available': [1080, 720], 'selected': null, 'playing': 720},
            'getProgress' => {'percent': 33.3, 'seconds': 40, 'duration': 120.0},
            'getCaptions' => {'available': [{'language': 'ar', 'label': 'Arabic'}], 'active': 'ar'},
            'getState' => {'currentTime': 3.0, 'duration': 120.0, 'paused': false, 'muted': true, 'volume': 0.5, 'playbackRate': 1.5, 'attested': true},
            _ => null,
          };
      expect(await c.seek(12.5), 12.5);
      final q = await c.getQualities();
      expect(q.available, [1080, 720]);
      expect(q.selected, isNull);
      expect(q.playing, 720);
      expect((await c.getProgress()).percent, 33.3);
      expect((await c.getCaptions()).available.single.label, 'Arabic');
      final s = await c.getState();
      expect(s.muted, isTrue);
      expect(s.playbackRate, 1.5);
      expect(s.attested, isTrue);
      expect(WolvyState.fromMap({'currentTime': 0}).attested, isFalse); // an older native side sends no attested
      await c.setQuality(null);
      await c.setCaptions('ar');
      await c.setPlaybackRate(1.25);
      expect(calls.map((e) => e.method), containsAllInOrder(['seek', 'getQualities', 'setQuality', 'setCaptions', 'setPlaybackRate']));
      expect(calls.firstWhere((e) => e.method == 'setQuality').arguments, {'height': null});
    });

    test('native errors become WolvyError with the web codes', () async {
      final c = WolvyPlayerController();
      answer = (_) => throw PlatformException(code: 'not_ready', message: 'not yet', details: {'reason': null});
      await expectLater(c.seek(3), throwsA(isA<WolvyError>().having((e) => e.code, 'code', WolvyErrorCode.notReady)));
      answer = (_) => throw PlatformException(code: 'playback_error', message: 'no', details: {'reason': 'app_not_allowed'});
      await expectLater(c.play(), throwsA(isA<WolvyError>().having((e) => e.reason, 'reason', 'app_not_allowed')));
    });

    Future<Object?> fromNative(String method, Object? args) async {
      Object? result;
      await messenger.handlePlatformMessage(channel.name, codec.encodeMethodCall(MethodCall(method, args)), (data) {
        result = data == null ? null : codec.decodeEnvelope(data);
      });
      return result;
    }

    test('native events arrive typed on the stream', () async {
      final c = WolvyPlayerController();
      await c.playerId;
      final got = <WolvyEvent>[];
      c.events.listen(got.add);
      await fromNative('event', {'name': 'progress', 'data': {'percent': 90.0, 'seconds': 108, 'duration': 120.0}});
      await fromNative('event', {'name': 'error', 'data': {'code': 'device_not_supported', 'message': 'needs L1', 'reason': 'hardware_drm_required'}});
      await fromNative('event', {'name': 'qualitychange', 'data': {'available': [480, 360], 'selected': 480, 'playing': 480}});
      await fromNative('event', {'name': 'unknown', 'data': {}});
      await fromNative('event', {'name': 'screencapturechange', 'data': {'captured': true}});
      await fromNative('event', {'name': 'captioncue', 'data': {'text': null}});
      await Future<void>.delayed(Duration.zero);
      expect(got.length, 5);
      expect((got[3] as WolvyScreenCaptureChangeEvent).captured, isTrue);
      expect((got[4] as WolvyCaptionCueEvent).text, isNull);
      expect((got[0] as WolvyProgressEvent).progress.percent, 90.0);
      final err = (got[1] as WolvyErrorEvent).error;
      expect(err.code, WolvyErrorCode.deviceNotSupported);
      expect(err.reason, 'hardware_drm_required');
      expect((got[2] as WolvyQualityChangeEvent).qualities.selected, 480);
    });

    test('the token provider answers the native player', () async {
      final c = WolvyPlayerController();
      final seen = <String>[];
      await c.load(WolvyVideo(videoId: 'vid', accountId: 42, viewerToken: 'old', tokenProvider: (v) async {
        seen.add(v.videoId);
        return 'fresh';
      }));
      expect(calls.single.arguments['hasTokenProvider'], isTrue);
      expect(await fromNative('fetchViewerToken', {'videoId': 'vid'}), 'fresh');
      expect(seen, ['vid']);
    });

    test('a token request for the video before load() switched gets an error, not the new token', () async {
      final c = WolvyPlayerController();
      final seen = <String>[];
      WolvyVideo video(String id) => WolvyVideo(videoId: id, accountId: 42, viewerToken: 'old', tokenProvider: (v) async {
            seen.add(v.videoId);
            return 'token-of-${v.videoId}';
          });
      await c.load(video('first'));
      await c.load(video('second'));
      await expectLater(
        fromNative('fetchViewerToken', {'videoId': 'first'}),
        throwsA(isA<PlatformException>().having((e) => e.message, 'message', 'The video changed.')),
      );
      expect(await fromNative('fetchViewerToken', {'videoId': 'second'}), 'token-of-second');
      expect(seen, ['second']);
    });

    test('a failing token provider reaches the native side as an error', () async {
      final c = WolvyPlayerController();
      await c.load(WolvyVideo(videoId: 'vid', accountId: 42, viewerToken: 'old', tokenProvider: (_) async => throw StateError('server down')));
      await expectLater(fromNative('fetchViewerToken', {'videoId': 'vid'}), throwsA(isA<PlatformException>()));
    });

    test('dispose releases the native player, then every call is destroyed', () async {
      final c = WolvyPlayerController();
      await c.play();
      await c.dispose();
      expect(pluginCalls.last.method, 'dispose');
      expect(pluginCalls.last.arguments, {'playerId': 7});
      await expectLater(c.play(), throwsA(isA<WolvyError>().having((e) => e.code, 'code', WolvyErrorCode.destroyed)));
    });

    test('dispose before any use creates nothing', () async {
      final c = WolvyPlayerController();
      await c.dispose();
      expect(pluginCalls, isEmpty);
    });

    test('dispose while the native player is being created leaves nothing behind', () async {
      const channel8 = MethodChannel('net.wolvy.player/player_8');
      final created = Completer<int>();
      messenger.setMockMethodCallHandler(plugin, (call) async {
        pluginCalls.add(call);
        return call.method == 'create' ? created.future : null;
      });
      final c = WolvyPlayerController();
      final loading = c.load(WolvyVideo(videoId: 'vid', accountId: 42, viewerToken: 'old', tokenProvider: (_) async => 'fresh'));
      final disposing = c.dispose();
      created.complete(8);
      await expectLater(loading, throwsA(isA<WolvyError>().having((e) => e.code, 'code', WolvyErrorCode.destroyed)));
      await disposing;
      expect(pluginCalls.map((e) => e.method), ['create', 'dispose']);
      expect(pluginCalls.last.arguments, {'playerId': 8});
      // No handler is left on the player's channel: a token request gets no reply (a handler
      // would answer with an envelope, even for null).
      final reply = await messenger.handlePlatformMessage(
          channel8.name, codec.encodeMethodCall(const MethodCall('fetchViewerToken', {'videoId': 'vid'})), null);
      expect(reply, isNull);
    });

    test('only the isolate\'s first player asks the plugin to release older ones (hot restart)', () async {
      await WolvyPlayerController().playerId;
      await WolvyPlayerController().playerId;
      final resets = pluginCalls.map((c) => (c.arguments as Map)['reset']).toList();
      expect(resets, everyElement(isA<bool>()));
      expect(resets.last, isFalse);
    });

    testWidgets('a change of showControls goes to the native view on screen', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final platformViews = <MethodCall>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, (call) async {
        platformViews.add(call);
        return null;
      });
      try {
        final c = WolvyPlayerController();
        Widget view(bool show) =>
            Directionality(textDirection: TextDirection.ltr, child: WolvyPlayerView(controller: c, showControls: show));
        await tester.pumpWidget(view(true));
        await tester.pumpAndSettle();
        final create = platformViews.singleWhere((e) => e.method == 'create');
        final viewId = (create.arguments as Map)['id'];
        expect((create.arguments as Map)['viewType'], WolvyPlayerView.viewType);

        await tester.pumpWidget(view(false));
        await tester.pumpAndSettle();
        final sent = pluginCalls.where((e) => e.method == 'setShowControls').map((e) => e.arguments).toList();
        // Once when the view exists (the value may have changed meanwhile), then the change.
        expect(sent, [
          {'viewId': viewId, 'showControls': true},
          {'viewId': viewId, 'showControls': false},
        ]);
        // The native view stays: only its controls change.
        expect(platformViews.where((e) => e.method == 'create').length, 1);
        await tester.pumpWidget(const SizedBox());
      } finally {
        messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
        debugDefaultTargetPlatformOverride = null;
      }
    });

    test('the player colour is a positive 0xAARRGGBB on Android and iOS', () {
      expect(WolvyVideoInfo.fromMap({'playerColor': 0xFF1E88E5 - (1 << 32)}).playerColor, 0xFF1E88E5);
      expect(WolvyVideoInfo.fromMap({'playerColor': 0xFF1E88E5}).playerColor, 0xFF1E88E5);
      expect(WolvyVideoInfo.fromMap({}).playerColor, isNull);
    });
  });

  test('the codes match the web Player API', () {
    expect(WolvyErrorCode.values.map((e) => e.value), [
      'network_error', 'playback_error', 'device_not_supported', 'not_ready', 'invalid_argument', 'destroyed', 'failed',
    ]);
    expect(jsonEncode(wolvyPlaybackRates), '[0.5,0.75,1.0,1.25,1.5,2.0]');
  });
}
