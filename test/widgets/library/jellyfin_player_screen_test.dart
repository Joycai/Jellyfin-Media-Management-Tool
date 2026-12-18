import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:file/file.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_test/flutter_test.dart';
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

  void emitPosition(Duration p) => _pos.add(p);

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
  Future<void> setExternalSubtitle(
    String url, {
    String? title,
    String? language,
  }) async {}
  @override
  Future<void> clearSubtitle() async {}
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
  }
}

void main() {
  late FileSystem fs;

  setUp(() {
    fs = newMemoryFs();
  });

  testWidgets('renders Phase 1 Server Transcode badge and HUD track controls', (
    tester,
  ) async {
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
    expect(find.text('Phase 1 · Server Transcode'), findsOneWidget);
    expect(find.text('Chapters'), findsOneWidget);
    expect(find.text('Subtitles'), findsOneWidget);
    expect(find.text('Quality'), findsOneWidget);
    // Avoid live BackdropFilter passes over dynamic video frames.
    expect(find.byType(BackdropFilter), findsNothing);

    backend.emitPosition(const Duration(seconds: 45));
    await tester.pump();
    await tester.pump();
    expect(find.text('0:45'), findsOneWidget);
  });
}
