import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../../services/jellyfin/jellyfin_client.dart';
import '../../services/jellyfin/jellyfin_library_service.dart';
import '../../services/jellyfin/jellyfin_models.dart';
import '../../theme/app_theme.dart';
import '../glass/glass_menu.dart';
import '../shell/app_shell.dart';
import '../shell/secondary_title_bar.dart';
import '../ui/app_controls.dart';
import '../ui/glass_surface.dart';
import 'jellyfin_player_screen.dart';
import 'library_cards.dart';

/// Full-page Media Detail Screen for Movie, Series, Episode, BoxSet, and Video.
///
/// Supports Multi-Part (`AdditionalParts`), Multi-Version (`MediaSources`),
/// TV Seasons (`Season 0` Specials + numbered seasons), Episodes,
/// `SpecialFeatures`, Cast & Crew, BoxSet items, and Similar recommendations.
class MediaDetailScreen extends StatefulWidget {
  final JellyfinItem previewItem;
  final Future<MediaDetailBundle> Function(String itemId)? bundleLoader;

  const MediaDetailScreen({
    super.key,
    required this.previewItem,
    this.bundleLoader,
  });

  static Future<void> show(BuildContext context, JellyfinItem item) {
    return Navigator.of(context).push(
      AppPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => MediaDetailScreen(previewItem: item),
      ),
    );
  }

  @override
  State<MediaDetailScreen> createState() => _MediaDetailScreenState();
}

class _MediaDetailScreenState extends State<MediaDetailScreen> {
  // Spec max content measure for large desktop viewports (jellyfin-library-spec.md §4.4).
  static const double _maxContentWidth = 1360;

  // Spec responsive 16:9 episode card grid geometry (jellyfin-library-spec.md §4.4).
  static const double _episodeCardMaxExtent = 340;
  static const double _episodeCardMainExtent = 286;

  final _versionButtonKey = GlobalKey();
  MediaDetailBundle? _bundle;
  String? _selectedMediaSourceId;
  String? _selectedSeasonId;
  bool _loading = true;
  JellyfinApiException? _error;

  @override
  void initState() {
    super.initState();
    _selectedMediaSourceId = widget.previewItem.mediaSources.firstOrNull?.id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_load());
    });
  }

  static String _normId(String id) => id.replaceAll('-', '').toLowerCase();

  JellyfinItem? _pickInitialSeason(MediaDetailBundle bundle) {
    final seasons = bundle.seasons;
    if (seasons.isEmpty) return null;
    final item = bundle.item;
    if (item.isSeason) {
      final norm = _normId(item.id);
      final matched = seasons.where((s) => _normId(s.id) == norm).firstOrNull;
      if (matched != null) return matched;
    } else if (item.isEpisode) {
      final epSeasonId = item.seasonId;
      if (epSeasonId != null && epSeasonId.isNotEmpty) {
        final norm = _normId(epSeasonId);
        final matched = seasons.where((s) => _normId(s.id) == norm).firstOrNull;
        if (matched != null) return matched;
      }
      final parentNum = item.parentIndexNumber;
      if (parentNum != null) {
        final matched = seasons
            .where((s) => s.indexNumber == parentNum)
            .firstOrNull;
        if (matched != null) return matched;
      }
    }
    return seasons.where((s) => (s.indexNumber ?? 0) > 0).firstOrNull ??
        seasons.firstOrNull;
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final lib = context.read<JellyfinLibraryService>();
    try {
      final loader = widget.bundleLoader ?? lib.loadDetailBundle;
      final bundle = await loader(widget.previewItem.id);
      if (!mounted) return;
      final initialSeason = _pickInitialSeason(bundle);
      setState(() {
        _bundle = bundle;
        _selectedMediaSourceId =
            bundle.item.mediaSources.firstOrNull?.id ?? _selectedMediaSourceId;
        _selectedSeasonId = initialSeason?.id;
        _loading = false;
      });
    } on JellyfinApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  JellyfinItem get _item => _bundle?.item ?? widget.previewItem;

  JellyfinMediaSource? get _selectedSource {
    final sources = _item.mediaSources;
    if (sources.isEmpty) return null;
    return sources.where((s) => s.id == _selectedMediaSourceId).firstOrNull ??
        sources.first;
  }

  List<JellyfinItem> _episodesForActiveSeason(MediaDetailBundle? bundle) {
    if (bundle == null) return const [];
    final seasonId = _selectedSeasonId;
    if (seasonId != null && seasonId.isNotEmpty) {
      return bundle.episodesBySeason[seasonId] ?? const [];
    }
    return [for (final list in bundle.episodesBySeason.values) ...list];
  }

  JellyfinItem? _resolvePrimarySeriesEpisode(MediaDetailBundle? bundle) {
    if (bundle == null || !(_item.isSeries || _item.isSeason)) return null;
    final episodes = _episodesForActiveSeason(bundle);
    if (episodes.isEmpty) return null;
    final resumeEp = episodes
        .where((e) => e.userData.playbackPositionTicks > 0)
        .firstOrNull;
    if (resumeEp != null) return resumeEp;
    return episodes.where((e) => !e.userData.played).firstOrNull ??
        episodes.first;
  }

  Future<void> _runItemToggle(
    Future<JellyfinItem> Function(JellyfinLibraryService lib) action,
  ) async {
    final lib = context.read<JellyfinLibraryService>();
    try {
      final updated = await action(lib);
      if (!mounted || _bundle == null) return;
      setState(() => _bundle = _bundle!.copyWith(item: updated));
    } on JellyfinApiException catch (e) {
      if (!mounted) return;
      final l10n = AppLocalizations.of(context)!;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.localizedMessage(l10n))));
    }
  }

  Future<void> _togglePlayed() =>
      _runItemToggle((lib) => lib.togglePlayed(_item));

  Future<void> _toggleFavorite() =>
      _runItemToggle((lib) => lib.toggleFavorite(_item));

  Future<void> _showVersionMenu() async {
    final box =
        _versionButtonKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final sources = _item.mediaSources;
    if (sources.length <= 1) return;
    final pos = box.localToGlobal(Offset(0, box.size.height + AppSpacing.xxs));
    final picked = await showGlassMenu<String>(
      context,
      globalPosition: pos,
      minWidth: 280,
      items: [
        for (final src in sources)
          glassMenuItem(
            context,
            value: src.id,
            icon: Icons.layers_outlined,
            label: src.displayLabel,
            selected: src.id == _selectedSource?.id,
          ),
      ],
    );
    if (!mounted || picked == null) return;
    setState(() => _selectedMediaSourceId = picked);
  }

  Future<void> _playPrimary() async {
    final bundle = _bundle;
    if ((_item.isSeries || _item.isSeason) && bundle != null) {
      final episodes = _episodesForActiveSeason(bundle);
      final target = _resolvePrimarySeriesEpisode(bundle);
      if (target != null && episodes.isNotEmpty) {
        final idx = episodes.indexWhere((e) => e.id == target.id);
        await JellyfinPlayerScreen.playItem(
          context,
          item: target,
          episodeQueue: episodes,
          initialEpisodeIndex: idx >= 0 ? idx : 0,
        );
      }
      return;
    }

    if (_item.isEpisode && bundle != null) {
      final episodes = _episodesForActiveSeason(bundle);
      final idx = episodes.indexWhere(
        (e) => _normId(e.id) == _normId(_item.id),
      );
      if (idx >= 0) {
        await JellyfinPlayerScreen.playItem(
          context,
          item: _item,
          episodeQueue: episodes,
          initialEpisodeIndex: idx,
          mediaSourceId: _selectedSource?.id,
        );
        return;
      }
    }

    final parts = bundle?.orderedParts ?? [_item];
    var partIndex = 0;
    for (var i = 0; i < parts.length; i++) {
      if (parts[i].userData.playbackPositionTicks > 0) {
        partIndex = i;
        break;
      }
    }
    await JellyfinPlayerScreen.playItem(
      context,
      item: parts[partIndex],
      partQueue: parts,
      initialPartIndex: partIndex,
      mediaSourceId: _selectedSource?.id,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final t = context.tokens;
    final item = _item;
    final bundle = _bundle;
    final primaryEpisode = _resolvePrimarySeriesEpisode(bundle);
    final activeEpisodes = _episodesForActiveSeason(bundle);

    final String playLabel;
    if ((item.isSeries || item.isSeason) && primaryEpisode != null) {
      final base = primaryEpisode.resumeFraction > 0
          ? l10n.jfHeroResume
          : l10n.jfHeroPlay;
      playLabel = primaryEpisode.episodeCode != null
          ? '$base · ${primaryEpisode.episodeCode}'
          : base;
    } else {
      final parts = bundle?.orderedParts ?? [item];
      final hasPartResume = parts.any((p) => p.resumeFraction > 0);
      playLabel = hasPartResume ? l10n.jfHeroResume : l10n.jfHeroPlay;
    }

    final isContainerOnly = item.isBoxSet || item.type == 'Folder';
    final canPlay =
        !isContainerOnly &&
        (!(item.isSeries || item.isSeason) || primaryEpisode != null);

    return Scaffold(
      body: AppShell(
        titleBar: SecondaryTitleBar(
          backLabel: l10n.tabLibrary,
          onBack: () => Navigator.of(context).pop(),
          title: item.name,
          subtitle: item.productionYear?.toString(),
        ),
        body: _loading && _bundle == null
            ? const Center(child: CircularProgressIndicator())
            : _error != null && _bundle == null
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _error!.localizedMessage(l10n),
                      style: AppTypeScale.body.copyWith(color: t.dangerText),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    AppButton.primary(
                      label: l10n.jfPlayerRetry,
                      onPressed: _load,
                    ),
                  ],
                ),
              )
            : LayoutBuilder(
                builder: (context, constraints) {
                  final isWide =
                      constraints.maxWidth >= AppSizes.breakpointCompact;
                  final horizontalPadding = isWide
                      ? AppSpacing.xxl40
                      : AppSizes.contentPaddingH;

                  return ListView(
                    padding: EdgeInsets.zero,
                    children: [
                      _DetailHeroHeader(
                        item: item,
                        bundle: bundle,
                        activeEpisodes: activeEpisodes,
                        selectedSource: _selectedSource,
                        versionButtonKey: _versionButtonKey,
                        isWide: isWide,
                        maxContentWidth: _maxContentWidth,
                        horizontalPadding: horizontalPadding,
                        playLabel: playLabel,
                        onPlay: canPlay
                            ? () => unawaited(_playPrimary())
                            : null,
                        onPickVersion: _showVersionMenu,
                        onTogglePlayed: () => unawaited(_togglePlayed()),
                        onToggleFavorite: () => unawaited(_toggleFavorite()),
                      ),
                      Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            maxWidth: _maxContentWidth,
                          ),
                          child: Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: horizontalPadding,
                              vertical: AppSpacing.xl,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (bundle != null &&
                                    bundle.orderedParts.length > 1)
                                  ..._buildPartsSection(
                                    bundle.orderedParts,
                                    l10n,
                                    t,
                                  ),
                                if (bundle != null &&
                                    (bundle.seasons.isNotEmpty ||
                                        bundle.episodesBySeason.isNotEmpty))
                                  ..._buildSeasonsSection(bundle, l10n, t),
                                if (bundle != null &&
                                    bundle.boxSetItems.isNotEmpty)
                                  ..._buildBoxSetSection(
                                    bundle.boxSetItems,
                                    l10n,
                                    t,
                                  ),
                                if (bundle != null &&
                                    bundle.specialFeatures.isNotEmpty)
                                  ..._buildSpecialFeatures(
                                    bundle.specialFeatures,
                                    l10n,
                                    t,
                                  ),
                                if (item.people.isNotEmpty)
                                  ..._buildCastSection(item.people, l10n, t),
                                if (bundle != null &&
                                    bundle.similarItems.isNotEmpty)
                                  ..._buildSimilarSection(
                                    bundle.similarItems,
                                    l10n,
                                    t,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
      ),
    );
  }

  List<Widget> _buildPartsSection(
    List<JellyfinItem> parts,
    AppLocalizations l10n,
    AppTokens t,
  ) {
    return [
      _DetailSectionHeader(title: l10n.jfDetailParts(parts.length)),
      const SizedBox(height: AppSpacing.md),
      Wrap(
        spacing: AppSpacing.md12,
        runSpacing: AppSpacing.md12,
        children: [
          for (var i = 0; i < parts.length; i++)
            ConstrainedBox(
              // Spec card width for multi-part cards (220px).
              constraints: const BoxConstraints(minWidth: 190, maxWidth: 230),
              child: AppCard(
                elevated: true,
                padding: const EdgeInsets.all(AppSpacing.md12),
                onTap: () => unawaited(
                  JellyfinPlayerScreen.playItem(
                    context,
                    item: parts[i],
                    partQueue: parts,
                    initialPartIndex: i,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.play_circle_filled_rounded,
                          size: 16,
                          color: t.accent,
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Expanded(
                          child: Text(
                            l10n.jfDetailPartLabel(i + 1),
                            style: AppTypeScale.bodyStrong.copyWith(
                              color: t.textTitle,
                            ),
                          ),
                        ),
                        Text(
                          formatPlaybackDuration(parts[i].runtime),
                          style: t.monoSmall.copyWith(color: t.textMuted),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.xxs),
                    Text(
                      parts[i].name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypeScale.caption.copyWith(
                        color: t.textSecondary,
                      ),
                    ),
                    if (parts[i].resumeFraction > 0) ...[
                      const SizedBox(height: AppSpacing.sm),
                      LinearProgressIndicator(
                        value: parts[i].resumeFraction,
                        minHeight: 3,
                        backgroundColor: t.strokeStrong,
                        color: t.accent,
                      ),
                    ],
                  ],
                ),
              ),
            ),
        ],
      ),
      const SizedBox(height: AppSpacing.xl24),
    ];
  }

  List<Widget> _buildSeasonsSection(
    MediaDetailBundle bundle,
    AppLocalizations l10n,
    AppTokens t,
  ) {
    final seasons = bundle.seasons;
    final episodes = _episodesForActiveSeason(bundle);
    final currentEpisodeId = _item.isEpisode ? _item.id : null;

    return [
      if (seasons.isNotEmpty) ...[
        _DetailSectionHeader(
          title: l10n.jfDetailSeasons,
          count: seasons.length,
        ),
        const SizedBox(height: AppSpacing.md),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            for (final season in seasons)
              AppButton(
                label: (season.indexNumber ?? -1) == 0
                    ? l10n.jfDetailSpecials
                    : (season.name.isNotEmpty
                          ? season.name
                          : l10n.jfDetailSeasonNumber(season.indexNumber ?? 1)),
                kind: season.id == _selectedSeasonId
                    ? AppButtonKind.primary
                    : AppButtonKind.secondary,
                height: AppSizes.control,
                onPressed: () => setState(() => _selectedSeasonId = season.id),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.xl),
      ],
      _DetailSectionHeader(
        title: l10n.jfDetailEpisodes,
        count: episodes.length,
      ),
      const SizedBox(height: AppSpacing.md),
      GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: _episodeCardMaxExtent,
          mainAxisSpacing: AppSpacing.lg,
          crossAxisSpacing: AppSizes.gridSpacing,
          mainAxisExtent: _episodeCardMainExtent,
        ),
        itemCount: episodes.length,
        itemBuilder: (context, i) => _EpisodeGridCard(
          episode: episodes[i],
          highlighted:
              currentEpisodeId != null &&
              _normId(episodes[i].id) == _normId(currentEpisodeId),
          onPlay: () => unawaited(
            JellyfinPlayerScreen.playItem(
              context,
              item: episodes[i],
              episodeQueue: episodes,
              initialEpisodeIndex: i,
            ),
          ),
        ),
      ),
      const SizedBox(height: AppSpacing.xl24),
    ];
  }

  List<Widget> _buildBoxSetSection(
    List<JellyfinItem> items,
    AppLocalizations l10n,
    AppTokens t,
  ) {
    return [
      _DetailSectionHeader(
        title: l10n.jfDetailCollectionItems,
        count: items.length,
      ),
      const SizedBox(height: AppSpacing.md),
      GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: AppSizes.gridMinExtent + 28,
          mainAxisSpacing: AppSizes.gridSpacing,
          crossAxisSpacing: AppSizes.gridSpacing,
          childAspectRatio: 0.56,
        ),
        itemCount: items.length,
        itemBuilder: (context, i) {
          final child = items[i];
          return PosterMediaCard(
            item: child,
            onTap: () => MediaDetailScreen.show(context, child),
            onPlay: () => JellyfinPlayerScreen.playItem(context, item: child),
          );
        },
      ),
      const SizedBox(height: AppSpacing.xl24),
    ];
  }

  List<Widget> _buildSpecialFeatures(
    List<JellyfinItem> features,
    AppLocalizations l10n,
    AppTokens t,
  ) {
    return [
      _DetailSectionHeader(
        title: l10n.jfDetailSpecialFeatures,
        count: features.length,
      ),
      const SizedBox(height: AppSpacing.md),
      SizedBox(
        height: 196,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: features.length,
          separatorBuilder: (_, _) =>
              const SizedBox(width: AppSizes.gridSpacing),
          itemBuilder: (context, i) {
            final feat = features[i];
            return LandscapeMediaCard(
              item: feat,
              onTap: () => JellyfinPlayerScreen.playItem(context, item: feat),
              onPlay: () => JellyfinPlayerScreen.playItem(context, item: feat),
            );
          },
        ),
      ),
      const SizedBox(height: AppSpacing.xl24),
    ];
  }

  List<Widget> _buildCastSection(
    List<JellyfinPerson> people,
    AppLocalizations l10n,
    AppTokens t,
  ) {
    final visible = people.take(16).toList(growable: false);
    return [
      _DetailSectionHeader(title: l10n.jfDetailCast, count: visible.length),
      const SizedBox(height: AppSpacing.md),
      SizedBox(
        // Spec height for large-screen cast avatar row.
        height: 124,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: visible.length,
          separatorBuilder: (_, _) => const SizedBox(width: AppSpacing.md12),
          itemBuilder: (_, i) {
            final person = visible[i];
            return SizedBox(
              width: 96,
              child: Column(
                children: [
                  ClipOval(
                    child: SizedBox(
                      width: 68,
                      height: 68,
                      child: JellyfinNetworkImage(
                        itemId: person.id,
                        tag: person.primaryImageTag,
                        maxWidth: 160,
                        fallbackIcon: Icons.person_outline_rounded,
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    person.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: AppTypeScale.caption.copyWith(
                      color: t.textTitle,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (person.role != null && person.role!.isNotEmpty)
                    Text(
                      person.role!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: AppTypeScale.caption.copyWith(color: t.textMuted),
                    ),
                ],
              ),
            );
          },
        ),
      ),
      const SizedBox(height: AppSpacing.xl24),
    ];
  }

  List<Widget> _buildSimilarSection(
    List<JellyfinItem> items,
    AppLocalizations l10n,
    AppTokens t,
  ) {
    return [
      _DetailSectionHeader(title: l10n.jfDetailSimilar, count: items.length),
      const SizedBox(height: AppSpacing.md),
      SizedBox(
        height: 274,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: items.length,
          separatorBuilder: (_, _) =>
              const SizedBox(width: AppSizes.gridSpacing),
          itemBuilder: (context, i) {
            final sim = items[i];
            return SizedBox(
              width: AppSizes.gridMinExtent,
              child: PosterMediaCard(
                item: sim,
                onTap: () => MediaDetailScreen.show(context, sim),
                onPlay: () => JellyfinPlayerScreen.playItem(context, item: sim),
              ),
            );
          },
        ),
      ),
    ];
  }
}

class _DetailSectionHeader extends StatelessWidget {
  final String title;
  final int? count;

  const _DetailSectionHeader({required this.title, this.count});

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Row(
      children: [
        Text(title, style: AppTypeScale.title.copyWith(color: t.textTitle)),
        if (count != null && count! > 0) ...[
          const SizedBox(width: AppSpacing.sm),
          AppTag.neutral('$count', mono: true),
        ],
      ],
    );
  }
}

class _DetailHeroHeader extends StatelessWidget {
  // Spec heights & widths from jellyfin-library-spec.md §4.4 for desktop hero.
  static const double _backdropMinHeightWide = 420;
  static const double _backdropMinHeightCompact = 340;
  static const double _posterWidthWide = 220;
  static const double _posterWidthCompact = 168;
  static const double _overviewMaxWidth = 720;
  static const double _metaCardWidth = 268;

  final JellyfinItem item;
  final MediaDetailBundle? bundle;
  final List<JellyfinItem> activeEpisodes;
  final JellyfinMediaSource? selectedSource;
  final GlobalKey versionButtonKey;
  final bool isWide;
  final double maxContentWidth;
  final double horizontalPadding;
  final String playLabel;
  final VoidCallback? onPlay;
  final VoidCallback onPickVersion;
  final VoidCallback onTogglePlayed;
  final VoidCallback onToggleFavorite;

  const _DetailHeroHeader({
    required this.item,
    required this.bundle,
    required this.activeEpisodes,
    required this.selectedSource,
    required this.versionButtonKey,
    required this.isWide,
    required this.maxContentWidth,
    required this.horizontalPadding,
    required this.playLabel,
    required this.onPlay,
    required this.onPickVersion,
    required this.onTogglePlayed,
    required this.onToggleFavorite,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final t = context.tokens;
    final backdropId = item.effectiveBackdropItemId ?? item.id;
    final backdropType = item.hasBackdropImage ? 'Backdrop' : 'Primary';
    final backdropTag = item.hasBackdropImage
        ? item.effectiveBackdropTag
        : item.imageTags['Primary'];
    final runtimeMinutes = item.runtime.inMinutes;
    final posterWidth = isWide ? _posterWidthWide : _posterWidthCompact;
    final minBackdropHeight = isWide
        ? _backdropMinHeightWide
        : _backdropMinHeightCompact;

    final metaRows = _buildMetaRows(l10n);

    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: minBackdropHeight),
      child: Stack(
        children: [
          Positioned.fill(
            child: Stack(
              fit: StackFit.expand,
              children: [
                JellyfinNetworkImage(
                  itemId: backdropId,
                  imageType: backdropType,
                  tag: backdropTag,
                  maxWidth: 1600,
                ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                      colors: [
                        t.windowBase.withValues(alpha: 0.92),
                        t.windowBase.withValues(alpha: 0.50),
                        Colors.transparent,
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
                        AppPalette.scrim.withValues(alpha: 0.30),
                        t.windowBase.withValues(alpha: 0.78),
                        t.windowBase,
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxContentWidth),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  horizontalPadding,
                  isWide ? AppSpacing.xxl40 : AppSpacing.xl24,
                  horizontalPadding,
                  AppSpacing.xl,
                ),
                child: Row(
                  crossAxisAlignment: isWide
                      ? CrossAxisAlignment.end
                      : CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: posterWidth,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(AppRadii.card),
                        border: Border.all(color: t.strokeStrong),
                        boxShadow: t.elevation.window,
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(AppRadii.card),
                        child: AspectRatio(
                          aspectRatio: AppSizes.posterAspect,
                          child: JellyfinNetworkImage(
                            itemId: item.hasPrimaryImage
                                ? item.id
                                : (item.seriesId ?? item.id),
                            tag: item.hasPrimaryImage
                                ? item.imageTags['Primary']
                                : item.seriesPrimaryImageTag,
                            maxWidth: 500,
                            fallbackIcon: item.isSeries
                                ? Icons.tv_rounded
                                : Icons.movie_outlined,
                          ),
                        ),
                      ),
                    ),
                    SizedBox(width: isWide ? AppSpacing.xxl : AppSpacing.xl24),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            item.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style:
                                (isWide
                                        ? AppTypeScale.display
                                        : AppTypeScale.heading)
                                    .copyWith(color: t.textTitle),
                          ),
                          if (item.originalTitle != null &&
                              item.originalTitle!.isNotEmpty &&
                              item.originalTitle != item.name) ...[
                            const SizedBox(height: AppSpacing.xxs),
                            Text(
                              item.originalTitle!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTypeScale.caption.copyWith(
                                color: t.textSecondary,
                              ),
                            ),
                          ],
                          if (item.taglines.isNotEmpty &&
                              item.taglines.first.trim().isNotEmpty) ...[
                            const SizedBox(height: AppSpacing.xs),
                            Text(
                              item.taglines.first.trim(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTypeScale.body.copyWith(
                                color: t.textSecondary,
                              ),
                            ),
                          ],
                          const SizedBox(height: AppSpacing.md12),
                          Wrap(
                            spacing: AppSpacing.sm,
                            runSpacing: AppSpacing.xs,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (item.productionYear != null)
                                AppTag.neutral(
                                  '${item.productionYear}',
                                  mono: true,
                                ),
                              if (item.officialRating != null &&
                                  item.officialRating!.isNotEmpty)
                                AppTag.neutral(
                                  item.officialRating!,
                                  mono: true,
                                ),
                              if (runtimeMinutes > 0)
                                AppTag.neutral(
                                  l10n.jfMinutes(runtimeMinutes),
                                  mono: true,
                                ),
                              if (item.communityRating != null)
                                AppTag(
                                  label: item.communityRating!.toStringAsFixed(
                                    1,
                                  ),
                                  color: t.warning,
                                  icon: Icons.star_rounded,
                                  mono: true,
                                ),
                              for (final g in item.genres.take(4))
                                AppTag.neutral(g),
                            ],
                          ),
                          if (selectedSource != null) ...[
                            const SizedBox(height: AppSpacing.md12),
                            MediaSpecBadges(source: selectedSource),
                          ],
                          const SizedBox(height: AppSpacing.lg),
                          Wrap(
                            spacing: AppSpacing.sm,
                            runSpacing: AppSpacing.sm,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (onPlay != null)
                                AppButton.primary(
                                  label: playLabel,
                                  icon: Icons.play_arrow_rounded,
                                  height: AppSizes.toolbar,
                                  onPressed: onPlay,
                                ),
                              if (item.mediaSources.length > 1)
                                KeyedSubtree(
                                  key: versionButtonKey,
                                  child: AppButton(
                                    label:
                                        selectedSource?.displayLabel ??
                                        l10n.jfDetailVersionCount(
                                          item.mediaSources.length,
                                        ),
                                    icon: Icons.layers_outlined,
                                    height: AppSizes.toolbar,
                                    onPressed: onPickVersion,
                                  ),
                                ),
                              AppButton(
                                label: item.userData.played
                                    ? l10n.jfDetailWatched
                                    : l10n.jfDetailMarkWatched,
                                icon: item.userData.played
                                    ? Icons.check_circle_rounded
                                    : Icons.check_circle_outline_rounded,
                                height: AppSizes.toolbar,
                                onPressed: onTogglePlayed,
                              ),
                              AppButton(
                                label: item.userData.isFavorite
                                    ? l10n.jfDetailFavorited
                                    : l10n.jfDetailFavorite,
                                icon: item.userData.isFavorite
                                    ? Icons.star_rounded
                                    : Icons.star_outline_rounded,
                                height: AppSizes.toolbar,
                                onPressed: onToggleFavorite,
                              ),
                            ],
                          ),
                          if (item.overview != null &&
                              item.overview!.isNotEmpty) ...[
                            const SizedBox(height: AppSpacing.lg),
                            ConstrainedBox(
                              constraints: const BoxConstraints(
                                maxWidth: _overviewMaxWidth,
                              ),
                              child: Text(
                                item.overview!,
                                maxLines: isWide ? 4 : 5,
                                overflow: TextOverflow.ellipsis,
                                style: AppTypeScale.body.copyWith(
                                  color: t.textBody,
                                  height: AppTypeScale.leadingBody,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (isWide && metaRows.isNotEmpty) ...[
                      const SizedBox(width: AppSpacing.xl24),
                      SizedBox(
                        width: _metaCardWidth,
                        child: Container(
                          decoration: BoxDecoration(
                            color: t.cardFill.withValues(alpha: 0.78),
                            borderRadius: BorderRadius.circular(AppRadii.card),
                            border: Border.all(color: t.stroke),
                          ),
                          padding: const EdgeInsets.all(AppSpacing.lg),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (var i = 0; i < metaRows.length; i++) ...[
                                if (i > 0)
                                  const SizedBox(height: AppSpacing.md12),
                                _HeroMetaRow(entry: metaRows[i]),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<_HeroMetaEntry> _buildMetaRows(AppLocalizations l10n) {
    final rows = <_HeroMetaEntry>[];
    final currentBundle = bundle;
    if (currentBundle != null && currentBundle.seasons.isNotEmpty) {
      if (currentBundle.seasons.isNotEmpty) {
        rows.add(
          _HeroMetaEntry(
            icon: Icons.video_library_outlined,
            label: l10n.jfDetailSeasons,
            value: '${currentBundle.seasons.length}',
          ),
        );
      }
      if (activeEpisodes.isNotEmpty) {
        rows.add(
          _HeroMetaEntry(
            icon: Icons.playlist_play_rounded,
            label: l10n.jfDetailEpisodes,
            value: '${activeEpisodes.length}',
          ),
        );
      }
    }

    final src = selectedSource;
    if (src != null) {
      rows.add(
        _HeroMetaEntry(
          icon: Icons.layers_outlined,
          label: l10n.jfPlayerVersion,
          value: src.displayLabel,
        ),
      );
      if (src.audioStreams.isNotEmpty) {
        rows.add(
          _HeroMetaEntry(
            icon: Icons.audiotrack_rounded,
            label: l10n.jfPlayerAudio,
            value: '${src.audioStreams.length}',
          ),
        );
      }
      if (src.subtitleStreams.isNotEmpty) {
        rows.add(
          _HeroMetaEntry(
            icon: Icons.closed_caption_outlined,
            label: l10n.jfPlayerSubtitles,
            value: l10n.jfSubtitleCount(src.subtitleStreams.length),
          ),
        );
      }
    }

    if (item.studios.isNotEmpty) {
      rows.add(
        _HeroMetaEntry(
          icon: Icons.apartment_rounded,
          value: item.studios.take(3).join(' · '),
        ),
      );
    }

    return rows;
  }
}

class _HeroMetaEntry {
  final IconData icon;
  final String? label;
  final String value;

  const _HeroMetaEntry({required this.icon, this.label, required this.value});
}

class _HeroMetaRow extends StatelessWidget {
  final _HeroMetaEntry entry;

  const _HeroMetaRow({required this.entry});

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(entry.icon, size: 14, color: t.textMuted),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (entry.label != null)
                Text(
                  entry.label!,
                  style: AppTypeScale.caption.copyWith(color: t.textMuted),
                ),
              Text(
                entry.value,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppTypeScale.bodyStrong.copyWith(color: t.textTitle),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _EpisodeGridCard extends StatefulWidget {
  final JellyfinItem episode;
  final bool highlighted;
  final VoidCallback onPlay;

  const _EpisodeGridCard({
    required this.episode,
    this.highlighted = false,
    required this.onPlay,
  });

  @override
  State<_EpisodeGridCard> createState() => _EpisodeGridCardState();
}

class _EpisodeGridCardState extends State<_EpisodeGridCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final episode = widget.episode;
    final progress = episode.resumeFraction;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onPlay,
        child: AnimatedContainer(
          duration: AppMotion.respecting(context, AppMotion.hover),
          curve: AppMotion.standard,
          decoration: BoxDecoration(
            color: t.cardFill,
            borderRadius: BorderRadius.circular(AppRadii.card),
            border: Border.all(
              color: widget.highlighted
                  ? t.accent
                  : (_hover ? t.selectionStroke : t.stroke),
            ),
            boxShadow: _hover ? t.elevation.card : t.elevation.row,
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppRadii.card),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AspectRatio(
                  aspectRatio: 16 / 9,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      JellyfinNetworkImage(
                        itemId: episode.id,
                        imageType: episode.hasThumbImage ? 'Thumb' : 'Primary',
                        tag:
                            episode.imageTags['Thumb'] ??
                            episode.imageTags['Primary'],
                        maxWidth: 480,
                        fallbackIcon: Icons.live_tv_rounded,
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
                      if (episode.episodeCode != null)
                        Positioned(
                          top: AppSpacing.sm,
                          left: AppSpacing.sm,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.xs,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: AppPalette.scrim.withValues(alpha: 0.78),
                              borderRadius: BorderRadius.circular(
                                AppRadii.chip,
                              ),
                              border: Border.all(color: t.strokeStrong),
                            ),
                            child: Text(
                              episode.episodeCode!,
                              style: t.monoTiny.copyWith(
                                color: AppPalette.onTerminal,
                              ),
                            ),
                          ),
                        ),
                      if (episode.userData.played)
                        Positioned(
                          top: AppSpacing.sm,
                          right: AppSpacing.sm,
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
                      if (episode.runTimeTicks != null &&
                          episode.runTimeTicks! > 0)
                        Positioned(
                          right: AppSpacing.sm,
                          bottom: AppSpacing.sm,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.xs,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: AppPalette.scrim.withValues(alpha: 0.78),
                              borderRadius: BorderRadius.circular(
                                AppRadii.chip,
                              ),
                            ),
                            child: Text(
                              formatPlaybackDuration(episode.runtime),
                              style: t.monoTiny.copyWith(
                                color: AppPalette.onTerminal,
                              ),
                            ),
                          ),
                        ),
                      if (_hover)
                        Center(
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
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.md12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          episode.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypeScale.bodyStrong.copyWith(
                            color: t.textTitle,
                          ),
                        ),
                        if (episode.overview != null &&
                            episode.overview!.isNotEmpty) ...[
                          const SizedBox(height: AppSpacing.xs),
                          Text(
                            episode.overview!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypeScale.caption.copyWith(
                              color: t.textSecondary,
                            ),
                          ),
                        ],
                      ],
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
