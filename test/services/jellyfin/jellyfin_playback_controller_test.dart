import 'dart:async';
import 'dart:convert';

import 'package:file/file.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_auth_service.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_models.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_playback_controller.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../helpers/fs.dart';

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
  final List<bool> hwdecCalls = [];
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
  Future<void> setHardwareDecoding(bool enabled) async {
    hwdecCalls.add(enabled);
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
  late FileSystem fs;
  late Directory tempDir;

  setUp(() {
    fs = newMemoryFs();
    tempDir = fs.directory('/jf_player_ctrl')..createSync(recursive: true);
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
      fileSystem: fs,
      storageDirProvider: () async => tempDir,
    );
    addTearDown(auth.dispose);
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
    final part2Started = Completer<void>();
    void onPartChange() {
      if (controller.currentItem.id == 'item-p2' &&
          controller.playSessionId == 'ps-4' &&
          !part2Started.isCompleted) {
        part2Started.complete();
      }
    }

    controller.addListener(onPartChange);
    backend.emitCompleted();
    await part2Started.future.timeout(const Duration(seconds: 2));
    controller.removeListener(onPartChange);
    expect(controller.currentItem.id, 'item-p2');
    expect(killedEncodings, contains('ps-3'));

    await controller.stopAndCleanup();
    expect(killedEncodings, contains('ps-4'));
    controller.dispose();
  });

  test('sanitizePlaybackError strips query strings and token values (including quoted tokens)', () {
    const raw =
        'Failed to open https://nas.example:8097/videos/abc/master.m3u8?DeviceId=d1&ApiKey=secret123&PlaySessionId=p1.\n[ffmpeg] tls handshake failed Token="abc-quoted" X-Emby-Token: xyz';
    final sanitized = sanitizePlaybackError(raw);
    expect(sanitized, isNot(contains('secret123')));
    expect(sanitized, isNot(contains('DeviceId=')));
    expect(sanitized, isNot(contains('abc-quoted')));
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
      fileSystem: fs,
      storageDirProvider: () async => tempDir,
    );
    addTearDown(auth.dispose);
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
      expect(controller.hasActiveHttpsProxy, isFalse);
    },
  );

  test('positionStream throttles positionNotifier without triggering full controller notifications', () async {
    final auth = JellyfinAuthService(
      fileSystem: fs,
      storageDirProvider: () async => tempDir,
    );
    addTearDown(auth.dispose);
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
      fileSystem: fs,
      storageDirProvider: () async => tempDir,
    );
    addTearDown(auth.dispose);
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
    expect(controller.decodeMode, JellyfinDecodeMode.auto);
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
      fileSystem: fs,
      storageDirProvider: () async => tempDir,
    );
    addTearDown(auth.dispose);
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

    // Case B: Under Auto, Direct Play HW error falls back to Direct Play SW,
    // and a subsequent SW error falls back to HLS transcode.
    playbackInfoBodies.clear();
    allowDirectPlayFromServer = true;
    final backendB = _FakePlayerBackend();
    final controllerB = JellyfinPlaybackController(
      auth: auth,
      initialItem: item,
      backend: backendB,
    );
    await controllerB.start();
    expect(controllerB.decodeMode, JellyfinDecodeMode.auto);
    expect(controllerB.isDirectPlaying, isTrue);
    expect(controllerB.didFallbackToSoftware, isFalse);
    expect(backendB.hwdecCalls, [true]);
    expect(playbackInfoBodies, hasLength(1));

    final swFallbackReady = Completer<void>();
    void onSwFallbackChange() {
      if (controllerB.isDirectPlaying &&
          controllerB.didFallbackToSoftware &&
          backendB.openedUrls.length >= 2 &&
          !swFallbackReady.isCompleted) {
        swFallbackReady.complete();
      }
    }

    controllerB.addListener(onSwFallbackChange);
    backendB.emitError('Hardware decoder failed');
    await swFallbackReady.future.timeout(const Duration(seconds: 2));
    controllerB.removeListener(onSwFallbackChange);
    expect(controllerB.isDirectPlaying, isTrue);
    expect(controllerB.didFallbackToSoftware, isTrue);
    expect(controllerB.didFallbackToTranscode, isFalse);
    expect(controllerB.engineError, isNull);
    expect(backendB.hwdecCalls, [true, false]);
    expect(playbackInfoBodies, hasLength(2));
    expect(playbackInfoBodies[1]['EnableDirectPlay'], isTrue);
    expect(auth.playbackPrefs.decodeMode, JellyfinDecodeMode.auto);

    final hlsFallbackReady = Completer<void>();
    void onHlsFallbackChange() {
      if (!controllerB.isDirectPlaying &&
          controllerB.didFallbackToTranscode &&
          backendB.openedUrls.length >= 3 &&
          !hlsFallbackReady.isCompleted) {
        hlsFallbackReady.complete();
      }
    }

    controllerB.addListener(onHlsFallbackChange);
    backendB.emitError('Software decoder failed');
    await hlsFallbackReady.future.timeout(const Duration(seconds: 2));
    controllerB.removeListener(onHlsFallbackChange);
    expect(playbackInfoBodies, hasLength(3));
    expect(playbackInfoBodies[2]['EnableDirectPlay'], isFalse);
    expect(controllerB.isDirectPlaying, isFalse);
    expect(controllerB.didFallbackToTranscode, isTrue);
    expect(controllerB.engineError, isNull);
    expect(backendB.hwdecCalls, [true, false, true]);
    expect(backendB.openedUrls.last, contains('/Videos/m1/master.m3u8'));
    expect(auth.playbackPrefs.decodeMode, JellyfinDecodeMode.auto);

    // Another error during transcode surfaces normally without infinite loop.
    backendB.emitError('Fatal transcode error');
    await Future<void>.delayed(Duration.zero);
    expect(playbackInfoBodies, hasLength(3));
    expect(controllerB.engineError, 'Fatal transcode error');
    controllerB.dispose();
  });

  test('ignores stale _openPlayback response, survives dispose mid-load, and keeps bitmap subtitle on Direct Play fallback', () async {
    final firstPlaybackStarted = Completer<void>();
    final firstPlaybackRelease = Completer<void>();
    var callCount = 0;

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
        callCount++;
        final idx = callCount;
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        final itemId = path.split('/')[2];
        if (idx == 1) {
          if (!firstPlaybackStarted.isCompleted) {
            firstPlaybackStarted.complete();
          }
          await firstPlaybackRelease.future;
        }
        return http.Response(
          jsonEncode({
            'PlaySessionId': 'ps-$idx',
            'MediaSources': [
              {
                'Id': 'src-$itemId',
                'Name': 'Main',
                'Container': 'mkv',
                'RunTimeTicks': 600 * jellyfinTicksPerSecond,
                'SupportsDirectPlay': itemId == 'm-direct-only'
                    ? false
                    : body['EnableDirectPlay'] == true,
                'SupportsTranscoding': true,
                'TranscodingUrl':
                    '/Videos/$itemId/master.m3u8?PlaySessionId=$idx',
                'MediaStreams': [
                  {'Index': 0, 'Type': 'Video', 'Codec': 'hevc'},
                  {'Index': 1, 'Type': 'Audio', 'Codec': 'aac'},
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
      return http.Response('', 204);
    });

    final auth = JellyfinAuthService(
      httpClient: mock,
      fileSystem: fs,
      storageDirProvider: () async => tempDir,
    );
    addTearDown(auth.dispose);
    await auth.init();
    final probe = await auth.probeServer('http://localhost:8096');
    await auth.loginWithPassword(
      probe: probe,
      username: 'reine',
      password: 'pw',
    );

    // 1. Overlapping selectPart invalidates earlier in-flight open.
    const p1 = JellyfinItem(id: 'm1', name: 'P1', type: 'Movie');
    const p2 = JellyfinItem(id: 'm2', name: 'P2', type: 'Movie');
    final backend1 = _FakePlayerBackend();
    final ctrl1 = JellyfinPlaybackController(
      auth: auth,
      initialItem: p1,
      partQueue: const [p1, p2],
      backend: backend1,
    );
    final staleStart = ctrl1.start();
    await firstPlaybackStarted.future;
    await ctrl1.selectPart(1);
    expect(ctrl1.currentItem.id, 'm2');
    firstPlaybackRelease.complete();
    await staleStart;
    expect(ctrl1.currentItem.id, 'm2');
    expect(backend1.openedUrls.single, contains('/Videos/m2/'));

    // Disposing mid-flight must not throw notifyListeners() after dispose.
    ctrl1.dispose();

    // 2. Switching to Direct Play with bitmap subtitle active falls back with burn-in.
    const mRejected = JellyfinItem(
      id: 'm-direct-only',
      name: 'Bitmap',
      type: 'Movie',
    );
    final backend2 = _FakePlayerBackend();
    final ctrl2 = JellyfinPlaybackController(
      auth: auth,
      initialItem: mRejected,
      backend: backend2,
      strategy: const ServerTranscodePlaybackStrategy(),
    );
    await ctrl2.start();
    await ctrl2.selectSubtitleStream(4);
    expect(ctrl2.activeBurnInSubtitleIndex, 4);

    await ctrl2.selectDirectPlay();
    expect(ctrl2.isDirectPlaying, isFalse);
    expect(ctrl2.didFallbackToTranscode, isTrue);
    expect(ctrl2.activeBurnInSubtitleIndex, 4);
    ctrl2.dispose();

    // Mutators invoked after dispose must cleanly no-op without throwing.
    await ctrl2.seek(const Duration(seconds: 5));
    await ctrl2.setVolume(50);
    await ctrl2.setPlaybackSpeed(1.5);
    await ctrl2.selectAudioStream(1);
    await ctrl2.selectSubtitleStream(null);
    ctrl2.cancelNextCountdown();
    await ctrl2.playNextNow();

    // 3. Turning subtitle Off cancels an in-flight bitmap burn-in _openPlayback.
    final burnInStarted = Completer<void>();
    final burnInRelease = Completer<void>();
    var burnInMockCalls = 0;
    final burnInMock = MockClient((req) async {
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
        burnInMockCalls++;
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        if (body['SubtitleStreamIndex'] == 4) {
          if (!burnInStarted.isCompleted) burnInStarted.complete();
          await burnInRelease.future;
        }
        return http.Response(
          jsonEncode({
            'PlaySessionId': 'ps-burn-$burnInMockCalls',
            'MediaSources': [
              {
                'Id': 'src-1',
                'Name': 'Main',
                'Container': 'mkv',
                'RunTimeTicks': 600 * jellyfinTicksPerSecond,
                'SupportsDirectPlay': false,
                'SupportsTranscoding': true,
                'TranscodingUrl':
                    '/Videos/m1/master.m3u8?PlaySessionId=ps-burn-$burnInMockCalls',
                'MediaStreams': [
                  {'Index': 0, 'Type': 'Video', 'Codec': 'hevc'},
                  {'Index': 1, 'Type': 'Audio', 'Codec': 'aac'},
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
      return http.Response('', 204);
    });
    final authBurn = JellyfinAuthService(
      httpClient: burnInMock,
      fileSystem: fs,
      storageDirProvider: () async => tempDir,
    );
    addTearDown(authBurn.dispose);
    await authBurn.init();
    final burnProbe = await authBurn.probeServer('http://localhost:8096');
    await authBurn.loginWithPassword(
      probe: burnProbe,
      username: 'reine',
      password: 'pw',
    );

    final backend3 = _FakePlayerBackend();
    final ctrl3 = JellyfinPlaybackController(
      auth: authBurn,
      initialItem: const JellyfinItem(
        id: 'm1',
        name: 'Burn Cancel',
        type: 'Movie',
      ),
      backend: backend3,
      strategy: const ServerTranscodePlaybackStrategy(),
    );
    addTearDown(ctrl3.dispose);
    await ctrl3.start();
    expect(backend3.openedUrls, hasLength(1));

    final burnFuture = ctrl3.selectSubtitleStream(4);
    await burnInStarted.future;
    await ctrl3.selectSubtitleStream(null);
    burnInRelease.complete();
    await burnFuture;
    expect(ctrl3.selectedSubtitleStreamIndex, isNull);
    expect(ctrl3.isLoading, isFalse);
    expect(backend3.openedUrls, hasLength(1));

    // 4. retry() preserves explicit startPositionTicks=0 and retries failed Part 2 cleanly.
    var failPart2 = true;
    final retryRequests = <Map<String, dynamic>>[];
    final retryMock = MockClient((req) async {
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
        final itemId = path.split('/')[2];
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        retryRequests.add({'itemId': itemId, ...body});
        if (itemId == 'p2' && failPart2) {
          return http.Response('Server Error', 500);
        }
        return http.Response(
          jsonEncode({
            'PlaySessionId': 'ps-$itemId',
            'MediaSources': [
              {
                'Id': 'src-$itemId',
                'Name': 'Main',
                'Container': 'mkv',
                'RunTimeTicks': 600 * jellyfinTicksPerSecond,
                'SupportsDirectPlay': true,
                'SupportsTranscoding': true,
              },
            ],
          }),
          200,
        );
      }
      return http.Response('', 204);
    });
    final authRetry = JellyfinAuthService(
      httpClient: retryMock,
      fileSystem: fs,
      storageDirProvider: () async => tempDir,
    );
    addTearDown(authRetry.dispose);
    await authRetry.init();
    final retryProbe = await authRetry.probeServer('http://localhost:8096');
    await authRetry.loginWithPassword(
      probe: retryProbe,
      username: 'reine',
      password: 'pw',
    );
    const rp1 = JellyfinItem(
      id: 'p1',
      name: 'Part 1',
      type: 'Movie',
      userData: JellyfinUserData(
        playbackPositionTicks: 900 * jellyfinTicksPerSecond,
      ),
      mediaSources: [JellyfinMediaSource(id: 'src-p1', name: 'P1')],
    );
    const rp2 = JellyfinItem(
      id: 'p2',
      name: 'Part 2',
      type: 'Movie',
      mediaSources: [JellyfinMediaSource(id: 'src-p2', name: 'P2')],
    );
    final retryBackend = _FakePlayerBackend();
    final ctrlRetry = JellyfinPlaybackController(
      auth: authRetry,
      initialItem: rp1,
      partQueue: const [rp1, rp2],
      backend: retryBackend,
    );
    addTearDown(ctrlRetry.dispose);
    await ctrlRetry.start(startPositionTicks: 0);
    await ctrlRetry.selectPart(1);
    expect(ctrlRetry.lastApiError, isNotNull);

    failPart2 = false;
    await ctrlRetry.retry();
    expect(ctrlRetry.lastApiError, isNull);
    expect(retryRequests.last['itemId'], 'p2');
    expect(retryRequests.last['MediaSourceId'], 'src-p2');
    expect(retryRequests.last['StartTimeTicks'], isNull);
  });

  test('persists selected quality mode and bitrate across new auth and player sessions', () async {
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
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode({
            'PlaySessionId': 'ps-persist',
            'MediaSources': [
              {
                'Id': 'src-m1',
                'Name': 'Main',
                'Container': 'mkv',
                'RunTimeTicks': 600 * jellyfinTicksPerSecond,
                'SupportsDirectPlay': body['EnableDirectPlay'] == true,
                'SupportsTranscoding': true,
                'TranscodingUrl':
                    '/Videos/m1/master.m3u8?PlaySessionId=ps-persist',
              },
            ],
          }),
          200,
        );
      }
      return http.Response('', 204);
    });

    final auth1 = JellyfinAuthService(
      httpClient: mock,
      fileSystem: fs,
      storageDirProvider: () async => tempDir,
    );
    await auth1.init();
    final probe = await auth1.probeServer('http://localhost:8096');
    await auth1.loginWithPassword(
      probe: probe,
      username: 'reine',
      password: 'pw',
    );

    const item = JellyfinItem(id: 'm1', name: 'Persist', type: 'Movie');
    final ctrl1 = JellyfinPlaybackController(
      auth: auth1,
      initialItem: item,
      backend: _FakePlayerBackend(),
    );
    await ctrl1.start();
    await ctrl1.selectBitrate(20000000);
    await Future<void>.delayed(Duration.zero);
    expect(auth1.playbackPrefs.decodeMode, JellyfinDecodeMode.serverTranscode);
    expect(auth1.playbackPrefs.maxStreamingBitrate, 20000000);
    ctrl1.dispose();
    auth1.dispose();

    // Reload from disk and verify new controller inherits 20 Mbps Server Transcode.
    final auth2 = JellyfinAuthService(
      httpClient: mock,
      fileSystem: fs,
      storageDirProvider: () async => tempDir,
    );
    await auth2.init();
    expect(auth2.playbackPrefs.decodeMode, JellyfinDecodeMode.serverTranscode);
    expect(auth2.playbackPrefs.maxStreamingBitrate, 20000000);

    final ctrl2 = JellyfinPlaybackController(
      auth: auth2,
      initialItem: item,
      backend: _FakePlayerBackend(),
    );
    await ctrl2.start();
    expect(ctrl2.decodeMode, JellyfinDecodeMode.serverTranscode);
    expect(ctrl2.maxStreamingBitrate, 20000000);
    expect(ctrl2.isDirectPlaying, isFalse);

    await ctrl2.selectDirectPlay();
    await Future<void>.delayed(Duration.zero);
    expect(auth2.playbackPrefs.decodeMode, JellyfinDecodeMode.localHardware);

    await ctrl2.selectAuto();
    await Future<void>.delayed(Duration.zero);
    expect(auth2.playbackPrefs.decodeMode, JellyfinDecodeMode.auto);

    ctrl2.dispose();
    auth2.dispose();
  });
}
