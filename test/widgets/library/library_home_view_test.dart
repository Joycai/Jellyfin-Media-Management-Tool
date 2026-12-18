import 'dart:convert';

import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:file/file.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellyfin_media_management_tool/l10n/app_localizations.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_auth_service.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_library_service.dart';
import 'package:jellyfin_media_management_tool/theme/app_theme.dart';
import 'package:jellyfin_media_management_tool/widgets/library/library_home_view.dart';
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
        home: Scaffold(body: child),
      ),
    );
  }

  testWidgets('renders empty state when home has no items', (tester) async {
    final auth = JellyfinAuthService(
      fileSystem: fs,
      storageDirProvider: () async => fs.directory('/work'),
    );
    addTearDown(auth.dispose);
    await auth.init();
    final lib = JellyfinLibraryService(auth: auth);
    addTearDown(lib.dispose);

    await tester.pumpWidget(
      wrap(auth, lib, LibraryHomeView(onOpenItem: (_) {}, onPlayItem: (_) {})),
    );
    await tester.pump();
    expect(find.text('No media found on this server yet.'), findsOneWidget);
  });

  testWidgets(
    'renders hero banner, continue watching, next up, and recently added rails',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final mock = MockClient((req) async {
        switch (req.url.path) {
          case '/System/Info/Public':
            return http.Response(
              jsonEncode({
                'Id': 's1',
                'ServerName': 'NAS',
                'Version': '10.10.3',
              }),
              200,
            );
          case '/QuickConnect/Enabled':
            return http.Response('false', 200);
          case '/Users/AuthenticateByName':
            return http.Response(
              jsonEncode({
                'AccessToken': 'tok',
                'ServerId': 's1',
                'User': {'Id': 'u1', 'Name': 'reine'},
              }),
              200,
            );
          case '/Users/u1/Views':
            return http.Response(
              jsonEncode({
                'Items': [
                  {
                    'Id': 'v-movies',
                    'Name': 'Movies',
                    'CollectionType': 'movies',
                  },
                ],
              }),
              200,
            );
          case '/Users/u1/Items/Resume':
            return http.Response(
              jsonEncode({
                'Items': [
                  {
                    'Id': 'm-hero',
                    'Name': 'Inception',
                    'Type': 'Movie',
                    'ProductionYear': 2010,
                    'RunTimeTicks': 88800000000,
                    'Overview': 'Dream within a dream.',
                    'BackdropImageTags': ['b1'],
                    'UserData': {'PlaybackPositionTicks': 50000000},
                  },
                ],
                'TotalRecordCount': 1,
              }),
              200,
            );
          case '/Shows/NextUp':
            return http.Response(
              jsonEncode({
                'Items': [
                  {
                    'Id': 'ep-next',
                    'Name': 'Pilot',
                    'SeriesName': 'Severance',
                    'Type': 'Episode',
                    'ParentIndexNumber': 1,
                    'IndexNumber': 1,
                  },
                ],
                'TotalRecordCount': 1,
              }),
              200,
            );
          case '/Users/u1/Items/Latest':
            return http.Response(
              jsonEncode([
                {'Id': 'm-latest', 'Name': 'Dune', 'Type': 'Movie'},
              ]),
              200,
            );
        }
        return http.Response('Not found', 404);
      });

      final auth = JellyfinAuthService(
        httpClient: mock,
        fileSystem: fs,
        storageDirProvider: () async => fs.directory('/work'),
      );
      addTearDown(auth.dispose);
      await auth.init();
      final lib = JellyfinLibraryService(auth: auth);
      addTearDown(lib.dispose);

      final probe = await auth.probeServer('http://localhost:8096');
      await auth.loginWithPassword(probe: probe, username: 'u', password: 'p');
      await lib.loadHome();

      String? playedId;
      String? openedId;
      await tester.pumpWidget(
        wrap(
          auth,
          lib,
          LibraryHomeView(
            onOpenItem: (item) => openedId = item.id,
            onPlayItem: (item) => playedId = item.id,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Continue Watching'), findsOneWidget);
      expect(find.text('Next Up'), findsOneWidget);
      expect(find.text('Recently Added · Movies'), findsOneWidget);
      expect(find.text('Inception'), findsWidgets);

      await tester.tap(find.text('Resume'));
      await tester.pump();
      expect(playedId, 'm-hero');

      await tester.tap(find.text('Details'));
      await tester.pump();
      expect(openedId, 'm-hero');
    },
  );
}
