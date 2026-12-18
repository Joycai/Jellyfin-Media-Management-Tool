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
import 'package:jellyfin_media_management_tool/widgets/library/library_shell.dart';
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

  testWidgets('unconnected state displays Infuse-style welcome CTA', (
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

    await tester.pumpWidget(
      wrap(auth, lib, const LibraryShell(searchQuery: '')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Stream Your Jellyfin Library'), findsOneWidget);
    expect(find.text('Connect Jellyfin Server'), findsOneWidget);
  });

  testWidgets(
    'connected state renders sidebar views, home rails, and switches to view grid',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final mock = MockClient((req) async {
        switch (req.url.path) {
          case '/System/Info/Public':
            return http.Response(
              jsonEncode({
                'Id': 's1',
                'ServerName': 'Media NAS',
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
                    'Id': 'm1',
                    'Name': 'Interstellar',
                    'Type': 'Movie',
                    'ProductionYear': 2014,
                    'RunTimeTicks': 101400000000,
                    'UserData': {'PlaybackPositionTicks': 3000000000},
                  },
                ],
                'TotalRecordCount': 1,
              }),
              200,
            );
          case '/Shows/NextUp':
            return http.Response(
              jsonEncode({'Items': [], 'TotalRecordCount': 0}),
              200,
            );
          case '/Users/u1/Items/Latest':
            return http.Response(
              jsonEncode([
                {
                  'Id': 'm1',
                  'Name': 'Interstellar',
                  'Type': 'Movie',
                  'ProductionYear': 2014,
                },
              ]),
              200,
            );
          case '/Genres':
            return http.Response(
              jsonEncode({
                'Items': [
                  {'Id': 'g1', 'Name': 'Sci-Fi'},
                ],
                'TotalRecordCount': 1,
              }),
              200,
            );
          case '/Users/u1/Items':
            return http.Response(
              jsonEncode({
                'Items': [
                  {
                    'Id': 'm1',
                    'Name': 'Interstellar',
                    'Type': 'Movie',
                    'ProductionYear': 2014,
                  },
                ],
                'TotalRecordCount': 1,
                'StartIndex': 0,
              }),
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
      await auth.init();
      final lib = JellyfinLibraryService(auth: auth);
      addTearDown(lib.dispose);

      final probe = await auth.probeServer('http://localhost:8096');
      await auth.loginWithPassword(
        probe: probe,
        username: 'reine',
        password: 'pw',
      );
      await lib.loadHome();

      await tester.pumpWidget(
        wrap(auth, lib, const LibraryShell(searchQuery: '')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Media NAS'), findsOneWidget);
      expect(find.text('Movies'), findsOneWidget);
      expect(find.text('Recently Added · Movies'), findsOneWidget);

      await tester.tap(find.text('Movies'));
      await tester.pumpAndSettle();

      expect(find.text('1 item'), findsOneWidget);
      expect(find.text('Interstellar'), findsWidgets);
    },
  );
}
