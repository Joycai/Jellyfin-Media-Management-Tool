import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:file/file.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:jellyfin_media_management_tool/l10n/app_localizations.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_auth_service.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_library_service.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_models.dart';
import 'package:jellyfin_media_management_tool/theme/app_theme.dart';
import 'package:jellyfin_media_management_tool/widgets/library/media_detail_screen.dart';
import 'package:jellyfin_media_management_tool/widgets/ui/app_controls.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../helpers/fs.dart';

void main() {
  late FileSystem fs;

  setUp(() {
    fs = newMemoryFs();
  });

  Widget wrap(
    JellyfinAuthService auth,
    JellyfinLibraryService lib,
    Widget child,
  ) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<JellyfinAuthService>.value(value: auth),
        ChangeNotifierProvider<JellyfinLibraryService>.value(value: lib),
      ],
      child: MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('en')],
        theme: AppTheme.dark(),
        home: child,
      ),
    );
  }

  testWidgets('renders multi-part and multi-version badges on movie detail', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final auth = JellyfinAuthService(
      fileSystem: fs,
      storageDirProvider: () async => fs.directory('/work'),
    );
    await auth.init();
    final lib = JellyfinLibraryService(auth: auth);
    addTearDown(lib.dispose);

    const movie = JellyfinItem(
      id: 'm1',
      name: 'Lawrence of Arabia',
      type: 'Movie',
      productionYear: 1962,
      partCount: 2,
      overview: 'Epic historical drama.',
      mediaSources: [
        JellyfinMediaSource(
          id: 's-4k',
          name: '4K Remux',
          container: 'mkv',
          mediaStreams: [
            JellyfinMediaStream(
              index: 0,
              type: JellyfinStreamType.video,
              codec: 'hevc',
              width: 3840,
              height: 2160,
              videoRangeType: 'HDR10',
            ),
            JellyfinMediaStream(
              index: 1,
              type: JellyfinStreamType.audio,
              codec: 'truehd',
              channelLayout: '7.1',
              isDefault: true,
            ),
          ],
        ),
        JellyfinMediaSource(id: 's-1080', name: '1080p', container: 'mp4'),
      ],
    );
    const part2 = JellyfinItem(
      id: 'm1-p2',
      name: 'Lawrence of Arabia - Disc 2',
      type: 'Movie',
    );

    await tester.pumpWidget(
      wrap(
        auth,
        lib,
        MediaDetailScreen(
          previewItem: movie,
          bundleLoader: (_) async =>
              const MediaDetailBundle(item: movie, additionalParts: [part2]),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Lawrence of Arabia'), findsWidgets);
    expect(find.text('4K'), findsOneWidget);
    expect(find.text('HDR10'), findsOneWidget);
    expect(find.text('TRUEHD 7.1'), findsOneWidget);
    expect(find.text('Video Parts (2)'), findsOneWidget);
    expect(find.text('Part 1'), findsOneWidget);
    expect(find.text('Part 2'), findsOneWidget);
  });

  testWidgets(
    'renders TV seasons including Season 0 Specials and switches episodes',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final auth = JellyfinAuthService(
        fileSystem: fs,
        storageDirProvider: () async => fs.directory('/work'),
      );
      await auth.init();
      final lib = JellyfinLibraryService(auth: auth);
      addTearDown(lib.dispose);

      const series = JellyfinItem(id: 'ser1', name: 'Arcane', type: 'Series');
      const season0 = JellyfinItem(
        id: 'sea0',
        name: 'Specials',
        type: 'Season',
        indexNumber: 0,
      );
      const season1 = JellyfinItem(
        id: 'sea1',
        name: 'Season 1',
        type: 'Season',
        indexNumber: 1,
      );
      const specialEp = JellyfinItem(
        id: 'ep0',
        name: 'Bridging the Rift',
        type: 'Episode',
        seasonId: 'sea0',
        parentIndexNumber: 0,
        indexNumber: 1,
      );
      const s1Ep1 = JellyfinItem(
        id: 'ep1',
        name: 'Welcome to the Playground',
        type: 'Episode',
        seasonId: 'sea1',
        parentIndexNumber: 1,
        indexNumber: 1,
      );

      await tester.pumpWidget(
        wrap(
          auth,
          lib,
          MediaDetailScreen(
            previewItem: series,
            bundleLoader: (_) async => const MediaDetailBundle(
              item: series,
              seasons: [season0, season1],
              episodesBySeason: {
                'sea0': [specialEp],
                'sea1': [s1Ep1],
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Specials'), findsOneWidget);
      expect(find.text('Season 1'), findsOneWidget);
      expect(find.text('Welcome to the Playground'), findsOneWidget);

      await tester.tap(find.text('Specials'));
      await tester.pumpAndSettle();

      expect(find.text('Bridging the Rift'), findsOneWidget);
    },
  );

  testWidgets(
    'large-screen series detail keeps Play and Season buttons compact',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1920, 1080));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final auth = JellyfinAuthService(
        fileSystem: fs,
        storageDirProvider: () async => fs.directory('/work'),
      );
      await auth.init();
      final lib = JellyfinLibraryService(auth: auth);
      addTearDown(lib.dispose);

      const series = JellyfinItem(
        id: 'ser2',
        name: 'Frieren: Beyond Journey\'s End',
        type: 'Series',
        productionYear: 2023,
        studios: ['Madhouse'],
        genres: ['Animation', 'Fantasy'],
        overview: 'An elf mage reflects on fleeting human lives.',
      );
      const season0 = JellyfinItem(
        id: 'sea0',
        name: 'Specials',
        type: 'Season',
        indexNumber: 0,
      );
      const season1 = JellyfinItem(
        id: 'sea1',
        name: 'Season 1',
        type: 'Season',
        indexNumber: 1,
      );
      const ep1 = JellyfinItem(
        id: 'ep1',
        name: 'The Journey\'s End',
        type: 'Episode',
        seasonId: 'sea1',
        parentIndexNumber: 1,
        indexNumber: 1,
      );
      const ep2 = JellyfinItem(
        id: 'ep2',
        name: 'It Didn\'t Have to Be Magic...',
        type: 'Episode',
        seasonId: 'sea1',
        parentIndexNumber: 1,
        indexNumber: 2,
      );

      await tester.pumpWidget(
        wrap(
          auth,
          lib,
          MediaDetailScreen(
            previewItem: series,
            bundleLoader: (_) async => const MediaDetailBundle(
              item: series,
              seasons: [season0, season1],
              episodesBySeason: {
                'sea0': [],
                'sea1': [ep1, ep2],
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final playButton = find.widgetWithText(AppButton, 'Play · S01·E01');
      expect(playButton, findsOneWidget);
      expect(tester.getSize(playButton).width, lessThan(320));

      final specialsBtn = find.widgetWithText(AppButton, 'Specials');
      final season1Btn = find.widgetWithText(AppButton, 'Season 1');
      expect(tester.getSize(specialsBtn).width, lessThan(220));
      expect(tester.getSize(season1Btn).width, lessThan(220));
      expect(
        tester.getTopLeft(specialsBtn).dy,
        equals(tester.getTopLeft(season1Btn).dy),
      );

      // Wide viewport renders 16:9 episode cards side-by-side in a multi-column grid.
      expect(
        tester.getTopLeft(find.text('The Journey\'s End')).dy,
        equals(
          tester.getTopLeft(find.text('It Didn\'t Have to Be Magic...')).dy,
        ),
      );
    },
  );

  testWidgets(
    'renders seasons and episodes when opened from an Episode item (Continue Watching / Next Up)',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final auth = JellyfinAuthService(
        fileSystem: fs,
        storageDirProvider: () async => fs.directory('/work'),
      );
      await auth.init();
      final lib = JellyfinLibraryService(auth: auth);
      addTearDown(lib.dispose);

      const season1 = JellyfinItem(
        id: 'sea1',
        name: 'Season 1',
        type: 'Season',
        indexNumber: 1,
      );
      const season2 = JellyfinItem(
        id: 'sea2',
        name: 'Season 2',
        type: 'Season',
        indexNumber: 2,
      );
      const epS1 = JellyfinItem(
        id: 'ep-s1',
        name: 'Episode One',
        type: 'Episode',
        seriesId: 'ser1',
        seasonId: 'sea1',
        parentIndexNumber: 1,
        indexNumber: 1,
      );
      const epS2 = JellyfinItem(
        id: 'ep-s2',
        name: 'Episode Two S2',
        type: 'Episode',
        seriesId: 'ser1',
        seasonId: 'sea2',
        parentIndexNumber: 2,
        indexNumber: 2,
      );

      await tester.pumpWidget(
        wrap(
          auth,
          lib,
          MediaDetailScreen(
            previewItem: epS2,
            bundleLoader: (_) async => const MediaDetailBundle(
              item: epS2,
              seasons: [season1, season2],
              episodesBySeason: {
                'sea1': [epS1],
                'sea2': [epS2],
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.widgetWithText(AppButton, 'Season 1'), findsOneWidget);
      expect(find.widgetWithText(AppButton, 'Season 2'), findsOneWidget);
      // Pre-selected Season 2 matches the opened episode's season.
      expect(find.text('Episode Two S2'), findsWidgets);

      await tester.tap(find.widgetWithText(AppButton, 'Season 1'));
      await tester.pumpAndSettle();
      expect(find.text('Episode One'), findsOneWidget);
    },
  );
}
