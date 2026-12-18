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

/// 244px / 64px collapsed Jellyfin navigation sidebar matching [AppSidebar].
class LibrarySidebar extends StatelessWidget {
  final bool collapsed;

  const LibrarySidebar({super.key, this.collapsed = false});

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return SizedBox(
      width: collapsed ? AppSizes.sidebarCollapsed : AppSizes.sidebar,
      child: AppGlassPane(
        border: Border(right: BorderSide(color: t.stroke)),
        child: collapsed ? _collapsed(context) : _expanded(context),
      ),
    );
  }

  Widget _expanded(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final lib = context.watch<JellyfinLibraryService>();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md12,
              AppSpacing.lg,
              AppSpacing.md12,
              AppSpacing.md12,
            ),
            children: [
              AppGroupLabel(l10n.jfNavDiscover),
              _SidebarTile(
                icon: Icons.explore_rounded,
                label: l10n.jfNavDiscover,
                selected: lib.section == LibrarySectionKind.home,
                onTap: () => lib.openHome(),
              ),
              if (lib.views.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.lg),
                AppGroupLabel(l10n.jfNavLibraries),
                for (final view in lib.views)
                  _SidebarTile(
                    icon: _iconForView(view),
                    label: view.name,
                    selected:
                        lib.section == LibrarySectionKind.view &&
                        lib.selectedViewId == view.id,
                    onTap: () => lib.openView(view.id),
                  ),
              ],
              const SizedBox(height: AppSpacing.lg),
              AppGroupLabel(l10n.jfNavPersonal),
              _SidebarTile(
                icon: Icons.play_circle_outline_rounded,
                label: l10n.jfNavContinueWatching,
                selected: lib.section == LibrarySectionKind.continueWatching,
                onTap: () => lib.openContinueWatching(),
              ),
              _SidebarTile(
                icon: Icons.star_outline_rounded,
                label: l10n.jfNavFavorites,
                selected: lib.section == LibrarySectionKind.favorites,
                onTap: () => lib.openFavorites(),
              ),
            ],
          ),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(
            AppSpacing.md12,
            0,
            AppSpacing.md12,
            AppSpacing.md12,
          ),
          child: _JellyfinStatusCard(),
        ),
      ],
    );
  }

  Widget _collapsed(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final lib = context.watch<JellyfinLibraryService>();
    final auth = context.watch<JellyfinAuthService>();
    final t = context.tokens;

    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.lg,
              vertical: AppSpacing.lg,
            ),
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.xxs),
                child: AppIconButton(
                  icon: Icons.explore_rounded,
                  tooltip: l10n.jfNavDiscover,
                  active: lib.section == LibrarySectionKind.home,
                  onPressed: () => lib.openHome(),
                ),
              ),
              for (final view in lib.views)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.xxs),
                  child: AppIconButton(
                    icon: _iconForView(view),
                    tooltip: view.name,
                    active:
                        lib.section == LibrarySectionKind.view &&
                        lib.selectedViewId == view.id,
                    onPressed: () => lib.openView(view.id),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.xxs),
                child: AppIconButton(
                  icon: Icons.play_circle_outline_rounded,
                  tooltip: l10n.jfNavContinueWatching,
                  active: lib.section == LibrarySectionKind.continueWatching,
                  onPressed: () => lib.openContinueWatching(),
                ),
              ),
              AppIconButton(
                icon: Icons.star_outline_rounded,
                tooltip: l10n.jfNavFavorites,
                active: lib.section == LibrarySectionKind.favorites,
                onPressed: () => lib.openFavorites(),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.md12),
          child: AppIconButton(
            icon: Icons.dns_rounded,
            tooltip: auth.activeServer?.name ?? l10n.jfConnectServer,
            badgeDot: auth.isAuthenticated ? t.success : t.warning,
            onPressed: () => showJellyfinConnectDialog(context),
          ),
        ),
      ],
    );
  }

  static IconData _iconForView(JellyfinView view) =>
      switch (view.collectionType.toLowerCase()) {
        'movies' => Icons.movie_outlined,
        'tvshows' => Icons.live_tv_rounded,
        'boxsets' => Icons.collections_bookmark_outlined,
        'musicvideos' => Icons.music_video_outlined,
        _ => Icons.video_library_outlined,
      };
}

class _SidebarTile extends StatefulWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _SidebarTile({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  State<_SidebarTile> createState() => _SidebarTileState();
}

class _SidebarTileState extends State<_SidebarTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: AppMotion.respecting(context, AppMotion.hover),
            curve: AppMotion.standard,
            height: AppSizes.sidebarRowHeight,
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            decoration: BoxDecoration(
              color: widget.selected
                  ? t.selectionFill
                  : _hover
                  ? t.controlFill
                  : t.controlFill.withValues(alpha: 0),
              borderRadius: BorderRadius.circular(AppRadii.button),
              border: widget.selected
                  ? Border.all(color: t.selectionStroke)
                  : null,
            ),
            child: Row(
              children: [
                Icon(
                  widget.icon,
                  size: 14,
                  color: widget.selected
                      ? t.textTitle
                      : t.textSecondary.withValues(alpha: 0.7),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypeScale.body.copyWith(
                      fontWeight: widget.selected
                          ? FontWeight.w600
                          : FontWeight.w400,
                      color: widget.selected ? t.textTitle : t.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _JellyfinStatusCard extends StatelessWidget {
  const _JellyfinStatusCard();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final t = context.tokens;
    final auth = context.watch<JellyfinAuthService>();
    final server = auth.activeServer;

    final dot = switch (auth.connectionState) {
      JellyfinConnectionState.connected => t.success,
      JellyfinConnectionState.sessionExpired => t.warning,
      JellyfinConnectionState.error => t.danger,
      _ => t.textMuted,
    };

    return AppCard(
      radius: AppRadii.panel,
      padding: const EdgeInsets.all(AppSpacing.md12),
      onTap: () => showJellyfinConnectDialog(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: dot,
                  shape: BoxShape.circle,
                  boxShadow: auth.isAuthenticated && !t.reduceEffects
                      ? [
                          BoxShadow(
                            color: dot.withValues(alpha: 0.8),
                            blurRadius: 8,
                          ),
                        ]
                      : null,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  server?.name ?? l10n.jfNotConnected,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypeScale.caption.copyWith(
                    fontWeight: FontWeight.w600,
                    color: t.textBody,
                  ),
                ),
              ),
              Icon(Icons.swap_horiz_rounded, size: 14, color: t.textMuted),
            ],
          ),
          if (server != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              '${server.username} · ${server.serverVersion.isEmpty ? server.baseUrl : "v${server.serverVersion}"}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.monoSmall.copyWith(color: t.textMuted),
            ),
          ],
        ],
      ),
    );
  }
}
