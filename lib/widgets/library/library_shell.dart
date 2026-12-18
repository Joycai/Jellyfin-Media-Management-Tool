import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../../services/jellyfin/jellyfin_auth_service.dart';
import '../../services/jellyfin/jellyfin_library_service.dart';
import '../../services/jellyfin/jellyfin_models.dart';
import '../../theme/design_tokens.dart';
import '../ui/app_controls.dart';
import '../ui/glass_surface.dart';
import 'jellyfin_connect_dialog.dart';
import 'jellyfin_player_screen.dart';
import 'library_grid_view.dart';
import 'library_home_view.dart';
import 'library_sidebar.dart';
import 'media_detail_screen.dart';

/// Main container for the Library section: shows an Infuse-style welcome card
/// when unconnected or session-expired, and [LibrarySidebar] + Home / Grid
/// views when connected to a Jellyfin server.
class LibraryShell extends StatefulWidget {
  final String searchQuery;
  final bool sidebarCollapsed;

  const LibraryShell({
    super.key,
    required this.searchQuery,
    this.sidebarCollapsed = false,
  });

  @override
  State<LibraryShell> createState() => _LibraryShellState();
}

class _LibraryShellState extends State<LibraryShell> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final lib = context.read<JellyfinLibraryService>();
      lib.setSearchQuery(widget.searchQuery);
      unawaited(lib.ensureLoaded());
    });
  }

  @override
  void didUpdateWidget(covariant LibraryShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.searchQuery != widget.searchQuery) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        context.read<JellyfinLibraryService>().setSearchQuery(
          widget.searchQuery,
        );
      });
    }
  }

  void _openItem(JellyfinItem item) {
    unawaited(MediaDetailScreen.show(context, item));
  }

  void _playItem(JellyfinItem item) {
    if (!item.isPlayable) {
      _openItem(item);
      return;
    }
    unawaited(JellyfinPlayerScreen.playItem(context, item: item));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final t = context.tokens;
    final auth = context.watch<JellyfinAuthService>();
    final lib = context.watch<JellyfinLibraryService>();

    if (!auth.isAuthenticated) {
      return _WelcomeState(
        auth: auth,
        onConnect: () => showJellyfinConnectDialog(context),
      );
    }

    final showGrid = lib.isSearching || lib.section != LibrarySectionKind.home;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LibrarySidebar(collapsed: widget.sidebarCollapsed),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (lib.error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSizes.contentPaddingH,
                    AppSpacing.md,
                    AppSizes.contentPaddingH,
                    0,
                  ),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md12,
                      vertical: AppSpacing.sm,
                    ),
                    decoration: BoxDecoration(
                      color: t.dangerSurface,
                      borderRadius: BorderRadius.circular(AppRadii.button),
                      border: Border.all(
                        color: t.danger.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.error_outline_rounded,
                          size: 15,
                          color: t.dangerText,
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(
                          child: Text(
                            lib.error!.localizedMessage(l10n),
                            style: AppTypeScale.caption.copyWith(
                              color: t.dangerText,
                            ),
                          ),
                        ),
                        AppButton(
                          label: l10n.jfPlayerRetry,
                          height: AppSizes.controlSm,
                          onPressed: () => lib.refreshAll(),
                        ),
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: showGrid
                    ? LibraryGridView(
                        onOpenItem: _openItem,
                        onPlayItem: _playItem,
                      )
                    : LibraryHomeView(
                        onOpenItem: _openItem,
                        onPlayItem: _playItem,
                      ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _WelcomeState extends StatelessWidget {
  // Spec card proportions from 03-browse.md §3.3 (680x340 welcome center card).
  static const double _maxCardWidth = 680;
  static const double _minCardHeight = 340;

  final JellyfinAuthService auth;
  final VoidCallback onConnect;

  const _WelcomeState({required this.auth, required this.onConnect});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final t = context.tokens;
    final expired =
        auth.connectionState == JellyfinConnectionState.sessionExpired;
    final server = auth.activeServer;

    return Padding(
      padding: const EdgeInsets.all(AppSizes.contentPaddingH),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: _maxCardWidth,
            minHeight: _minCardHeight,
          ),
          child: AppCard(
            padding: const EdgeInsets.all(AppSpacing.xxl40),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    gradient: t.brandGradient,
                    borderRadius: BorderRadius.circular(AppRadii.panel),
                    boxShadow: t.reduceEffects ? null : t.accentShadow,
                  ),
                  alignment: Alignment.center,
                  child: const Icon(
                    Icons.video_library_rounded,
                    size: 26,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                Text(
                  expired && server != null
                      ? l10n.jfSessionExpiredShort
                      : l10n.jfWelcomeTitle,
                  textAlign: TextAlign.center,
                  style: AppTypeScale.heading.copyWith(color: t.textTitle),
                ),
                const SizedBox(height: AppSpacing.sm),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 480),
                  child: Text(
                    expired && server != null
                        ? l10n.jfSessionExpired(server.name)
                        : l10n.jfWelcomeSubtitle,
                    textAlign: TextAlign.center,
                    style: AppTypeScale.body.copyWith(
                      color: t.textSecondary,
                      height: AppTypeScale.leadingBody,
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.xl),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppButton.primary(
                      label: expired
                          ? l10n.jfReauthenticate
                          : l10n.jfConnectServer,
                      icon: Icons.dns_rounded,
                      onPressed: onConnect,
                    ),
                    if (expired) ...[
                      const SizedBox(width: AppSpacing.sm),
                      AppButton(
                        label: l10n.jfDisconnect,
                        onPressed: () => auth.logoutActiveServer(),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
