import 'package:flutter_test/flutter_test.dart';
import 'package:jellyfin_media_management_tool/main.dart';
import 'package:jellyfin_media_management_tool/services/ai/ai_profiles_service.dart';
import 'package:jellyfin_media_management_tool/services/ai/ai_service.dart';
import 'package:jellyfin_media_management_tool/services/file_browser_service.dart';
import 'package:jellyfin_media_management_tool/services/font_service.dart';
import 'package:jellyfin_media_management_tool/services/history_service.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_auth_service.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_library_service.dart';
import 'package:jellyfin_media_management_tool/services/settings_service.dart';
import 'package:jellyfin_media_management_tool/widgets/ui/glass_cover.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

void main() {
  testWidgets('Fresh install shows the onboarding welcome step', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final jellyfinAuth = JellyfinAuthService();
    final jellyfinLib = JellyfinLibraryService(auth: jellyfinAuth);
    addTearDown(jellyfinLib.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<SettingsService>.value(
            value: SettingsService(),
          ),
          ChangeNotifierProvider<JellyfinAuthService>.value(
            value: jellyfinAuth,
          ),
          ChangeNotifierProvider<JellyfinLibraryService>.value(
            value: jellyfinLib,
          ),
          ChangeNotifierProvider<AiProfilesService>.value(
            value: AiProfilesService(),
          ),
          ChangeNotifierProvider<AiService>.value(value: AiService()),
          ChangeNotifierProvider<FontService>.value(value: FontService()),
          ChangeNotifierProvider<HistoryService>.value(value: HistoryService()),
          ChangeNotifierProvider(create: (_) => FileBrowserService()),
        ],
        child: MyApp(glassCover: OpaqueCoverObserver()),
      ),
    );
    await tester.pump();

    // Welcome copy from the first onboarding step.
    expect(
      find.text('Welcome to Jellyfin Media Management Tool'),
      findsOneWidget,
    );
    expect(find.text('Get started →'), findsOneWidget);
  });
}
