import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_auth_service.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_models.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_playback_controller.dart';
import 'package:media_kit_video/media_kit_video.dart';

class _FakePlayerBackend implements JellyfinPlayerBackend {
  final _pos = StreamController<Duration>.broadcast();
  final _dur = StreamController<Duration>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  final _buffering = StreamController<bool>.broadcast();
  final _completed = StreamController<bool>.broadcast();
  final _error = StreamController<String>.broadcast();

  final List<String> openedUrls = [];
  final List<Map<String, String>?> openedHeaders = [];
  final List<String> externalSubs = [];
  int clearSubCalls = 0;
  int stopCalls = 0;
  bool disposed = false;

  void emitPosition(Duration p) => _pos.add(p);
  void emitDuration(Duration d) => _dur.add(d);
  void emitCompleted() => _completed.add(true);
  void emitError(String err) => _error.add(err);

  @override
  VideoController? get videoController => null;
  @override
  Stream<Duration> get positionStream => _pos.stream;
  @override
  Stream<Duration> get durationStream => _dur.stream;
  @override
  Stream<bool> get playingStream => _playing.stream;
  @override
  Stream<bool> get bufferingStream => _buffering.stream;
  @override
  Stream<bool> get completedStream => _completed.stream;
  @override
  Stream<String> get errorStream => _error.stream;

  @override
  Future<void> openMedia(
    String url, {
    Map<String, String>? httpHeaders,
    Duration? start,
  }) async {
    openedUrls.add(url);
    openedHeaders.add(httpHeaders);
  }

  @override
  Future<void> play() async => _playing.add(true);
  @override
  Future<void> pause() async => _playing.add(false);
  @override
  Future<void> seek(Duration position) async => _pos.add(position);
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> setRate(double rate) async {}

  @override
  Future<void> setExternalSubtitle(
    String url, {
    String? title,
    String? language,
  }) async {
    externalSubs.add(url);
  }

  @override
  Future<void> clearSubtitle() async {
    clearSubCalls++;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    await _pos.close();
    await _dur.close();
    await _playing.close();
    await _buffering.close();
    await _completed.close();
    await _error.close();
  }
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('jf_player_ctrl_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('handles HLS DeviceProfile, external vs burn-in subtitles, audio switch cleanup, and parts queue', () async {
    final playbackInfoBodies = <Map<String, dynamic>>[];
    final stoppedSessions = <String>[];
    final killedEncodings = <String>[];
    var sessionCounter = 0;

    final mock = MockClient((req) async {
      final path = req.url.path;
      if (path == '/System/Info/Public') {
        return http.Response(
          jsonEncode({'Id': 's1', 'ServerName': 'NAS', 'Version': '10.10.3'}),
          200,
        );
      }
      if (path == '/QuickConnect/Enabled') return http.Response('false', 200);
      if (path == '/Users/AuthenticateByName') {
        return http.Response(
          jsonEncode({
            'AccessToken': 'tok',
            'ServerId': 's1',
            'User': {'Id': 'u1', 'Name': 'reine'},
          }),
          200,
        );
      }
      if (path.endsWith('/PlaybackInfo')) {
        sessionCounter++;
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        playbackInfoBodies.add(body);
        final itemId = path.split('/')[2];
        final sid = 'ps-$sessionCounter';
        return http.Response(
          jsonEncode({
            'PlaySessionId': sid,
            'MediaSources': [
              {
                'Id': 'src-$itemId',
                'Name': 'Main',
                'RunTimeTicks': 600 * jellyfinTicksPerSecond,
                'SupportsTranscoding': true,
                'TranscodingUrl':
                    '/Videos/$itemId/master.m3u8?PlaySessionId=$sid',
                'DefaultAudioStreamIndex': 1,
                'MediaStreams': [
                  {
                    'Index': 0,
                    'Type': 'Video',
                    'Codec': 'hevc',
                    'Width': 1920,
                    'Height': 1080,
                  },
                  {
                    'Index': 1,
                    'Type': 'Audio',
                    'Codec': 'aac',
                    'Language': 'jpn',
                  },
                  {
                    'Index': 2,
                    'Type': 'Audio',
                    'Codec': 'aac',
                    'Language': 'eng',
                  },
                  {
                    'Index': 3,
                    'Type': 'Subtitle',
                    'Codec': 'subrip',
                    'Language': 'chi',
                  },
                  {
                    'Index': 4,
                    'Type': 'Subtitle',
                    'Codec': 'pgssub',
                    'Language': 'eng',
                  },
                ],
              },
            ],
          }),
          200,
        );
      }
      if (path == '/Sessions/Playing' || path == '/Sessions/Playing/Progress') {
        return http.Response('', 204);
      }
      if (path == '/Sessions/Playing/Stopped') {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        stoppedSessions.add(body['PlaySessionId'].toString());
        return http.Response('', 204);
      }
      if (path == '/Videos/ActiveEncodings') {
        killedEncodings.add(req.url.queryParameters['playSessionId'] ?? '');
        return http.Response('', 204);
      }
      return http.Response('Not found', 404);
    });

    final auth = JellyfinAuthService(
      httpClient: mock,
      storageDirProvider: () async => tempDir,
    );
    await auth.init();
    final probe = await auth.probeServer('http://localhost:8096');
    await auth.loginWithPassword(
      probe: probe,
      username: 'reine',
      password: 'pw',
    );

    final backend = _FakePlayerBackend();
    const part1 = JellyfinItem(
      id: 'item-p1',
      name: 'Movie Part 1',
      type: 'Movie',
    );
    const part2 = JellyfinItem(
      id: 'item-p2',
      name: 'Movie Part 2',
      type: 'Movie',
    );

    final controller = JellyfinPlaybackController(
      auth: auth,
      initialItem: part1,
      partQueue: const [part1, part2],
      backend: backend,
    );

    await controller.start();
    expect(playbackInfoBodies.length, 1);
    expect(playbackInfoBodies.first['EnableDirectPlay'], isFalse);
    expect(backend.openedUrls.single, contains('PlaySessionId=ps-1'));
    expect(backend.openedHeaders.single, {'X-Emby-Token': 'tok'});

    // Text subtitle attaches immediately with zero extra PlaybackInfo reconnect!
    await controller.selectSubtitleStream(3);
    expect(playbackInfoBodies.length, 1);
    expect(
      backend.externalSubs.single,
      'http://localhost:8096/Videos/item-p1/src-item-p1/Subtitles/3/Stream.vtt',
    );

    // Bitmap subtitle stops prior encoding & reconnects with burn-in index 4.
    backend.emitPosition(const Duration(seconds: 42));
    await controller.selectSubtitleStream(4);
    expect(playbackInfoBodies.length, 2);
    expect(playbackInfoBodies.last['SubtitleStreamIndex'], 4);
    expect(
      playbackInfoBodies.last['StartTimeTicks'],
      42 * jellyfinTicksPerSecond,
    );
    expect(stoppedSessions, contains('ps-1'));
    expect(killedEncodings, contains('ps-1'));

    // Switching audio releases ps-2 and opens ps-3 with AudioStreamIndex 2.
    await controller.selectAudioStream(2);
    expect(playbackInfoBodies.length, 3);
    expect(playbackInfoBodies.last['AudioStreamIndex'], 2);
    expect(killedEncodings, contains('ps-2'));

    // Part 1 completes -> automatically starts Part 2.
    backend.emitCompleted();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(controller.currentItem.id, 'item-p2');
    expect(killedEncodings, contains('ps-3'));

    await controller.stopAndCleanup();
    expect(killedEncodings, contains('ps-4'));
    controller.dispose();
  });

  test('sanitizePlaybackError strips query strings and token values', () {
    const raw =
        'Failed to open https://nas.example:8097/videos/abc/master.m3u8?DeviceId=d1&ApiKey=secret123&PlaySessionId=p1.\n[ffmpeg] tls handshake failed Token=abc X-Emby-Token: xyz';
    final sanitized = sanitizePlaybackError(raw);
    expect(sanitized, isNot(contains('secret123')));
    expect(sanitized, isNot(contains('DeviceId=')));
    expect(sanitized, isNot(contains('abc\n')));
    expect(sanitized, isNot(contains(': xyz')));
    expect(
      sanitized,
      contains('https://nas.example:8097/videos/abc/master.m3u8'),
    );
    expect(sanitized, contains('[ffmpeg] tls handshake failed'));
    expect(sanitized, contains('Token=[REDACTED]'));
    expect(sanitized, contains('X-Emby-Token=[REDACTED]'));
  });

  test('ServerTranscodePlaybackStrategy declares h264 CodecProfiles up to level 5.1', () {
    final profile = const ServerTranscodePlaybackStrategy().buildDeviceProfile(
      maxStreamingBitrate: 20000000,
    );
    final codecs = profile['CodecProfiles'] as List<dynamic>;
    expect(codecs, hasLength(1));
    final h264 = codecs.first as Map<String, dynamic>;
    expect(h264['Codec'], 'h264');
    final conditions = h264['Conditions'] as List<dynamic>;
    final levelCond = conditions.cast<Map<String, dynamic>>().firstWhere(
      (c) => c['Property'] == 'VideoLevel',
    );
    expect(levelCond['Value'], '51');
  });

  test('controller sanitizes backend errorStream messages before storing engineError', () async {
    final mock = MockClient((req) async {
      final path = req.url.path;
      if (path == '/System/Info/Public') {
        return http.Response(
          jsonEncode({'Id': 's1', 'ServerName': 'NAS', 'Version': '10.10.3'}),
          200,
        );
      }
      if (path == '/QuickConnect/Enabled') return http.Response('false', 200);
      if (path == '/Users/AuthenticateByName') {
        return http.Response(
          jsonEncode({
            'AccessToken': 'tok',
            'ServerId': 's1',
            'User': {'Id': 'u1', 'Name': 'reine'},
          }),
          200,
        );
      }
      return http.Response('Not found', 404);
    });

    final auth = JellyfinAuthService(
      httpClient: mock,
      storageDirProvider: () async => tempDir,
    );
    await auth.init();
    final probe = await auth.probeServer('http://localhost:8096');
    await auth.loginWithPassword(
      probe: probe,
      username: 'reine',
      password: 'pw',
    );

    final backend = _FakePlayerBackend();
    const item = JellyfinItem(id: 'm1', name: 'Test', type: 'Movie');
    final controller = JellyfinPlaybackController(
      auth: auth,
      initialItem: item,
      backend: backend,
    );

    backend.emitError(
      'Failed to open https://nas.example:8097/videos/m1/master.m3u8?ApiKey=topsecret.\n[ffmpeg] connection refused',
    );
    await Future<void>.delayed(Duration.zero);

    expect(controller.engineError, isNotNull);
    expect(controller.engineError, isNot(contains('topsecret')));
    expect(controller.engineError, contains('[ffmpeg] connection refused'));
    controller.dispose();
  });

  test(
    'routes https playback and external text subtitles through loopback proxy',
    () async {
      final mock = MockClient((req) async {
        final path = req.url.path;
        if (path == '/System/Info/Public') {
          return http.Response(
            jsonEncode({'Id': 's1', 'ServerName': 'NAS', 'Version': '10.10.3'}),
            200,
          );
        }
        if (path == '/QuickConnect/Enabled') return http.Response('false', 200);
        if (path == '/Users/AuthenticateByName') {
          return http.Response(
            jsonEncode({
              'AccessToken': 'tok',
              'ServerId': 's1',
              'User': {'Id': 'u1', 'Name': 'reine'},
            }),
            200,
          );
        }
        if (path.endsWith('/PlaybackInfo')) {
          return http.Response(
            jsonEncode({
              'PlaySessionId': 'ps-https',
              'MediaSources': [
                {
                  'Id': 'src-m1',
                  'Name': 'Main',
                  'RunTimeTicks': 600 * jellyfinTicksPerSecond,
                  'SupportsTranscoding': true,
                  'TranscodingUrl':
                      '/Videos/m1/master.m3u8?PlaySessionId=ps-https',
                  'MediaStreams': [
                    {
                      'Index': 3,
                      'Type': 'Subtitle',
                      'Codec': 'subrip',
                      'Language': 'chi',
                    },
                  ],
                },
              ],
            }),
            200,
          );
        }
        if (path == '/Sessions/Playing' ||
            path == '/Sessions/Playing/Progress' ||
            path == '/Sessions/Playing/Stopped' ||
            path == '/Videos/ActiveEncodings') {
          return http.Response('', 204);
        }
        return http.Response('Not found', 404);
      });

      final auth = JellyfinAuthService(
        httpClient: mock,
        storageDirProvider: () async => tempDir,
      );
      await auth.init();
      final probe = await auth.probeServer('https://nas.example:8097');
      await auth.loginWithPassword(
        probe: probe,
        username: 'reine',
        password: 'pw',
      );

      final backend = _FakePlayerBackend();
      const item = JellyfinItem(id: 'm1', name: 'Test HTTPS', type: 'Movie');
      final controller = JellyfinPlaybackController(
        auth: auth,
        initialItem: item,
        backend: backend,
      );

      await controller.start();
      expect(controller.hasActiveHttpsProxy, isTrue);
      expect(backend.openedUrls.single, startsWith('http://127.0.0.1:'));
      expect(
        backend.openedUrls.single,
        contains('/Videos/m1/master.m3u8?PlaySessionId=ps-https'),
      );
      expect(backend.openedHeaders.single, isNull);

      await controller.selectSubtitleStream(3);
      expect(backend.externalSubs.single, startsWith('http://127.0.0.1:'));
      expect(
        backend.externalSubs.single,
        contains('/Videos/m1/src-m1/Subtitles/3/Stream.vtt'),
      );

      controller.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(controller.hasActiveHttpsProxy, isFalse);
    },
  );

  test('positionStream throttles positionNotifier without triggering full controller notifications', () async {
    final auth = JellyfinAuthService(storageDirProvider: () async => tempDir);
    await auth.init();

    final backend = _FakePlayerBackend();
    const item = JellyfinItem(
      id: 'm1',
      name: 'Timing Test',
      type: 'Movie',
      runTimeTicks: 600 * jellyfinTicksPerSecond,
    );
    final controller = JellyfinPlaybackController(
      auth: auth,
      initialItem: item,
      backend: backend,
    );

    var controllerNotifications = 0;
    controller.addListener(() => controllerNotifications++);

    var notifierUpdates = 0;
    controller.positionNotifier.addListener(() => notifierUpdates++);

    backend.emitPosition(const Duration(seconds: 1));
    backend.emitPosition(const Duration(milliseconds: 1050));
    backend.emitPosition(const Duration(milliseconds: 1100));
    await Future<void>.delayed(Duration.zero);

    expect(controllerNotifications, 0);
    expect(controller.position, const Duration(milliseconds: 1100));
    expect(notifierUpdates, 1);

    await controller.seek(const Duration(seconds: 10));
    expect(controllerNotifications, 0);
    expect(controller.positionNotifier.value, const Duration(seconds: 10));
    expect(notifierUpdates, 2);

    controller.dispose();
  });
}
