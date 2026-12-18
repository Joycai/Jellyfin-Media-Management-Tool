import 'dart:async';
import 'dart:convert';

import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:file/file.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellyfin_media_management_tool/l10n/app_localizations.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_auth_service.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_models.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_playback_controller.dart';
import 'package:jellyfin_media_management_tool/theme/app_theme.dart';
import 'package:jellyfin_media_management_tool/widgets/library/jellyfin_player_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../helpers/fs.dart';

class _WidgetFakeBackend implements JellyfinPlayerBackend {
  final _pos = StreamController<Duration>.broadcast();
  final _dur = StreamController<Duration>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  final _buffering = StreamController<bool>.broadcast();
  final _completed = StreamController<bool>.broadcast();
  final _error = StreamController<String>.broadcast();
  final _hwdec = StreamController<String?>.broadcast();

  void emitPosition(Duration p) => _pos.add(p);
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
  }) async {}
  @override
  Future<void> play() async => _playing.add(true);
  @override
  Future<void> pause() async => _playing.add(false);
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> setRate(double rate) async {}
  @override
  Future<void> setEmbeddedAudioTrack(int trackNumber) async {}
  @override
  Future<void> setEmbeddedSubtitleTrack(int trackNumber) async {}
  @override
  Future<void> setExternalSubtitle(
    String url, {
    String? title,
    String? language,
  }) async {}
  @override
  Future<void> clearSubtitle() async {}
  @override
  Future<void> setHardwareDecoding(bool enabled) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {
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

  setUp(() {
    fs = newMemoryFs();
  });

  testWidgets(
    'renders Server Transcode badge, Quality Direct Play menu, and HUD controls',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final auth = JellyfinAuthService(
        fileSystem: fs,
        storageDirProvider: () async => fs.directory('/work'),
      );
      await auth.init();

      const item = JellyfinItem(
        id: 'm1',
        name: 'Spirited Away',
        type: 'Movie',
        runTimeTicks: 7500 * jellyfinTicksPerSecond,
        chapters: [
          JellyfinChapter(startPositionTicks: 0, name: 'Opening'),
          JellyfinChapter(
            startPositionTicks: 1800 * jellyfinTicksPerSecond,
            name: 'Bathhouse',
          ),
        ],
      );

      final backend = _WidgetFakeBackend();
      final controller = JellyfinPlaybackController(
        auth: auth,
        initialItem: item,
        backend: backend,
        strategy: const ServerTranscodePlaybackStrategy(),
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [Locale('en')],
          theme: AppTheme.dark(),
          home: JellyfinPlayerScreen(initialItem: item, controller: controller),
        ),
      );
      await tester.pump();

      expect(find.text('Spirited Away'), findsOneWidget);
      expect(find.text('Server Transcode · HLS'), findsOneWidget);
      expect(find.text('Chapters'), findsOneWidget);
      expect(find.text('Subtitles'), findsOneWidget);
      expect(find.text('Quality'), findsOneWidget);
      // Avoid live BackdropFilter passes over dynamic video frames.
      expect(find.byType(BackdropFilter), findsNothing);

      backend.emitPosition(const Duration(seconds: 45));
      await tester.pump();
      await tester.pump();
      expect(find.text('0:45'), findsOneWidget);

      await tester.tap(find.text('Quality'));
      await tester.pumpAndSettle();
      expect(find.text('Auto (HW → SW → Server)'), findsOneWidget);
      expect(find.text('Direct Play (Original)'), findsOneWidget);
      expect(find.text('Up to 40 Mbps'), findsOneWidget);
      expect(find.text('8 Mbps'), findsOneWidget);
    },
  );

  testWidgets('updates hwdec badge when hwdecStream emits hardware decoder', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final stopDelay = Completer<void>();
    var stopCalls = 0;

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
            'PlaySessionId': 'ps-dp',
            'MediaSources': [
              {
                'Id': 'src-1',
                'Name': '4K Source',
                'Container': 'mkv',
                'SupportsDirectPlay': true,
                'SupportsTranscoding': true,
                'MediaStreams': [
                  {'Index': 0, 'Type': 'Video', 'Codec': 'hevc'},
                  {'Index': 1, 'Type': 'Audio', 'Codec': 'aac'},
                ],
              },
              {
                'Id': 'src-2',
                'Name': '1080p Source',
                'Container': 'mkv',
                'SupportsDirectPlay': true,
                'SupportsTranscoding': true,
              },
            ],
          }),
          200,
        );
      }
      if (path == '/Sessions/Playing/Stopped') {
        stopCalls++;
        await stopDelay.future;
        return http.Response('', 204);
      }
      return http.Response('', 204);
    });

    final auth = JellyfinAuthService(
      httpClient: mock,
      fileSystem: fs,
      storageDirProvider: () async => fs.directory('/work'),
    );
    addTearDown(auth.dispose);
    await auth.init();
    final probe = await auth.probeServer('http://localhost:8096');
    await auth.loginWithPassword(probe: probe, username: 'u', password: 'p');

    const item = JellyfinItem(
      id: 'm1',
      name: '4K Test',
      type: 'Movie',
      partCount: 2,
      chapters: [JellyfinChapter(startPositionTicks: 0, name: 'Ch 1')],
      mediaSources: [
        JellyfinMediaSource(id: 'src-1', name: '4K'),
        JellyfinMediaSource(id: 'src-2', name: '1080p'),
      ],
    );
    final backend = _WidgetFakeBackend();
    final controller = JellyfinPlaybackController(
      auth: auth,
      initialItem: item,
      partQueue: const [item, item],
      episodeQueue: const [item, item],
      backend: backend,
    );
    addTearDown(controller.dispose);
    await controller.start();

    var popCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('en')],
        theme: AppTheme.dark(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Column(
              children: [
                TextButton(
                  onPressed: () async {
                    await Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => JellyfinPlayerScreen(
                          initialItem: item,
                          controller: controller,
                        ),
                      ),
                    );
                    popCount++;
                  },
                  child: const Text('OpenPlayer'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('OpenPlayer'));
    await tester.pumpAndSettle();

    expect(find.text('Direct Play · Local'), findsOneWidget);
    backend.emitHwdec('d3d11va');
    await tester.pump();
    await tester.pump();
    expect(controller.activeHwdec, 'd3d11va');
    expect(find.text('Direct Play · D3D11VA'), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);

    // Narrow 1024px viewport with all HUD buttons visible must not overflow.
    await tester.binding.setSurfaceSize(const Size(1024, 700));
    await tester.pump();
    expect(tester.takeException(), isNull);

    // Pressing Escape twice while stopAndCleanup is in flight only pops once.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(stopCalls, 1);
    stopDelay.complete();
    await tester.pumpAndSettle();
    expect(popCount, 1);
  });

  testWidgets(
    'Auto cascades to Direct Play Software badge and Quality selection persists',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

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
              'PlaySessionId': 'ps-auto',
              'MediaSources': [
                {
                  'Id': 'src-1',
                  'Name': 'Main',
                  'Container': 'mkv',
                  'SupportsDirectPlay': body['EnableDirectPlay'] == true,
                  'SupportsTranscoding': true,
                  'TranscodingUrl':
                      '/Videos/m1/master.m3u8?PlaySessionId=ps-auto',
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
        storageDirProvider: () async => fs.directory('/work_persist'),
      );
      addTearDown(auth.dispose);
      await auth.init();
      final probe = await auth.probeServer('http://localhost:8096');
      await auth.loginWithPassword(probe: probe, username: 'u', password: 'p');

      const item = JellyfinItem(id: 'm1', name: 'Auto Test', type: 'Movie');
      final backend = _WidgetFakeBackend();
      final controller = JellyfinPlaybackController(
        auth: auth,
        initialItem: item,
        backend: backend,
      );
      addTearDown(controller.dispose);
      await controller.start();

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [Locale('en')],
          theme: AppTheme.dark(),
          home: JellyfinPlayerScreen(initialItem: item, controller: controller),
        ),
      );
      await tester.pump();

      expect(find.text('Direct Play · Local'), findsOneWidget);
      backend.emitError('HW failure');
      await tester.pump();
      await tester.pump();
      expect(controller.isDirectPlaying, isTrue);
      expect(controller.didFallbackToSoftware, isTrue);
      expect(find.text('Direct Play · Software'), findsOneWidget);

      await tester.tap(find.text('Quality'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('20 Mbps'));
      await tester.pumpAndSettle();
      expect(auth.playbackPrefs.decodeMode, JellyfinDecodeMode.serverTranscode);
      expect(auth.playbackPrefs.maxStreamingBitrate, 20000000);
      expect(find.text('Server Transcode · HLS'), findsOneWidget);

      await tester.tap(find.text('Quality'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Auto (HW → SW → Server)'));
      await tester.pumpAndSettle();
      expect(auth.playbackPrefs.decodeMode, JellyfinDecodeMode.auto);
      expect(find.text('Direct Play · Local'), findsOneWidget);
    },
  );
}
