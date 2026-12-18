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
  final _hwdec = StreamController<String?>.broadcast();

  final List<String> openedUrls = [];
  final List<Map<String, String>?> openedHeaders = [];
  final List<String> externalSubs = [];
  final List<int> embeddedAudioTracks = [];
  final List<int> embeddedSubTracks = [];
  int clearSubCalls = 0;
  int stopCalls = 0;
  bool disposed = false;

  void emitPosition(Duration p) => _pos.add(p);
  void emitDuration(Duration d) => _dur.add(d);
  void emitCompleted() => _completed.add(true);
  void emitError(String err) => _error.add(err);
  void emitHwdec(String? hwdec) => _hwdec.add(hwdec);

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
  Stream<String?> get hwdecStream => _hwdec.stream;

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
  Future<void> setEmbeddedAudioTrack(int trackNumber) async {
    embeddedAudioTracks.add(trackNumber);
  }

  @override
  Future<void> setEmbeddedSubtitleTrack(int trackNumber) async {
    embeddedSubTracks.add(trackNumber);
  }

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
    await _hwdec.close();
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
      strategy: const ServerTranscodePlaybackStrategy(),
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
        strategy: const ServerTranscodePlaybackStrategy(),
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

  test('Direct Play uses static stream, instant embedded/external tracks, hwdec stream, and switches to/from transcode bitrate', () async {
    final playbackInfoBodies = <Map<String, dynamic>>[];
    final startPlayMethods = <String>[];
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
        final sid = 'ps-$sessionCounter';
        return http.Response(
          jsonEncode({
            'PlaySessionId': sid,
            'MediaSources': [
              {
                'Id': 'src-m1',
                'Name': 'Main 4K',
                'Container': 'mkv',
                'ETag': 'etag-1',
                'RunTimeTicks': 600 * jellyfinTicksPerSecond,
                'SupportsDirectPlay': body['EnableDirectPlay'] == true,
                'SupportsDirectStream': body['EnableDirectStream'] == true,
                'SupportsTranscoding': true,
                'TranscodingUrl': '/Videos/m1/master.m3u8?PlaySessionId=$sid',
                'DefaultAudioStreamIndex': 1,
                'MediaStreams': [
                  {
                    'Index': 0,
                    'Type': 'Video',
                    'Codec': 'hevc',
                    'Width': 3840,
                    'Height': 2160,
                  },
                  {
                    'Index': 1,
                    'Type': 'Audio',
                    'Codec': 'dts',
                    'Language': 'jpn',
                  },
                  {
                    'Index': 2,
                    'Type': 'Audio',
                    'Codec': 'ac3',
                    'Language': 'eng',
                  },
                  {
                    'Index': 3,
                    'Type': 'Subtitle',
                    'Codec': 'subrip',
                    'Language': 'chi',
                    'IsExternal': false,
                  },
                  {
                    'Index': 4,
                    'Type': 'Subtitle',
                    'Codec': 'pgssub',
                    'Language': 'eng',
                    'IsExternal': false,
                  },
                  {
                    'Index': 5,
                    'Type': 'Subtitle',
                    'Codec': 'srt',
                    'Language': 'jpn',
                    'IsExternal': true,
                  },
                ],
              },
            ],
          }),
          200,
        );
      }
      if (path == '/Sessions/Playing') {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        startPlayMethods.add(body['PlayMethod'].toString());
        return http.Response('', 204);
      }
      if (path == '/Sessions/Playing/Progress' ||
          path == '/Sessions/Playing/Stopped') {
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
    final probe = await auth.probeServer('https://nas.example:8097');
    await auth.loginWithPassword(
      probe: probe,
      username: 'reine',
      password: 'pw',
    );

    final backend = _FakePlayerBackend();
    const item = JellyfinItem(id: 'm1', name: 'Direct 4K', type: 'Movie');
    final controller = JellyfinPlaybackController(
      auth: auth,
      initialItem: item,
      backend: backend,
    );

    await controller.start();
    expect(playbackInfoBodies, hasLength(1));
    expect(playbackInfoBodies.first['EnableDirectPlay'], isTrue);
    expect(playbackInfoBodies.first['EnableDirectStream'], isTrue);
    expect(
      playbackInfoBodies.first['MaxStreamingBitrate'],
      greaterThanOrEqualTo(
        LocalHardwarePlaybackStrategy.directPlayBitrateCeiling,
      ),
    );
    expect(controller.decodeMode, JellyfinDecodeMode.localHardware);
    expect(controller.isDirectPlaying, isTrue);
    expect(startPlayMethods.single, 'DirectPlay');
    expect(controller.hasActiveHttpsProxy, isTrue);
    expect(backend.openedUrls.single, startsWith('http://127.0.0.1:'));
    expect(
      backend.openedUrls.single,
      contains('/Videos/m1/stream?Static=true&MediaSourceId=src-m1'),
    );
    expect(backend.openedUrls.single, contains('Tag=etag-1'));
    expect(backend.embeddedAudioTracks, [1]);

    // Embedded audio and bitmap PGS subtitle switch immediately with zero reconnect.
    await controller.selectAudioStream(2);
    expect(playbackInfoBodies, hasLength(1));
    expect(backend.embeddedAudioTracks, [1, 2]);

    await controller.selectSubtitleStream(4);
    expect(playbackInfoBodies, hasLength(1));
    expect(backend.embeddedSubTracks, [2]);

    // External subtitle sidecar attaches via SubtitleTrack.uri with zero reconnect.
    await controller.selectSubtitleStream(5);
    expect(playbackInfoBodies, hasLength(1));
    expect(
      backend.externalSubs.single,
      contains('/Videos/m1/src-m1/Subtitles/5/Stream.vtt'),
    );

    await controller.selectSubtitleStream(null);
    expect(backend.clearSubCalls, greaterThanOrEqualTo(1));

    backend.emitHwdec('d3d11va');
    await Future<void>.delayed(Duration.zero);
    expect(controller.activeHwdec, 'd3d11va');

    // Select bitmap subtitle again, then switch to 8 Mbps transcoding ->
    // stops DirectPlay (without ActiveEncodings) and initiates burn-in HLS.
    await controller.selectSubtitleStream(4);
    await controller.selectBitrate(8000000);
    expect(killedEncodings, isEmpty);
    expect(controller.isDirectPlaying, isFalse);
    expect(controller.decodeMode, JellyfinDecodeMode.serverTranscode);
    expect(playbackInfoBodies.last['EnableDirectPlay'], isFalse);
    expect(playbackInfoBodies.last['MaxStreamingBitrate'], 8000000);
    expect(playbackInfoBodies.last['SubtitleStreamIndex'], 4);
    expect(startPlayMethods.last, 'Transcode');
    expect(backend.openedUrls.last, contains('/Videos/m1/master.m3u8'));

    // Switch back to Direct Play -> stops active burn-in transcode session (ps-3) cleanly.
    await controller.selectDirectPlay();
    expect(killedEncodings, contains('ps-3'));
    expect(controller.isDirectPlaying, isTrue);
    expect(controller.decodeMode, JellyfinDecodeMode.localHardware);
    expect(playbackInfoBodies.last['EnableDirectPlay'], isTrue);
    expect(backend.openedUrls.last, contains('/Videos/m1/stream?Static=true'));

    await controller.stopAndCleanup();
    expect(killedEncodings, ['ps-3']);
    controller.dispose();
  });

  test('automatically falls back to HLS transcode when server rejects Direct Play or engine errors', () async {
    final playbackInfoBodies = <Map<String, dynamic>>[];
    var allowDirectPlayFromServer = false;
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
        final sid = 'ps-$sessionCounter';
        return http.Response(
          jsonEncode({
            'PlaySessionId': sid,
            'MediaSources': [
              {
                'Id': 'src-m1',
                'Name': 'Main',
                'Container': 'mkv',
                'RunTimeTicks': 600 * jellyfinTicksPerSecond,
                'SupportsDirectPlay':
                    allowDirectPlayFromServer &&
                    body['EnableDirectPlay'] == true,
                'SupportsTranscoding': true,
                'TranscodingUrl': '/Videos/m1/master.m3u8?PlaySessionId=$sid',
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
    final probe = await auth.probeServer('http://localhost:8096');
    await auth.loginWithPassword(
      probe: probe,
      username: 'reine',
      password: 'pw',
    );

    // Case A: Server returns SupportsDirectPlay=false -> immediate HLS fallback.
    final backendA = _FakePlayerBackend();
    const item = JellyfinItem(id: 'm1', name: 'Fallback Test', type: 'Movie');
    final controllerA = JellyfinPlaybackController(
      auth: auth,
      initialItem: item,
      backend: backendA,
    );
    await controllerA.start();
    expect(playbackInfoBodies, hasLength(2));
    expect(playbackInfoBodies[0]['EnableDirectPlay'], isTrue);
    expect(playbackInfoBodies[1]['EnableDirectPlay'], isFalse);
    expect(controllerA.isDirectPlaying, isFalse);
    expect(controllerA.didFallbackToTranscode, isTrue);
    expect(backendA.openedUrls.single, contains('/Videos/m1/master.m3u8'));
    controllerA.dispose();

    // Case B: Direct Play starts, then engine emits error -> automatic HLS fallback.
    playbackInfoBodies.clear();
    allowDirectPlayFromServer = true;
    final backendB = _FakePlayerBackend();
    final controllerB = JellyfinPlaybackController(
      auth: auth,
      initialItem: item,
      backend: backendB,
    );
    await controllerB.start();
    expect(controllerB.isDirectPlaying, isTrue);
    expect(playbackInfoBodies, hasLength(1));

    backendB.emitError('Failed to open decoder');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(playbackInfoBodies, hasLength(2));
    expect(playbackInfoBodies[1]['EnableDirectPlay'], isFalse);
    expect(controllerB.isDirectPlaying, isFalse);
    expect(controllerB.didFallbackToTranscode, isTrue);
    expect(controllerB.engineError, isNull);
    expect(backendB.openedUrls.last, contains('/Videos/m1/master.m3u8'));

    // A second error during transcode surfaces normally without infinite loop.
    backendB.emitError('Fatal transcode error');
    await Future<void>.delayed(Duration.zero);
    expect(playbackInfoBodies, hasLength(2));
    expect(controllerB.engineError, 'Fatal transcode error');
    controllerB.dispose();
  });
}
