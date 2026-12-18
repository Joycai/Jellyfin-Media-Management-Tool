import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../../services/jellyfin/jellyfin_library_service.dart';
import '../../services/jellyfin/jellyfin_models.dart';
import '../../theme/design_tokens.dart';
import '../ui/app_controls.dart';
import 'library_cards.dart';

/// Infuse-style Discover home page: Hero banner + Continue Watching + Next Up +
/// Recently Added per-library rails.
class LibraryHomeView extends StatefulWidget {
  final ValueChanged<JellyfinItem> onOpenItem;
  final ValueChanged<JellyfinItem> onPlayItem;

  const LibraryHomeView({
    super.key,
    required this.onOpenItem,
    required this.onPlayItem,
  });

  @override
  State<LibraryHomeView> createState() => _LibraryHomeViewState();
}

class _LibraryHomeViewState extends State<LibraryHomeView> {
  int _heroIndex = 0;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final t = context.tokens;
    final lib = context.watch<JellyfinLibraryService>();

    if (lib.loadingHome && !lib.hasLoadedHome) {
      return const Center(child: CircularProgressIndicator());
    }

    final heroItems = lib.heroItems;
    final resume = lib.resumeItems;
    final nextUp = lib.nextUpItems;
    final hasAny =
        heroItems.isNotEmpty ||
        resume.isNotEmpty ||
        nextUp.isNotEmpty ||
        lib.latestByView.isNotEmpty;

    if (!hasAny) {
      return Center(
        child: Text(
          l10n.jfHomeEmpty,
          style: AppTypeScale.body.copyWith(color: t.textSecondary),
        ),
      );
    }

    final clampedHeroIndex = heroItems.isEmpty
        ? 0
        : _heroIndex.clamp(0, heroItems.length - 1);

    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSizes.contentPaddingH,
        AppSpacing.lg,
        AppSizes.contentPaddingH,
        AppSpacing.xxl,
      ),
      children: [
        if (heroItems.isNotEmpty) ...[
          _HeroShowcaseBanner(
            item: heroItems[clampedHeroIndex],
            count: heroItems.length,
            activeIndex: clampedHeroIndex,
            onSelectIndex: (i) => setState(() => _heroIndex = i),
            onPlay: () => widget.onPlayItem(heroItems[clampedHeroIndex]),
            onDetails: () => widget.onOpenItem(heroItems[clampedHeroIndex]),
          ),
          const SizedBox(height: AppSpacing.xl24),
        ],
        if (resume.isNotEmpty) ...[
          _RailHeader(
            title: l10n.jfHomeContinueWatching,
            actionLabel: l10n.jfViewAll,
            onAction: () => lib.openContinueWatching(),
          ),
          const SizedBox(height: AppSpacing.md),
          SizedBox(
            // Spec height from jellyfin-library-prototype.html (16:9 card + labels).
            height: 196,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: resume.length,
              separatorBuilder: (_, _) =>
                  const SizedBox(width: AppSizes.gridSpacing),
              itemBuilder: (_, i) {
                final item = resume[i];
                return LandscapeMediaCard(
                  item: item,
                  onTap: () => widget.onOpenItem(item),
                  onPlay: () => widget.onPlayItem(item),
                );
              },
            ),
          ),
          const SizedBox(height: AppSpacing.xl24),
        ],
        if (nextUp.isNotEmpty) ...[
          _RailHeader(title: l10n.jfHomeNextUp),
          const SizedBox(height: AppSpacing.md),
          SizedBox(
            height: 196,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: nextUp.length,
              separatorBuilder: (_, _) =>
                  const SizedBox(width: AppSizes.gridSpacing),
              itemBuilder: (_, i) {
                final item = nextUp[i];
                return LandscapeMediaCard(
                  item: item,
                  onTap: () => widget.onOpenItem(item),
                  onPlay: () => widget.onPlayItem(item),
                );
              },
            ),
          ),
          const SizedBox(height: AppSpacing.xl24),
        ],
        for (final view in lib.views)
          if ((lib.latestByView[view.id] ?? const []).isNotEmpty) ...[
            _RailHeader(
              title: l10n.jfHomeRecentlyAdded(view.name),
              actionLabel: l10n.jfViewAll,
              onAction: () => lib.openView(view.id),
            ),
            const SizedBox(height: AppSpacing.md),
            SizedBox(
              // Spec height for 148px wide 2:3 poster rail + title/year lines.
              height: 274,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: lib.latestByView[view.id]!.length,
                separatorBuilder: (_, _) =>
                    const SizedBox(width: AppSizes.gridSpacing),
                itemBuilder: (_, i) {
                  final item = lib.latestByView[view.id]![i];
                  return SizedBox(
                    width: AppSizes.gridMinExtent,
                    child: PosterMediaCard(
                      item: item,
                      onTap: () => widget.onOpenItem(item),
                      onPlay: () => widget.onPlayItem(item),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: AppSpacing.xl24),
          ],
      ],
    );
  }
}

class _HeroShowcaseBanner extends StatelessWidget {
  // Spec height from jellyfin-library-spec.md section 4.2 (340-380px).
  static const double _heroHeight = 340;

  final JellyfinItem item;
  final int count;
  final int activeIndex;
  final ValueChanged<int> onSelectIndex;
  final VoidCallback onPlay;
  final VoidCallback onDetails;

  const _HeroShowcaseBanner({
    required this.item,
    required this.count,
    required this.activeIndex,
    required this.onSelectIndex,
    required this.onPlay,
    required this.onDetails,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final t = context.tokens;
    final hasProgress = item.resumeFraction > 0;
    final meta = [
      if (item.productionYear != null) '${item.productionYear}',
      if (item.officialRating != null && item.officialRating!.isNotEmpty)
        item.officialRating!,
      if (item.runTimeTicks != null && item.runTimeTicks! > 0)
        formatPlaybackDuration(item.runtime),
      if (item.communityRating != null)
        '★ ${item.communityRating!.toStringAsFixed(1)}',
    ].join(' · ');

    final backdropId = item.effectiveBackdropItemId ?? item.id;
    final backdropType = item.hasBackdropImage ? 'Backdrop' : 'Primary';
    final backdropTag = item.hasBackdropImage
        ? item.effectiveBackdropTag
        : item.imageTags['Primary'];

    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadii.panel),
      child: SizedBox(
        height: _heroHeight,
        child: Stack(
          fit: StackFit.expand,
          children: [
            JellyfinNetworkImage(
              itemId: backdropId,
              imageType: backdropType,
              tag: backdropTag,
              maxWidth: 1280,
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.centerRight,
                  end: Alignment.centerLeft,
                  colors: [
                    Colors.transparent,
                    AppPalette.scrim.withValues(alpha: 0.72),
                    AppPalette.scrim,
                  ],
                ),
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    t.windowBase.withValues(alpha: 0.75),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(AppSpacing.xxl),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: ConstrainedBox(
                      // Cap hero copy width to keep readability over wide artwork.
                      constraints: const BoxConstraints(maxWidth: 540),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (meta.isNotEmpty) ...[
                            Text(
                              meta,
                              style: AppTypeScale.caption.copyWith(
                                color: AppPalette.onTerminalMuted,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: AppSpacing.xs),
                          ],
                          Text(
                            item.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypeScale.heading.copyWith(
                              color: AppPalette.onTerminal,
                            ),
                          ),
                          if (item.overview != null &&
                              item.overview!.isNotEmpty) ...[
                            const SizedBox(height: AppSpacing.sm),
                            Text(
                              item.overview!,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: AppTypeScale.body.copyWith(
                                color: AppPalette.onTerminalMuted,
                              ),
                            ),
                          ],
                          const SizedBox(height: AppSpacing.lg),
                          Row(
                            children: [
                              AppButton.primary(
                                label: hasProgress
                                    ? l10n.jfHeroResume
                                    : l10n.jfHeroPlay,
                                icon: Icons.play_arrow_rounded,
                                onPressed: onPlay,
                              ),
                              const SizedBox(width: AppSpacing.sm),
                              AppButton(
                                label: l10n.jfHeroDetails,
                                icon: Icons.info_outline_rounded,
                                onPressed: onDetails,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (count > 1)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < count; i++)
                          GestureDetector(
                            onTap: () => onSelectIndex(i),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.xxs,
                              ),
                              child: AnimatedContainer(
                                duration: AppMotion.respecting(
                                  context,
                                  AppMotion.hover,
                                ),
                                curve: AppMotion.standard,
                                width: i == activeIndex ? 20 : 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: i == activeIndex
                                      ? t.accent
                                      : AppPalette.onTerminalFaint,
                                  borderRadius: BorderRadius.circular(
                                    AppRadii.chip,
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RailHeader extends StatelessWidget {
  final String title;
  final String? actionLabel;
  final VoidCallback? onAction;

  const _RailHeader({required this.title, this.actionLabel, this.onAction});

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Row(
      children: [
        Text(title, style: AppTypeScale.title.copyWith(color: t.textTitle)),
        const Spacer(),
        if (actionLabel != null && onAction != null)
          AppButton.ghost(
            label: actionLabel!,
            height: AppSizes.controlSm,
            onPressed: onAction,
          ),
      ],
    );
  }
}
