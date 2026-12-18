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
import 'package:jellyfin_media_management_tool/theme/app_theme.dart';
import 'package:jellyfin_media_management_tool/widgets/library/jellyfin_connect_dialog.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../helpers/fs.dart';

void main() {
  late FileSystem fs;

  setUp(() {
    fs = newMemoryFs();
  });

  testWidgets(
    'probes server and shows Quick Connect & password authentication tabs',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final mock = MockClient((req) async {
        switch (req.url.path) {
          case '/System/Info/Public':
            return http.Response(
              jsonEncode({
                'Id': 'srv-1',
                'ServerName': 'Home Jellyfin',
                'Version': '10.10.3',
              }),
              200,
            );
          case '/QuickConnect/Enabled':
            return http.Response('true', 200);
          case '/QuickConnect/Initiate':
            return http.Response(
              jsonEncode({
                'Secret': 's-123',
                'Code': '771920',
                'Authenticated': false,
              }),
              200,
            );
          case '/QuickConnect/Connect':
            return http.Response(
              jsonEncode({
                'Secret': 's-123',
                'Code': '771920',
                'Authenticated': false,
              }),
              200,
            );
          case '/Users/AuthenticateByName':
            return http.Response(
              jsonEncode({
                'AccessToken': 'pw-tok',
                'ServerId': 'srv-1',
                'User': {'Id': 'u-1', 'Name': 'reine'},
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

      await tester.pumpWidget(
        ChangeNotifierProvider<JellyfinAuthService>.value(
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
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () => showJellyfinConnectDialog(context),
                  child: const Text('Open Connect'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open Connect'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byType(TextField).first,
        'http://192.168.1.10:8096',
      );
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();

      expect(find.text('Home Jellyfin · Jellyfin 10.10.3'), findsOneWidget);
      expect(find.text('Get Quick Connect Code'), findsOneWidget);

      await tester.tap(find.text('Get Quick Connect Code'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('771920'), findsOneWidget);

      // Switch to Username & Password tab and sign in.
      await tester.tap(find.text('Username & Password'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).at(1), 'reine');
      await tester.enterText(find.byType(TextField).at(2), 'pass');
      await tester.tap(find.text('Sign In'));
      await tester.pumpAndSettle();

      expect(auth.isAuthenticated, isTrue);
      expect(auth.activeServer?.name, 'Home Jellyfin');
    },
  );

  testWidgets(
    'Quick Connect error after approval resets signing-in state and shows error',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final mock = MockClient((req) async {
        switch (req.url.path) {
          case '/System/Info/Public':
            return http.Response(
              jsonEncode({
                'Id': 'srv-1',
                'ServerName': 'Home Jellyfin',
                'Version': '10.10.3',
              }),
              200,
            );
          case '/QuickConnect/Enabled':
            return http.Response('true', 200);
          case '/QuickConnect/Initiate':
            return http.Response(
              jsonEncode({
                'Secret': 's-123',
                'Code': '771920',
                'Authenticated': false,
              }),
              200,
            );
          case '/QuickConnect/Connect':
            return http.Response(
              jsonEncode({
                'Secret': 's-123',
                'Code': '771920',
                'Authenticated': true,
              }),
              200,
            );
          case '/Users/AuthenticateWithQuickConnect':
            return http.Response('Server Error', 500);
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

      await tester.pumpWidget(
        ChangeNotifierProvider<JellyfinAuthService>.value(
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
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () => showJellyfinConnectDialog(context),
                  child: const Text('Open Connect'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open Connect'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byType(TextField).first,
        'http://192.168.1.10:8096',
      );
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Get Quick Connect Code'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      expect(auth.isAuthenticated, isFalse);
      expect(find.textContaining('500'), findsOneWidget);
      expect(find.text('Connect'), findsOneWidget);
    },
  );
}
