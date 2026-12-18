import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../../services/jellyfin/jellyfin_auth_service.dart';
import '../../services/jellyfin/jellyfin_models.dart';
import '../../theme/design_tokens.dart';
import '../ui/app_controls.dart';

/// Renders an authenticated Jellyfin item image (`Primary`, `Thumb`, `Backdrop`)
/// with graceful gradient placeholder fallback on missing tags or load errors.
class JellyfinNetworkImage extends StatelessWidget {
  final String? itemId;
  final String imageType;
  final String? tag;
  final int maxWidth;
  final BoxFit fit;
  final IconData fallbackIcon;

  const JellyfinNetworkImage({
    super.key,
    required this.itemId,
    this.imageType = 'Primary',
    this.tag,
    this.maxWidth = 400,
    this.fit = BoxFit.cover,
    this.fallbackIcon = Icons.movie_outlined,
  });

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final auth = context.read<JellyfinAuthService>();
    final server = auth.activeServer;
    final id = itemId;

    if (server == null || id == null || id.isEmpty || (tag ?? '').isEmpty) {
      return _PlaceholderArt(icon: fallbackIcon, tokens: t);
    }

    final url = auth.client.imageUrl(
      server,
      itemId: id,
      imageType: imageType,
      maxWidth: maxWidth,
      tag: tag,
    );

    return Image.network(
      url,
      headers: auth.client.imageHeaders(server),
      fit: fit,
      errorBuilder: (_, _, _) => _PlaceholderArt(icon: fallbackIcon, tokens: t),
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded || frame != null) return child;
        return Stack(
          fit: StackFit.expand,
          children: [
            _PlaceholderArt(icon: fallbackIcon, tokens: t),
            child,
          ],
        );
      },
    );
  }
}

class _PlaceholderArt extends StatelessWidget {
  final IconData icon;
  final AppTokens tokens;

  const _PlaceholderArt({required this.icon, required this.tokens});

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [tokens.cardFill, tokens.controlFill],
        ),
      ),
      child: Center(child: Icon(icon, size: 28, color: tokens.textMuted)),
    );
  }
}

/// Infuse-style technical spec badges derived from the selected [MediaSource].
class MediaSpecBadges extends StatelessWidget {
  final JellyfinMediaSource? source;

  const MediaSpecBadges({super.key, required this.source});

  @override
  Widget build(BuildContext context) {
    final s = source;
    if (s == null) return const SizedBox.shrink();
    final t = context.tokens;
    final l10n = AppLocalizations.of(context)!;
    final video = s.primaryVideo;
    final audio = s.primaryAudio;
    final subCount = s.subtitleStreams.length;
    final dynamicRange = (video?.videoRangeType?.isNotEmpty ?? false)
        ? video!.videoRangeType!
        : (video?.videoRange ?? '');

    final chips = <Widget>[
      if (video != null && video.resolutionLabel.isNotEmpty)
        AppTag(label: video.resolutionLabel, color: t.accent, mono: true),
      if (video != null && video.codec.isNotEmpty)
        AppTag.neutral(video.codec.toUpperCase(), mono: true),
      if (dynamicRange.isNotEmpty && dynamicRange.toUpperCase() != 'SDR')
        AppTag(label: dynamicRange, color: t.warning, mono: true),
      if (audio != null)
        AppTag(
          label: [
            if (audio.codec.isNotEmpty) audio.codec.toUpperCase(),
            if (audio.channelLayout != null && audio.channelLayout!.isNotEmpty)
              audio.channelLayout!
            else if (audio.channels != null)
              '${audio.channels}ch',
          ].join(' '),
          color: t.success,
          mono: true,
        ),
      if (subCount > 0)
        AppTag.neutral(l10n.jfSubtitleCount(subCount), mono: true),
    ];

    if (chips.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: AppSpacing.xs,
      runSpacing: AppSpacing.xs,
      children: chips,
    );
  }
}

/// 16:9 landscape card used in Continue Watching and Next Up horizontal rails.
class LandscapeMediaCard extends StatefulWidget {
  final JellyfinItem item;
  final VoidCallback onTap;
  final VoidCallback onPlay;

  const LandscapeMediaCard({
    super.key,
    required this.item,
    required this.onTap,
    required this.onPlay,
  });

  @override
  State<LandscapeMediaCard> createState() => _LandscapeMediaCardState();
}

class _LandscapeMediaCardState extends State<LandscapeMediaCard> {
  // Spec width from jellyfin-library-prototype.html landscape card (250px).
  static const double _cardWidth = 250;

  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final item = widget.item;
    final progress = item.resumeFraction;
    final episodeTag = item.episodeCode;

    final imageId = item.hasThumbImage
        ? item.id
        : (item.effectiveBackdropItemId ?? item.id);
    final imageType = item.hasThumbImage
        ? 'Thumb'
        : (item.hasBackdropImage ? 'Backdrop' : 'Primary');
    final imageTag = item.hasThumbImage
        ? item.imageTags['Thumb']
        : (item.hasBackdropImage
              ? item.effectiveBackdropTag
              : item.imageTags['Primary']);

    final subtitle = item.isEpisode
        ? [
            if (item.seriesName != null) item.seriesName!,
            ?episodeTag,
          ].join(' · ')
        : (item.productionYear?.toString() ?? '');

    return SizedBox(
      width: _cardWidth,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AnimatedContainer(
                duration: AppMotion.respecting(context, AppMotion.hover),
                curve: AppMotion.standard,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppRadii.field),
                  border: Border.all(
                    color: _hover ? t.selectionStroke : t.stroke,
                  ),
                  boxShadow: _hover ? t.elevation.card : t.elevation.row,
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadii.field),
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        JellyfinNetworkImage(
                          itemId: imageId,
                          imageType: imageType,
                          tag: imageTag,
                          maxWidth: 480,
                        ),
                        const DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Colors.transparent, AppPalette.scrim],
                            ),
                          ),
                        ),
                        if (_hover)
                          Center(
                            child: GestureDetector(
                              onTap: widget.onPlay,
                              child: Container(
                                width: AppSizes.rowTall,
                                height: AppSizes.rowTall,
                                decoration: BoxDecoration(
                                  color: t.accent,
                                  shape: BoxShape.circle,
                                  boxShadow: t.accentShadow,
                                ),
                                alignment: Alignment.center,
                                child: Icon(
                                  Icons.play_arrow_rounded,
                                  color: t.badgeText,
                                  size: 24,
                                ),
                              ),
                            ),
                          ),
                        if (item.partCount > 1)
                          Positioned(
                            top: AppSpacing.sm,
                            right: AppSpacing.sm,
                            child: AppTag(
                              label: '${item.partCount}P',
                              color: t.ai,
                              mono: true,
                            ),
                          ),
                        if (progress > 0)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: LinearProgressIndicator(
                              value: progress,
                              minHeight: 3,
                              backgroundColor: t.strokeStrong,
                              color: t.accent,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                item.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypeScale.bodyStrong.copyWith(color: t.textTitle),
              ),
              if (subtitle.isNotEmpty)
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypeScale.caption.copyWith(color: t.textMuted),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 2:3 vertical poster card used in Recently Added rails and the Library Grid.
class PosterMediaCard extends StatefulWidget {
  final JellyfinItem item;
  final VoidCallback onTap;
  final VoidCallback? onPlay;

  const PosterMediaCard({
    super.key,
    required this.item,
    required this.onTap,
    this.onPlay,
  });

  @override
  State<PosterMediaCard> createState() => _PosterMediaCardState();
}

class _PosterMediaCardState extends State<PosterMediaCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final item = widget.item;
    final progress = item.resumeFraction;
    final unplayedCount = item.userData.unplayedItemCount;

    final imageId = item.hasPrimaryImage ? item.id : (item.seriesId ?? item.id);
    final imageTag = item.hasPrimaryImage
        ? item.imageTags['Primary']
        : item.seriesPrimaryImageTag;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: AnimatedContainer(
                duration: AppMotion.respecting(context, AppMotion.hover),
                curve: AppMotion.standard,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppRadii.field),
                  border: Border.all(
                    color: _hover ? t.selectionStroke : t.stroke,
                  ),
                  boxShadow: _hover ? t.elevation.card : t.elevation.row,
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadii.field),
                  child: AspectRatio(
                    aspectRatio: AppSizes.posterAspect,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        JellyfinNetworkImage(
                          itemId: imageId,
                          tag: imageTag,
                          maxWidth: 400,
                          fallbackIcon: item.isSeries
                              ? Icons.tv_rounded
                              : Icons.movie_outlined,
                        ),
                        if (item.communityRating != null)
                          Positioned(
                            top: AppSpacing.sm,
                            right: AppSpacing.sm,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.xs,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: AppPalette.scrim,
                                borderRadius: BorderRadius.circular(
                                  AppRadii.chip,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.star_rounded,
                                    size: 11,
                                    color: t.warning,
                                  ),
                                  const SizedBox(width: 2),
                                  Text(
                                    item.communityRating!.toStringAsFixed(1),
                                    style: t.monoTiny.copyWith(
                                      color: AppPalette.onTerminal,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        if (unplayedCount != null && unplayedCount > 0)
                          Positioned(
                            top: AppSpacing.sm,
                            left: AppSpacing.sm,
                            child: AppCountBadge(unplayedCount),
                          )
                        else if (item.userData.played)
                          Positioned(
                            top: AppSpacing.sm,
                            left: AppSpacing.sm,
                            child: Container(
                              width: AppSizes.taskBadge,
                              height: AppSizes.taskBadge,
                              decoration: BoxDecoration(
                                color: t.success,
                                shape: BoxShape.circle,
                              ),
                              alignment: Alignment.center,
                              child: const Icon(
                                Icons.check_rounded,
                                size: 11,
                                color: AppPalette.onSuccessSolid,
                              ),
                            ),
                          ),
                        if (item.partCount > 1 || item.mediaSources.length > 1)
                          Positioned(
                            left: AppSpacing.sm,
                            bottom: progress > 0
                                ? AppSpacing.sm
                                : AppSpacing.xs,
                            child: AppTag(
                              label: item.partCount > 1
                                  ? '${item.partCount}P'
                                  : '${item.mediaSources.length}V',
                              color: t.ai,
                              mono: true,
                            ),
                          ),
                        if (_hover && widget.onPlay != null && item.isPlayable)
                          Center(
                            child: GestureDetector(
                              onTap: widget.onPlay,
                              child: Container(
                                width: AppSizes.rowTall,
                                height: AppSizes.rowTall,
                                decoration: BoxDecoration(
                                  color: t.accent,
                                  shape: BoxShape.circle,
                                  boxShadow: t.accentShadow,
                                ),
                                alignment: Alignment.center,
                                child: Icon(
                                  Icons.play_arrow_rounded,
                                  color: t.badgeText,
                                  size: 24,
                                ),
                              ),
                            ),
                          ),
                        if (progress > 0)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: LinearProgressIndicator(
                              value: progress,
                              minHeight: 3,
                              backgroundColor: t.strokeStrong,
                              color: t.accent,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              item.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypeScale.bodyStrong.copyWith(color: t.textTitle),
            ),
            Text(
              [
                if (item.productionYear != null) '${item.productionYear}',
                if (item.officialRating != null &&
                    item.officialRating!.isNotEmpty)
                  item.officialRating!,
                if (item.userData.isFavorite) '★',
              ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypeScale.caption.copyWith(color: t.textMuted),
            ),
          ],
        ),
      ),
    );
  }
}

/// Compact horizontal list row used when Library view mode is [LibraryViewMode.list].
class MediaListRow extends StatelessWidget {
  final JellyfinItem item;
  final VoidCallback onTap;
  final VoidCallback? onPlay;

  const MediaListRow({
    super.key,
    required this.item,
    required this.onTap,
    this.onPlay,
  });

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final meta = [
      if (item.productionYear != null) '${item.productionYear}',
      if (item.genres.isNotEmpty) item.genres.take(2).join(', '),
      if (item.runTimeTicks != null && item.runTimeTicks! > 0)
        formatPlaybackDuration(item.runtime),
    ].join(' · ');

    return AppListRow(
      height: AppSizes.rowTall,
      progress: item.resumeFraction > 0 ? item.resumeFraction : null,
      onTap: onTap,
      trailingOnHover: onPlay != null && item.isPlayable
          ? AppIconButton(
              icon: Icons.play_arrow_rounded,
              size: AppSizes.controlSm,
              onPressed: onPlay,
            )
          : null,
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadii.tiny),
            child: SizedBox(
              width: AppSizes.controlSm,
              height: AppSizes.control,
              child: JellyfinNetworkImage(
                itemId: item.id,
                tag: item.imageTags['Primary'],
                maxWidth: 120,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.md12),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypeScale.bodyStrong.copyWith(color: t.textTitle),
                ),
                if (meta.isNotEmpty)
                  Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypeScale.caption.copyWith(color: t.textMuted),
                  ),
              ],
            ),
          ),
          if (item.communityRating != null) ...[
            AppTag(
              label: item.communityRating!.toStringAsFixed(1),
              color: t.warning,
              mono: true,
              icon: Icons.star_rounded,
            ),
            const SizedBox(width: AppSpacing.sm),
          ],
          if (item.userData.played)
            Icon(Icons.check_circle_rounded, size: 15, color: t.success),
        ],
      ),
    );
  }
}
