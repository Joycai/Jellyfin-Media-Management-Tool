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
import 'package:jellyfin_media_management_tool/widgets/library/library_grid_view.dart';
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

  testWidgets('supports view mode toggle, filters, sort menu, and pagination', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final mock = MockClient((req) async {
      switch (req.url.path) {
        case '/System/Info/Public':
          return http.Response(
            jsonEncode({'Id': 's1', 'ServerName': 'NAS', 'Version': '10.10.3'}),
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
          final start = int.parse(req.url.queryParameters['StartIndex'] ?? '0');
          return http.Response(
            jsonEncode({
              'Items': [
                {
                  'Id': 'm-$start',
                  'Name': start == 0 ? 'Blade Runner' : 'Arrival',
                  'Type': 'Movie',
                  'ProductionYear': 2017,
                },
              ],
              'TotalRecordCount': 2,
              'StartIndex': start,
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
    addTearDown(auth.dispose);
    await auth.init();
    final lib = JellyfinLibraryService(auth: auth);
    addTearDown(lib.dispose);

    final probe = await auth.probeServer('http://localhost:8096');
    await auth.loginWithPassword(probe: probe, username: 'u', password: 'p');
    await lib.openView('v1');

    await tester.pumpWidget(
      wrap(auth, lib, LibraryGridView(onOpenItem: (_) {}, onPlayItem: (_) {})),
    );
    await tester.pumpAndSettle();

    expect(find.text('2 items'), findsOneWidget);
    expect(find.text('Blade Runner'), findsOneWidget);
    expect(find.text('Unwatched'), findsOneWidget);
    expect(find.text('Sci-Fi'), findsNothing);

    await tester.tap(find.text('All Genres'));
    await tester.pumpAndSettle();
    expect(find.text('Sci-Fi'), findsOneWidget);
    await tester.tap(find.text('Sci-Fi'));
    await tester.pumpAndSettle();
    expect(lib.selectedGenre, 'Sci-Fi');

    await tester.tap(find.text('Load More'));
    await tester.pumpAndSettle();
    expect(find.text('Arrival'), findsOneWidget);

    await tester.tap(find.text('List'));
    await tester.pumpAndSettle();
    expect(lib.viewMode, LibraryViewMode.list);

    await tester.tap(find.text('Watched'));
    await tester.pumpAndSettle();
    expect(lib.filter, LibraryFilter.watched);

    await tester.tap(find.textContaining('Sort:'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Name'));
    await tester.pumpAndSettle();
    expect(lib.sort, LibrarySort.sortName);
  });
}
