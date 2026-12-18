import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../../services/jellyfin/jellyfin_library_service.dart';
import '../../services/jellyfin/jellyfin_models.dart';
import '../../theme/design_tokens.dart';
import '../glass/glass_menu.dart';
import '../glass/glass_segmented.dart';
import '../ui/app_controls.dart';
import 'library_cards.dart';

/// Filterable, sortable, paginated poster grid / list view for library views,
/// favorites, continue watching, and global search results.
class LibraryGridView extends StatefulWidget {
  final ValueChanged<JellyfinItem> onOpenItem;
  final ValueChanged<JellyfinItem> onPlayItem;

  const LibraryGridView({
    super.key,
    required this.onOpenItem,
    required this.onPlayItem,
  });

  @override
  State<LibraryGridView> createState() => _LibraryGridViewState();
}

class _LibraryGridViewState extends State<LibraryGridView> {
  final _scrollController = ScrollController();
  final _sortKey = GlobalKey();
  final _genreKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 320) {
      context.read<JellyfinLibraryService>().loadGrid(reset: false);
    }
  }

  Future<void> _showSortMenu() async {
    final box = _sortKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final lib = context.read<JellyfinLibraryService>();
    final l10n = AppLocalizations.of(context)!;
    final pos = box.localToGlobal(Offset(0, box.size.height + AppSpacing.xxs));

    final picked = await showGlassMenu<LibrarySort>(
      context,
      globalPosition: pos,
      items: [
        for (final sort in LibrarySort.values)
          glassMenuItem(
            context,
            value: sort,
            label: _sortLabel(l10n, sort),
            selected: lib.sort == sort,
          ),
      ],
    );
    if (!mounted || picked == null) return;
    await lib.setSort(picked);
  }

  Future<void> _showGenreMenu() async {
    final box = _genreKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final lib = context.read<JellyfinLibraryService>();
    final l10n = AppLocalizations.of(context)!;
    final pos = box.localToGlobal(Offset(0, box.size.height + AppSpacing.xxs));

    final picked = await showGlassMenu<String>(
      context,
      globalPosition: pos,
      items: [
        glassMenuItem(
          context,
          value: '',
          label: l10n.jfFilterAllGenres,
          selected: lib.selectedGenre == null,
        ),
        if (lib.genres.isNotEmpty) glassMenuDivider(context),
        for (final genre in lib.genres)
          glassMenuItem(
            context,
            value: genre,
            label: genre,
            selected: lib.selectedGenre == genre,
          ),
      ],
    );
    if (!mounted || picked == null) return;
    await lib.setGenre(picked);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final t = context.tokens;
    final lib = context.watch<JellyfinLibraryService>();

    final heading = lib.isSearching
        ? l10n.jfSearchResults(lib.searchQuery.trim())
        : switch (lib.section) {
            LibrarySectionKind.continueWatching => l10n.jfNavContinueWatching,
            LibrarySectionKind.favorites => l10n.jfNavFavorites,
            LibrarySectionKind.view => lib.activeView?.name ?? l10n.tabLibrary,
            LibrarySectionKind.home => l10n.jfNavDiscover,
          };

    final items = lib.gridItems;
    final showFilters =
        !lib.isSearching && lib.section != LibrarySectionKind.continueWatching;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSizes.contentPaddingH),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        heading,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypeScale.heading.copyWith(
                          color: t.textTitle,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    AppTag.neutral(
                      l10n.jfItemsCount(lib.gridTotalCount),
                      mono: true,
                    ),
                  ],
                ),
              ),
              if (showFilters) ...[
                KeyedSubtree(
                  key: _sortKey,
                  child: AppButton(
                    label: '${l10n.jfSortLabel}: ${_sortLabel(l10n, lib.sort)}',
                    icon: Icons.sort_rounded,
                    height: AppSizes.controlSm,
                    onPressed: _showSortMenu,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
              ],
              GlassSegmented<LibraryViewMode>(
                value: lib.viewMode,
                onChanged: lib.setViewMode,
                items: [
                  GlassSegmentedItem(
                    value: LibraryViewMode.grid,
                    label: l10n.jfViewGrid,
                    icon: Icons.grid_view_rounded,
                  ),
                  GlassSegmentedItem(
                    value: LibraryViewMode.list,
                    label: l10n.jfViewList,
                    icon: Icons.view_list_rounded,
                  ),
                ],
              ),
            ],
          ),
          if (showFilters) ...[
            const SizedBox(height: AppSpacing.md),
            Wrap(
              spacing: AppSpacing.xs,
              runSpacing: AppSpacing.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final filter in LibraryFilter.values)
                  _FilterChipButton(
                    label: _filterLabel(l10n, filter),
                    selected: lib.filter == filter,
                    onTap: () => lib.setFilter(filter),
                  ),
                if (lib.genres.isNotEmpty)
                  KeyedSubtree(
                    key: _genreKey,
                    child: _FilterChipButton(
                      label: lib.selectedGenre ?? l10n.jfFilterAllGenres,
                      selected: lib.selectedGenre != null,
                      icon: Icons.expand_more_rounded,
                      onTap: _showGenreMenu,
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: AppSpacing.lg),
          Expanded(
            child: lib.loadingGrid && items.isEmpty
                ? const Center(child: CircularProgressIndicator())
                : items.isEmpty
                ? Center(
                    child: Text(
                      l10n.jfGridEmpty,
                      style: AppTypeScale.body.copyWith(color: t.textSecondary),
                    ),
                  )
                : lib.viewMode == LibraryViewMode.grid
                ? _buildGrid(items, lib.hasMoreGrid, lib.loadingMore, l10n)
                : _buildList(items, lib.hasMoreGrid, lib.loadingMore, l10n),
          ),
        ],
      ),
    );
  }

  Widget _buildGrid(
    List<JellyfinItem> items,
    bool hasMore,
    bool loadingMore,
    AppLocalizations l10n,
  ) {
    return CustomScrollView(
      controller: _scrollController,
      slivers: [
        SliverGrid(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: AppSizes.gridMinExtent + 28,
            mainAxisSpacing: AppSizes.gridSpacing,
            crossAxisSpacing: AppSizes.gridSpacing,
            // Room below 2:3 poster for title + metadata lines.
            childAspectRatio: 0.56,
          ),
          delegate: SliverChildBuilderDelegate((context, index) {
            final item = items[index];
            return PosterMediaCard(
              item: item,
              onTap: () => widget.onOpenItem(item),
              onPlay: () => widget.onPlayItem(item),
            );
          }, childCount: items.length),
        ),
        if (hasMore || loadingMore)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
              child: Center(
                child: loadingMore
                    ? const CircularProgressIndicator()
                    : AppButton(
                        label: l10n.jfLoadMore,
                        onPressed: () => context
                            .read<JellyfinLibraryService>()
                            .loadGrid(reset: false),
                      ),
              ),
            ),
          )
        else
          const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.xl)),
      ],
    );
  }

  Widget _buildList(
    List<JellyfinItem> items,
    bool hasMore,
    bool loadingMore,
    AppLocalizations l10n,
  ) {
    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.only(bottom: AppSpacing.xl),
      itemCount: items.length + (hasMore ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= items.length) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
            child: Center(
              child: loadingMore
                  ? const CircularProgressIndicator()
                  : AppButton(
                      label: l10n.jfLoadMore,
                      onPressed: () => context
                          .read<JellyfinLibraryService>()
                          .loadGrid(reset: false),
                    ),
            ),
          );
        }
        final item = items[index];
        return Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: MediaListRow(
            item: item,
            onTap: () => widget.onOpenItem(item),
            onPlay: () => widget.onPlayItem(item),
          ),
        );
      },
    );
  }

  static String _sortLabel(AppLocalizations l10n, LibrarySort sort) =>
      switch (sort) {
        LibrarySort.dateCreated => l10n.jfSortDateAdded,
        LibrarySort.sortName => l10n.jfSortName,
        LibrarySort.premiereDate => l10n.jfSortReleaseDate,
        LibrarySort.communityRating => l10n.jfSortRating,
        LibrarySort.random => l10n.jfSortRandom,
      };

  static String _filterLabel(AppLocalizations l10n, LibraryFilter filter) =>
      switch (filter) {
        LibraryFilter.all => l10n.jfFilterAll,
        LibraryFilter.unwatched => l10n.jfFilterUnwatched,
        LibraryFilter.watched => l10n.jfFilterWatched,
        LibraryFilter.favorite => l10n.jfFilterFavorite,
      };
}

class _FilterChipButton extends StatelessWidget {
  final String label;
  final bool selected;
  final IconData? icon;
  final VoidCallback onTap;

  const _FilterChipButton({
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return GestureDetector(
      onTap: onTap,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: AnimatedContainer(
          duration: AppMotion.respecting(context, AppMotion.hover),
          curve: AppMotion.standard,
          height: AppSizes.controlSm,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md12),
          decoration: BoxDecoration(
            color: selected ? t.selectionFill : t.controlFill,
            borderRadius: BorderRadius.circular(AppRadii.panel),
            border: Border.all(color: selected ? t.selectionStroke : t.stroke),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: AppTypeScale.caption.copyWith(
                  color: selected ? t.textTitle : t.textSecondary,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
              if (icon != null) ...[
                const SizedBox(width: AppSpacing.xxs),
                Icon(
                  icon,
                  size: 14,
                  color: selected ? t.textTitle : t.textSecondary,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
