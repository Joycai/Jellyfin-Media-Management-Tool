import 'dart:async';

import 'package:flutter/foundation.dart';

import 'jellyfin_auth_service.dart';
import 'jellyfin_client.dart';
import 'jellyfin_models.dart';

enum LibrarySectionKind { home, view, continueWatching, favorites }

enum LibrarySort {
  dateCreated('DateCreated', 'Descending'),
  sortName('SortName', 'Ascending'),
  premiereDate('PremiereDate', 'Descending'),
  communityRating('CommunityRating', 'Descending'),
  random('Random', 'Ascending');

  final String apiSortBy;
  final String apiSortOrder;
  const LibrarySort(this.apiSortBy, this.apiSortOrder);
}

enum LibraryFilter { all, unwatched, watched, favorite }

enum LibraryViewMode { grid, list }

class MediaDetailBundle {
  final JellyfinItem item;
  final List<JellyfinItem> additionalParts;
  final List<JellyfinItem> seasons;
  final Map<String, List<JellyfinItem>> episodesBySeason;
  final List<JellyfinItem> specialFeatures;
  final List<JellyfinItem> boxSetItems;
  final List<JellyfinItem> similarItems;

  const MediaDetailBundle({
    required this.item,
    this.additionalParts = const [],
    this.seasons = const [],
    this.episodesBySeason = const {},
    this.specialFeatures = const [],
    this.boxSetItems = const [],
    this.similarItems = const [],
  });

  /// Ordered playback queue of parts: `[mainItem, ...additionalParts]`.
  List<JellyfinItem> get orderedParts => [item, ...additionalParts];

  MediaDetailBundle copyWith({
    JellyfinItem? item,
    List<JellyfinItem>? additionalParts,
    List<JellyfinItem>? seasons,
    Map<String, List<JellyfinItem>>? episodesBySeason,
    List<JellyfinItem>? specialFeatures,
    List<JellyfinItem>? boxSetItems,
    List<JellyfinItem>? similarItems,
  }) => MediaDetailBundle(
    item: item ?? this.item,
    additionalParts: additionalParts ?? this.additionalParts,
    seasons: seasons ?? this.seasons,
    episodesBySeason: episodesBySeason ?? this.episodesBySeason,
    specialFeatures: specialFeatures ?? this.specialFeatures,
    boxSetItems: boxSetItems ?? this.boxSetItems,
    similarItems: similarItems ?? this.similarItems,
  );
}

/// Manages Jellyfin library browsing state: views, Discover home rails,
/// paginated poster grid, search, detail bundles, and watched/favorite sync.
class JellyfinLibraryService extends ChangeNotifier {
  static const int pageSize = 60;

  final JellyfinAuthService _auth;

  String? _loadedServerKey;
  bool _loadingHome = false;
  bool _loadingGrid = false;
  bool _loadingMore = false;
  bool _hasLoadedHome = false;

  LibrarySectionKind _section = LibrarySectionKind.home;
  String? _selectedViewId;
  LibrarySort _sort = LibrarySort.dateCreated;
  LibraryFilter _filter = LibraryFilter.all;
  String? _selectedGenre;
  LibraryViewMode _viewMode = LibraryViewMode.grid;
  String _searchQuery = '';
  Timer? _searchDebounce;

  List<JellyfinView> _views = [];
  List<JellyfinItem> _heroItems = [];
  List<JellyfinItem> _resumeItems = [];
  List<JellyfinItem> _nextUpItems = [];
  Map<String, List<JellyfinItem>> _latestByView = {};
  List<JellyfinItem> _gridItems = [];
  int _gridTotalCount = 0;
  List<String> _genres = [];
  JellyfinApiException? _error;
  bool _disposed = false;
  int _homeEpoch = 0;
  int _gridEpoch = 0;
  int _genresEpoch = 0;

  JellyfinLibraryService({required this._auth}) {
    _auth.addListener(_onAuthChanged);
  }

  JellyfinAuthService get auth => _auth;
  LibrarySectionKind get section => _section;
  String? get selectedViewId => _selectedViewId;
  LibrarySort get sort => _sort;
  LibraryFilter get filter => _filter;
  String? get selectedGenre => _selectedGenre;
  LibraryViewMode get viewMode => _viewMode;
  String get searchQuery => _searchQuery;

  bool get loadingHome => _loadingHome;
  bool get loadingGrid => _loadingGrid;
  bool get loadingMore => _loadingMore;
  bool get hasLoadedHome => _hasLoadedHome;

  List<JellyfinView> get views => List.unmodifiable(_views);
  List<JellyfinItem> get heroItems => List.unmodifiable(_heroItems);
  List<JellyfinItem> get resumeItems => List.unmodifiable(_resumeItems);
  List<JellyfinItem> get nextUpItems => List.unmodifiable(_nextUpItems);
  Map<String, List<JellyfinItem>> get latestByView =>
      Map.unmodifiable(_latestByView);
  List<JellyfinItem> get gridItems => List.unmodifiable(_gridItems);
  int get gridTotalCount => _gridTotalCount;
  bool get hasMoreGrid => _gridItems.length < _gridTotalCount;
  List<String> get genres => List.unmodifiable(_genres);
  JellyfinApiException? get error => _error;
  bool get isSearching => _searchQuery.trim().isNotEmpty;

  JellyfinView? get activeView {
    if (_selectedViewId == null) return null;
    for (final v in _views) {
      if (v.id == _selectedViewId) return v;
    }
    return null;
  }

  void _onAuthChanged() {
    final server = _auth.activeServer;
    final key = server == null || !_auth.isAuthenticated
        ? null
        : '${server.id}:${server.userId}:${server.accessToken}';
    if (key == null) {
      if (_loadedServerKey != null || _views.isNotEmpty) {
        _resetState();
        notifyListeners();
      }
      return;
    }
    if (key != _loadedServerKey) {
      _resetState();
      _loadedServerKey = key;
      unawaited(refreshAll());
    }
  }

  void _resetState() {
    _searchDebounce?.cancel();
    _searchDebounce = null;
    _homeEpoch++;
    _gridEpoch++;
    _genresEpoch++;
    _loadedServerKey = null;
    _hasLoadedHome = false;
    _loadingHome = false;
    _loadingGrid = false;
    _loadingMore = false;
    _section = LibrarySectionKind.home;
    _selectedViewId = null;
    _selectedGenre = null;
    _searchQuery = '';
    _views = [];
    _heroItems = [];
    _resumeItems = [];
    _nextUpItems = [];
    _latestByView = {};
    _gridItems = [];
    _gridTotalCount = 0;
    _genres = [];
    _error = null;
  }

  Future<void> ensureLoaded() async {
    final server = _auth.activeServer;
    if (server == null || !_auth.isAuthenticated) return;
    if (!_hasLoadedHome && !_loadingHome) {
      await refreshAll();
    }
  }

  Future<void> refreshAll() async {
    if (!_auth.isAuthenticated || _auth.activeServer == null) return;
    if (isSearching || _section != LibrarySectionKind.home) {
      await Future.wait([loadHome(), loadGrid(reset: true)]);
    } else {
      await loadHome();
    }
  }

  Future<void> loadHome() async {
    final server = _auth.activeServer;
    if (_disposed || server == null || !_auth.isAuthenticated) return;
    final epoch = ++_homeEpoch;

    _loadingHome = true;
    _error = null;
    notifyListeners();

    try {
      final client = _auth.client;
      final results = await Future.wait<Object>([
        client.getUserViews(server),
        client.getResumeItems(server, limit: 16),
        client.getNextUp(server, limit: 16),
      ]);
      if (_disposed || epoch != _homeEpoch) return;

      final views = (results[0] as List<JellyfinView>)
          .where((v) => _isSupportedCollection(v.collectionType))
          .toList(growable: false);
      final resume = results[1] as List<JellyfinItem>;
      final nextUp = results[2] as List<JellyfinItem>;

      final latestMap = <String, List<JellyfinItem>>{};
      await Future.wait(
        views.map((view) async {
          if (_disposed || epoch != _homeEpoch) return;
          try {
            final latest = await client.getLatestItems(
              server,
              parentId: view.id,
              limit: 16,
            );
            if (!_disposed && epoch == _homeEpoch && latest.isNotEmpty) {
              latestMap[view.id] = latest;
            }
          } on JellyfinApiException {
            // Skip views that fail individually without failing home.
          }
        }),
      );
      if (_disposed || epoch != _homeEpoch) return;

      final hero = _buildHeroItems(resume: resume, latestByView: latestMap);

      _views = views;
      _resumeItems = resume;
      _nextUpItems = nextUp;
      _latestByView = latestMap;
      _heroItems = hero;
      _hasLoadedHome = true;
      _loadedServerKey = '${server.id}:${server.userId}:${server.accessToken}';
    } on JellyfinApiException catch (e) {
      if (_disposed || epoch != _homeEpoch) return;
      _error = e;
      if (e.kind == JellyfinErrorKind.unauthorized && e.statusCode != 403) {
        unawaited(_auth.validateActiveSession());
      }
    } finally {
      if (!_disposed && epoch == _homeEpoch) {
        _loadingHome = false;
        notifyListeners();
      }
    }
  }

  Future<void> openHome() async {
    if (_disposed) return;
    _searchDebounce?.cancel();
    _searchDebounce = null;
    _gridEpoch++;
    _genresEpoch++;
    _loadingGrid = false;
    _loadingMore = false;
    _section = LibrarySectionKind.home;
    _selectedViewId = null;
    _selectedGenre = null;
    notifyListeners();
    if (!_hasLoadedHome && !_loadingHome) {
      await loadHome();
    }
  }

  Future<void> openView(String viewId) async {
    if (_disposed) return;
    _searchDebounce?.cancel();
    _searchDebounce = null;
    _gridEpoch++;
    _genresEpoch++;
    _section = LibrarySectionKind.view;
    _selectedViewId = viewId;
    _selectedGenre = null;
    _filter = LibraryFilter.all;
    notifyListeners();
    await Future.wait([loadGenres(), loadGrid(reset: true)]);
  }

  Future<void> openContinueWatching() async {
    if (_disposed) return;
    _searchDebounce?.cancel();
    _searchDebounce = null;
    _gridEpoch++;
    _genresEpoch++;
    _section = LibrarySectionKind.continueWatching;
    _selectedViewId = null;
    _selectedGenre = null;
    notifyListeners();
    await loadGrid(reset: true);
  }

  Future<void> openFavorites() async {
    if (_disposed) return;
    _searchDebounce?.cancel();
    _searchDebounce = null;
    _gridEpoch++;
    _genresEpoch++;
    _section = LibrarySectionKind.favorites;
    _selectedViewId = null;
    _selectedGenre = null;
    notifyListeners();
    await Future.wait([loadGenres(), loadGrid(reset: true)]);
  }

  void setViewMode(LibraryViewMode mode) {
    if (_disposed || _viewMode == mode) return;
    _viewMode = mode;
    notifyListeners();
  }

  Future<void> setSort(LibrarySort value) async {
    if (_disposed || _sort == value) return;
    _sort = value;
    notifyListeners();
    await loadGrid(reset: true);
  }

  Future<void> setFilter(LibraryFilter value) async {
    if (_disposed || _filter == value) return;
    _filter = value;
    notifyListeners();
    await loadGrid(reset: true);
  }

  Future<void> setGenre(String? genre) async {
    if (_disposed) return;
    final normalized = (genre == null || genre.isEmpty) ? null : genre;
    if (_selectedGenre == normalized) return;
    _selectedGenre = normalized;
    notifyListeners();
    await loadGrid(reset: true);
  }

  /// Updates the top-bar search query. Triggers a debounced remote query when
  /// non-empty, or restores the active section view immediately when cleared.
  void setSearchQuery(String query) {
    if (_disposed || _searchQuery == query) return;
    _searchQuery = query;
    _searchDebounce?.cancel();
    if (!_auth.isAuthenticated || _auth.activeServer == null) {
      notifyListeners();
      return;
    }
    if (query.trim().isEmpty) {
      if (_section == LibrarySectionKind.home) {
        _gridEpoch++;
        _loadingGrid = false;
        _loadingMore = false;
        _gridItems = [];
        _gridTotalCount = 0;
        notifyListeners();
      } else {
        notifyListeners();
        unawaited(loadGrid(reset: true));
      }
      return;
    }
    notifyListeners();
    _searchDebounce = Timer(const Duration(milliseconds: 280), () {
      if (_disposed) return;
      unawaited(loadGrid(reset: true));
    });
  }

  Future<void> loadGenres() async {
    final server = _auth.activeServer;
    if (_disposed || server == null || !_auth.isAuthenticated) return;
    final epoch = ++_genresEpoch;
    final viewId = _selectedViewId;
    try {
      final loaded = await _auth.client.getGenres(server, parentId: viewId);
      if (_disposed || epoch != _genresEpoch) return;
      _genres = loaded;
      notifyListeners();
    } on JellyfinApiException {
      // Genre list is optional; preserve grid even if server fails this lookup.
    }
  }

  Future<void> loadGrid({bool reset = true}) async {
    final server = _auth.activeServer;
    if (_disposed || server == null || !_auth.isAuthenticated) return;
    if (!reset && (_loadingMore || _loadingGrid || !hasMoreGrid)) return;

    final epoch = ++_gridEpoch;
    if (reset) {
      _loadingGrid = true;
      _loadingMore = false;
      _error = null;
    } else {
      _loadingMore = true;
    }
    notifyListeners();

    final startIndex = reset ? 0 : _gridItems.length;

    try {
      final client = _auth.client;
      JellyfinItemsPage page;

      if (isSearching) {
        page = await client.getItems(
          server,
          searchTerm: _searchQuery,
          includeItemTypes: 'Movie,Series,Episode,BoxSet,Video,MusicVideo',
          sortBy: _sort.apiSortBy,
          sortOrder: _sort.apiSortOrder,
          filters: _apiFilters(),
          genre: _selectedGenre,
          startIndex: startIndex,
          limit: pageSize,
          recursive: true,
        );
      } else if (_section == LibrarySectionKind.continueWatching) {
        final resume = await client.getResumeItems(server, limit: pageSize);
        page = JellyfinItemsPage(
          items: resume,
          totalRecordCount: resume.length,
          startIndex: 0,
        );
      } else if (_section == LibrarySectionKind.favorites) {
        page = await client.getItems(
          server,
          includeItemTypes: 'Movie,Series,Episode,BoxSet,Video,MusicVideo',
          sortBy: _sort.apiSortBy,
          sortOrder: _sort.apiSortOrder,
          filters: _apiFilters(forceFavorite: true),
          isFavorite: true,
          genre: _selectedGenre,
          startIndex: startIndex,
          limit: pageSize,
          recursive: true,
        );
      } else {
        page = await client.getItems(
          server,
          parentId: _selectedViewId,
          includeItemTypes: _includeTypesForView(activeView),
          sortBy: _sort.apiSortBy,
          sortOrder: _sort.apiSortOrder,
          filters: _apiFilters(),
          genre: _selectedGenre,
          startIndex: startIndex,
          limit: pageSize,
          recursive: true,
        );
      }

      if (_disposed || epoch != _gridEpoch) return;
      if (reset) {
        _gridItems = page.items;
      } else {
        _gridItems = [..._gridItems, ...page.items];
      }
      _gridTotalCount = page.totalRecordCount;
    } on JellyfinApiException catch (e) {
      if (_disposed || epoch != _gridEpoch) return;
      _error = e;
      if (e.kind == JellyfinErrorKind.unauthorized && e.statusCode != 403) {
        unawaited(_auth.validateActiveSession());
      }
    } finally {
      if (!_disposed && epoch == _gridEpoch) {
        _loadingGrid = false;
        _loadingMore = false;
        notifyListeners();
      }
    }
  }

  /// Loads full item metadata along with multi-part, seasons/episodes,
  /// special features, BoxSet/Folder children, and similar recommendations.
  Future<MediaDetailBundle> loadDetailBundle(String itemId) async {
    final server = _auth.activeServer;
    if (server == null || !_auth.isAuthenticated) {
      throw const JellyfinApiException(JellyfinErrorKind.unauthorized);
    }
    final client = _auth.client;
    final item = await client.getItemDetail(server, itemId);

    var additionalParts = const <JellyfinItem>[];
    var seasons = const <JellyfinItem>[];
    var episodesBySeason = const <String, List<JellyfinItem>>{};
    var boxSetItems = const <JellyfinItem>[];

    if (item.partCount > 1) {
      additionalParts = await client.getAdditionalParts(server, item.id);
    }

    final seriesId = item.isSeries
        ? item.id
        : ((item.isEpisode || item.isSeason) &&
                  (item.seriesId?.isNotEmpty ?? false)
              ? item.seriesId
              : null);

    if (seriesId != null) {
      final rawSeasons = await _fetchSeasonsWithFallback(
        client,
        server,
        seriesId,
      );
      final allEpisodes = await _fetchEpisodesWithFallback(
        client,
        server,
        seriesId,
        rawSeasons,
      );
      final organized = _organizeSeasonsAndEpisodes(
        seriesId: seriesId,
        rawSeasons: rawSeasons,
        allEpisodes: allEpisodes,
      );
      seasons = organized.seasons;
      episodesBySeason = organized.episodesBySeason;
      if (kDebugMode) {
        debugPrint(
          '[jellyfin_detail] id=${item.id} type=${item.type} '
          'seriesId=$seriesId seasons=${seasons.length} '
          'episodes=${allEpisodes.length}',
        );
      }
    } else if (item.isBoxSet || item.type == 'Folder') {
      try {
        final page = await client.getItems(
          server,
          parentId: item.id,
          recursive: false,
          sortBy: 'PremiereDate,SortName',
          sortOrder: 'Ascending',
          limit: 100,
        );
        boxSetItems = page.items;
      } on JellyfinApiException {
        boxSetItems = const [];
      }
    }

    var specialFeatures = const <JellyfinItem>[];
    var similarItems = const <JellyfinItem>[];
    await Future.wait([
      () async {
        try {
          specialFeatures = await client.getSpecialFeatures(server, item.id);
        } on JellyfinApiException {
          specialFeatures = const [];
        }
      }(),
      () async {
        try {
          similarItems = await client.getSimilarItems(
            server,
            item.id,
            limit: 12,
          );
        } on JellyfinApiException {
          similarItems = const [];
        }
      }(),
    ]);

    return MediaDetailBundle(
      item: item,
      additionalParts: additionalParts,
      seasons: seasons,
      episodesBySeason: episodesBySeason,
      specialFeatures: specialFeatures,
      boxSetItems: boxSetItems,
      similarItems: similarItems,
    );
  }

  static String _normalizeId(String id) => id.replaceAll('-', '').toLowerCase();

  Future<List<JellyfinItem>> _fetchSeasonsWithFallback(
    JellyfinClient client,
    JellyfinServerProfile server,
    String seriesId,
  ) async {
    try {
      final primary = await client.getSeasons(server, seriesId);
      if (primary.isNotEmpty) return primary;
    } on JellyfinApiException {
      // Fall through to generic /Users/{userId}/Items query.
    }
    try {
      final fallback = await client.getItems(
        server,
        parentId: seriesId,
        includeItemTypes: 'Season',
        recursive: false,
        sortBy: 'SortName',
        sortOrder: 'Ascending',
        limit: 200,
      );
      return fallback.items;
    } on JellyfinApiException {
      return const [];
    }
  }

  Future<List<JellyfinItem>> _fetchEpisodesWithFallback(
    JellyfinClient client,
    JellyfinServerProfile server,
    String seriesId,
    List<JellyfinItem> seasons,
  ) async {
    try {
      final primary = await client.getEpisodes(server, seriesId);
      if (primary.isNotEmpty) return primary;
    } on JellyfinApiException {
      // Fall through to generic /Users/{userId}/Items query.
    }
    try {
      final fallback = await client.getItems(
        server,
        parentId: seriesId,
        includeItemTypes: 'Episode',
        recursive: true,
        sortBy: 'ParentIndexNumber,IndexNumber,SortName',
        sortOrder: 'Ascending',
        limit: 500,
      );
      if (fallback.items.isNotEmpty) return fallback.items;
    } on JellyfinApiException {
      // Fall through to per-season lookup.
    }
    if (seasons.isEmpty) return const [];
    final perSeason = <JellyfinItem>[];
    for (final season in seasons) {
      try {
        perSeason.addAll(
          await client.getEpisodes(server, seriesId, seasonId: season.id),
        );
      } on JellyfinApiException {
        // Ignore individual season errors.
      }
    }
    return perSeason;
  }

  ({
    List<JellyfinItem> seasons,
    Map<String, List<JellyfinItem>> episodesBySeason,
  })
  _organizeSeasonsAndEpisodes({
    required String seriesId,
    required List<JellyfinItem> rawSeasons,
    required List<JellyfinItem> allEpisodes,
  }) {
    final resolvedSeasons = List<JellyfinItem>.from(rawSeasons);
    final seasonIdByNorm = <String, String>{};
    final seasonIdByNumber = <int, String>{};

    for (final season in resolvedSeasons) {
      seasonIdByNorm[_normalizeId(season.id)] = season.id;
      final idx = season.indexNumber;
      if (idx != null) {
        seasonIdByNumber.putIfAbsent(idx, () => season.id);
      }
    }

    final grouped = <String, List<JellyfinItem>>{};
    for (final ep in allEpisodes) {
      String? targetId;
      final epSeasonId = ep.seasonId;
      if (epSeasonId != null && epSeasonId.isNotEmpty) {
        targetId = seasonIdByNorm[_normalizeId(epSeasonId)];
      }
      final parentNum = ep.parentIndexNumber;
      if (targetId == null && parentNum != null) {
        targetId = seasonIdByNumber[parentNum];
      }
      if (targetId == null) {
        final seasonNum = parentNum ?? 1;
        targetId = (epSeasonId != null && epSeasonId.isNotEmpty)
            ? epSeasonId
            : 'synthetic-season-$seasonNum';
        resolvedSeasons.add(
          JellyfinItem(
            id: targetId,
            name: '',
            type: 'Season',
            indexNumber: seasonNum,
            seriesId: seriesId,
          ),
        );
        seasonIdByNorm[_normalizeId(targetId)] = targetId;
        seasonIdByNumber.putIfAbsent(seasonNum, () => targetId!);
      }
      (grouped[targetId] ??= []).add(ep);
    }

    for (final list in grouped.values) {
      list.sort((a, b) => (a.indexNumber ?? 0).compareTo(b.indexNumber ?? 0));
    }

    return (seasons: resolvedSeasons, episodesBySeason: grouped);
  }

  /// Fetches ordered playback parts (`[item, ...additionalParts]`) for any playable item.
  Future<List<JellyfinItem>> resolvePlayableParts(JellyfinItem item) async {
    final server = _auth.activeServer;
    if (server == null) return [item];
    var resolved = item;
    if (resolved.mediaSources.isEmpty) {
      resolved = await _auth.client.getItemDetail(server, item.id);
    }
    if (resolved.partCount <= 1) return [resolved];
    final extra = await _auth.client.getAdditionalParts(server, resolved.id);
    return [resolved, ...extra];
  }

  Future<JellyfinItem> togglePlayed(JellyfinItem item) async {
    final server = _auth.activeServer;
    if (server == null) return item;
    final serverKey = _loadedServerKey;
    final nextPlayed = !item.userData.played;
    final updated = item.copyWith(
      userData: item.userData.copyWith(
        played: nextPlayed,
        playedPercentage: nextPlayed ? 100.0 : 0.0,
        playbackPositionTicks: nextPlayed
            ? 0
            : item.userData.playbackPositionTicks,
      ),
    );
    _updateCachedItem(updated);
    try {
      await _auth.client.setPlayed(server, item.id, played: nextPlayed);
      return updated;
    } on JellyfinApiException {
      if (!_disposed && _loadedServerKey == serverKey) {
        _updateCachedItem(item);
      }
      rethrow;
    }
  }

  Future<JellyfinItem> toggleFavorite(JellyfinItem item) async {
    final server = _auth.activeServer;
    if (server == null) return item;
    final serverKey = _loadedServerKey;
    final nextFavorite = !item.userData.isFavorite;
    final updated = item.copyWith(
      userData: item.userData.copyWith(isFavorite: nextFavorite),
    );
    _updateCachedItem(updated);
    try {
      await _auth.client.setFavorite(server, item.id, favorite: nextFavorite);
      return updated;
    } on JellyfinApiException {
      if (!_disposed && _loadedServerKey == serverKey) {
        _updateCachedItem(item);
      }
      rethrow;
    }
  }

  void _updateCachedItem(JellyfinItem updated) {
    if (_disposed) return;
    _heroItems = _replaceInList(_heroItems, updated);
    _resumeItems = _replaceInList(_resumeItems, updated);
    _nextUpItems = _replaceInList(_nextUpItems, updated);
    _gridItems = _replaceInList(_gridItems, updated);
    _latestByView = {
      for (final entry in _latestByView.entries)
        entry.key: _replaceInList(entry.value, updated),
    };
    notifyListeners();
  }

  static List<JellyfinItem> _replaceInList(
    List<JellyfinItem> list,
    JellyfinItem updated,
  ) {
    var changed = false;
    final out = [
      for (final item in list)
        if (item.id == updated.id)
          () {
            changed = true;
            return updated;
          }()
        else
          item,
    ];
    return changed ? out : list;
  }

  String? _apiFilters({bool forceFavorite = false}) {
    final tokens = <String>[
      if (_filter == LibraryFilter.unwatched) 'IsUnplayed',
      if (_filter == LibraryFilter.watched) 'IsPlayed',
      if (_filter == LibraryFilter.favorite || forceFavorite) 'IsFavorite',
    ];
    if (tokens.isEmpty) return null;
    return tokens.join(',');
  }

  static String? _includeTypesForView(JellyfinView? view) {
    if (view == null) return 'Movie,Series,BoxSet,Video,MusicVideo';
    return switch (view.collectionType.toLowerCase()) {
      'movies' => 'Movie',
      'tvshows' => 'Series',
      'boxsets' => 'BoxSet',
      'musicvideos' => 'MusicVideo,Video',
      _ => 'Movie,Series,BoxSet,Video',
    };
  }

  static bool _isSupportedCollection(String collectionType) {
    final lower = collectionType.toLowerCase();
    return lower != 'playlists' && lower != 'livetv';
  }

  static List<JellyfinItem> _buildHeroItems({
    required List<JellyfinItem> resume,
    required Map<String, List<JellyfinItem>> latestByView,
  }) {
    final seen = <String>{};
    final out = <JellyfinItem>[];
    void addCandidate(JellyfinItem item) {
      if (out.length >= 5) return;
      if (!seen.add(item.id)) return;
      if (!item.hasBackdropImage && !item.hasPrimaryImage) return;
      out.add(item);
    }

    for (final item in resume) {
      addCandidate(item);
    }
    for (final list in latestByView.values) {
      for (final item in list) {
        addCandidate(item);
      }
    }
    return out;
  }

  @override
  void dispose() {
    _disposed = true;
    _homeEpoch++;
    _gridEpoch++;
    _genresEpoch++;
    _searchDebounce?.cancel();
    _auth.removeListener(_onAuthChanged);
    super.dispose();
  }
}
