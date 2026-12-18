import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:file/file.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:jellyfin_media_management_tool/l10n/app_localizations.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_auth_service.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_models.dart';
import 'package:jellyfin_media_management_tool/theme/app_theme.dart';
import 'package:jellyfin_media_management_tool/widgets/library/library_cards.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../helpers/fs.dart';

void main() {
  late FileSystem fs;

  setUp(() {
    fs = newMemoryFs();
  });

  Future<JellyfinAuthService> createAuth() async {
    final auth = JellyfinAuthService(
      fileSystem: fs,
      storageDirProvider: () async => fs.directory('/work'),
    );
    await auth.init();
    return auth;
  }

  Widget wrap(JellyfinAuthService auth, Widget child) {
    return ChangeNotifierProvider<JellyfinAuthService>.value(
      value: auth,
      child: MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('en')],
        theme: AppTheme.dark(),
        home: Scaffold(body: Center(child: child)),
      ),
    );
  }

  testWidgets(
    'MediaSpecBadges renders 4K, codec, HDR10, audio, and sub count',
    (tester) async {
      final auth = await createAuth();
      addTearDown(auth.dispose);

      const source = JellyfinMediaSource(
        id: 'src-1',
        name: '4K Remux',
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
            codec: 'eac3',
            channelLayout: '5.1',
          ),
          JellyfinMediaStream(
            index: 2,
            type: JellyfinStreamType.subtitle,
            codec: 'subrip',
          ),
          JellyfinMediaStream(
            index: 3,
            type: JellyfinStreamType.subtitle,
            codec: 'pgssub',
          ),
        ],
      );

      await tester.pumpWidget(
        wrap(auth, const MediaSpecBadges(source: source)),
      );
      await tester.pump();

      expect(find.text('4K'), findsOneWidget);
      expect(find.text('HEVC'), findsOneWidget);
      expect(find.text('HDR10'), findsOneWidget);
      expect(find.text('EAC3 5.1'), findsOneWidget);
      expect(find.text('2 SUB'), findsOneWidget);
    },
  );

  testWidgets(
    'PosterMediaCard, LandscapeMediaCard, and MediaListRow render badges and fire tap',
    (tester) async {
      final auth = await createAuth();
      addTearDown(auth.dispose);

      var tapped = 0;
      const movie = JellyfinItem(
        id: 'm1',
        name: 'Dune: Part Two',
        type: 'Movie',
        productionYear: 2024,
        officialRating: 'PG-13',
        communityRating: 8.6,
        partCount: 2,
        runTimeTicks: 9960 * jellyfinTicksPerSecond,
        userData: JellyfinUserData(
          playedPercentage: 45,
          playbackPositionTicks: 4000 * jellyfinTicksPerSecond,
          isFavorite: true,
        ),
      );
      const episode = JellyfinItem(
        id: 'ep1',
        name: 'Ozymandias',
        seriesName: 'Breaking Bad',
        type: 'Episode',
        parentIndexNumber: 5,
        indexNumber: 14,
        runTimeTicks: 2820 * jellyfinTicksPerSecond,
        userData: JellyfinUserData(playedPercentage: 50),
      );

      await tester.pumpWidget(
        wrap(
          auth,
          SingleChildScrollView(
            child: Column(
              children: [
                SizedBox(
                  width: 180,
                  height: 320,
                  child: PosterMediaCard(item: movie, onTap: () => tapped++),
                ),
                LandscapeMediaCard(
                  item: episode,
                  onTap: () => tapped++,
                  onPlay: () {},
                ),
                MediaListRow(item: movie, onTap: () => tapped++),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Dune: Part Two'), findsNWidgets(2));
      expect(find.text('8.6'), findsNWidgets(2));
      expect(find.text('2P'), findsOneWidget);
      expect(find.text('Ozymandias'), findsOneWidget);
      expect(find.text('Breaking Bad · S05·E14'), findsOneWidget);

      await tester.tap(find.text('Dune: Part Two').first);
      await tester.pump();
      expect(tapped, 1);
    },
  );
}
