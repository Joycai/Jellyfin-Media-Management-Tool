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
import 'package:jellyfin_media_management_tool/widgets/settings/settings_jellyfin_section.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../helpers/fs.dart';

void main() {
  late FileSystem fs;

  setUp(() {
    fs = newMemoryFs();
  });

  testWidgets(
    'renders Jellyfin settings and persists decode mode and bitrate selection',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final auth = JellyfinAuthService(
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
            home: const Scaffold(body: JellyfinSection()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Connection'), findsOneWidget);
      expect(find.text('Playback & Transcoding'), findsOneWidget);
      expect(find.text('Decoding Engine'), findsOneWidget);
      expect(find.text('Auto (Recommended)'), findsOneWidget);
      expect(find.text('Server-side Transcoding (HLS)'), findsOneWidget);
      expect(
        find.text('Local Hardware Acceleration (Direct Play)'),
        findsOneWidget,
      );
      expect(find.text('Coming soon'), findsNothing);
      expect(auth.playbackPrefs.decodeMode, JellyfinDecodeMode.auto);

      // Tapping Server-side Transcoding persists the decode mode choice.
      await tester.tap(find.text('Server-side Transcoding (HLS)'));
      await tester.pumpAndSettle();
      expect(auth.playbackPrefs.decodeMode, JellyfinDecodeMode.serverTranscode);

      await tester.tap(find.text('Local Hardware Acceleration (Direct Play)'));
      await tester.pumpAndSettle();
      expect(auth.playbackPrefs.decodeMode, JellyfinDecodeMode.localHardware);

      await tester.tap(find.text('Auto (Recommended)'));
      await tester.pumpAndSettle();
      expect(auth.playbackPrefs.decodeMode, JellyfinDecodeMode.auto);

      // Selecting a bitrate preset persists through JellyfinAuthService.
      await tester.tap(find.text('8 Mbps'));
      await tester.pumpAndSettle();
      expect(auth.playbackPrefs.maxStreamingBitrate, 8000000);
    },
  );
}
