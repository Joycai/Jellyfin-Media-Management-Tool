import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:http/http.dart' as http;

import '../../l10n/app_localizations.dart';
import 'jellyfin_models.dart';

enum JellyfinErrorKind {
  invalidUrl,
  unauthorized,
  notFound,
  serverError,
  timeout,
  tls,
  network,
  invalidResponse,
  cancelled,
}

/// Sanitized API error that never exposes server URLs, query parameters, or tokens.
class JellyfinApiException implements Exception {
  final JellyfinErrorKind kind;
  final int? statusCode;

  const JellyfinApiException(this.kind, {this.statusCode});

  String localizedMessage(AppLocalizations l10n) => switch (kind) {
    JellyfinErrorKind.invalidUrl => l10n.jfErrInvalidUrl,
    JellyfinErrorKind.unauthorized => l10n.jfErrUnauthorized,
    JellyfinErrorKind.notFound => l10n.jfErrNotFound,
    JellyfinErrorKind.serverError => l10n.jfErrServerError(statusCode ?? 500),
    JellyfinErrorKind.timeout => l10n.jfErrTimeout,
    JellyfinErrorKind.tls => l10n.jfErrTls,
    JellyfinErrorKind.network => l10n.jfErrNetwork,
    JellyfinErrorKind.invalidResponse => l10n.jfErrInvalidResponse,
    JellyfinErrorKind.cancelled => l10n.cancel,
  };

  @override
  String toString() => 'JellyfinApiException($kind, statusCode: $statusCode)';
}

/// Normalizes a user-entered Jellyfin server URL.
///
/// Strips trailing slashes, validates scheme/host, and rejects non-HTTP(S) schemes.
/// If the user omits a scheme, `http://` is assumed so LAN/local inputs connect
/// without extra typing while keeping HTTPS explicit when provided.
String normalizeJellyfinBaseUrl(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    throw const JellyfinApiException(JellyfinErrorKind.invalidUrl);
  }
  final withScheme = trimmed.contains('://') ? trimmed : 'http://$trimmed';
  final uri = Uri.tryParse(withScheme);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.trim().isEmpty) {
    throw const JellyfinApiException(JellyfinErrorKind.invalidUrl);
  }
  final path = uri.path.replaceAll(RegExp(r'/+$'), '');
  return Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    path: path,
  ).toString();
}

/// Pure HTTP client for an already-running Jellyfin server.
class JellyfinClient {
  static const String clientName = 'Jellyfin Media Management Tool';
  static const String clientVersion = '1.4.0';

  static const Duration probeTimeout = Duration(seconds: 8);
  static const Duration defaultTimeout = Duration(seconds: 15);

  static const String _itemFields =
      'Overview,Genres,Studios,Taglines,People,Chapters,MediaSources,'
      'MediaStreams,OriginalTitle,Path,ParentId';

  final http.Client _http;
  final bool _ownsHttpClient;
  final String Function() _deviceIdProvider;
  final String? _deviceName;

  JellyfinClient({
    http.Client? httpClient,
    required this._deviceIdProvider,
    this._deviceName,
  }) : _http = httpClient ?? http.Client(),
       _ownsHttpClient = httpClient == null;

  void close() {
    if (_ownsHttpClient) {
      _http.close();
    }
  }

  String get _resolvedDeviceName =>
      _deviceName ?? defaultTargetPlatform.name.toUpperCase();

  /// Builds the required Jellyfin `Authorization: MediaBrowser ...` header.
  String buildAuthHeader({String? token}) {
    final deviceId = _escapeHeaderValue(_deviceIdProvider());
    final device = _escapeHeaderValue(_resolvedDeviceName);
    final client = _escapeHeaderValue(clientName);
    final version = _escapeHeaderValue(clientVersion);
    final buffer = StringBuffer(
      'MediaBrowser Client="$client", Device="$device", '
      'DeviceId="$deviceId", Version="$version"',
    );
    if (token != null && token.isNotEmpty) {
      buffer.write(', Token="${_escapeHeaderValue(token)}"');
    }
    return buffer.toString();
  }

  Map<String, String> authHeaders({String? token, bool jsonBody = false}) => {
    'Authorization': buildAuthHeader(token: token),
    'Accept': 'application/json',
    if (jsonBody) 'Content-Type': 'application/json; charset=utf-8',
  };

  Map<String, String> imageHeaders(JellyfinServerProfile server) => {
    'Authorization': buildAuthHeader(token: server.accessToken),
  };

  // ── Probe & Authentication ───────────────────────────────────────────────

  Future<JellyfinPublicSystemInfo> getPublicSystemInfo(String baseUrl) async {
    final normalized = normalizeJellyfinBaseUrl(baseUrl);
    final json = await _getJson(
      '$normalized/System/Info/Public',
      timeout: probeTimeout,
    );
    return JellyfinPublicSystemInfo.fromJson(_requireMap(json));
  }

  Future<bool> isQuickConnectEnabled(String baseUrl) async {
    final normalized = normalizeJellyfinBaseUrl(baseUrl);
    try {
      final res = await _send(
        'GET',
        Uri.parse('$normalized/QuickConnect/Enabled'),
        timeout: probeTimeout,
      );
      if (res.statusCode == 200) {
        try {
          final decoded = jsonDecode(res.body);
          return decoded == true;
        } on FormatException {
          return false;
        }
      }
      return false;
    } on JellyfinApiException {
      return false;
    }
  }

  Future<JellyfinQuickConnectState> initiateQuickConnect(String baseUrl) async {
    final normalized = normalizeJellyfinBaseUrl(baseUrl);
    final json = await _postJson(
      '$normalized/QuickConnect/Initiate',
      timeout: probeTimeout,
    );
    return JellyfinQuickConnectState.fromJson(_requireMap(json));
  }

  Future<JellyfinQuickConnectState> checkQuickConnect(
    String baseUrl,
    String secret,
  ) async {
    final normalized = normalizeJellyfinBaseUrl(baseUrl);
    final uri = Uri.parse('$normalized/QuickConnect/Connect')
        .replace(queryParameters: {'secret': secret});
    final json = await _getJsonUri(uri, timeout: probeTimeout);
    return JellyfinQuickConnectState.fromJson(_requireMap(json));
  }

  Future<JellyfinAuthResult> authenticateWithQuickConnect(
    String baseUrl,
    String secret,
  ) async {
    final normalized = normalizeJellyfinBaseUrl(baseUrl);
    final json = await _postJson(
      '$normalized/Users/AuthenticateWithQuickConnect',
      body: {'Secret': secret},
    );
    return JellyfinAuthResult.fromJson(_requireMap(json));
  }

  Future<JellyfinAuthResult> authenticateByName(
    String baseUrl, {
    required String username,
    required String password,
  }) async {
    final normalized = normalizeJellyfinBaseUrl(baseUrl);
    final json = await _postJson(
      '$normalized/Users/AuthenticateByName',
      body: {'Username': username, 'Pw': password},
    );
    return JellyfinAuthResult.fromJson(_requireMap(json));
  }

  Future<JellyfinUser> getCurrentUser(JellyfinServerProfile server) async {
    final json = await _getJson(
      '${server.baseUrl}/Users/Me',
      token: server.accessToken,
      timeout: probeTimeout,
    );
    return JellyfinUser.fromJson(_requireMap(json));
  }

  Future<void> logout(JellyfinServerProfile server) async {
    try {
      await _send(
        'POST',
        Uri.parse('${server.baseUrl}/Sessions/Logout'),
        token: server.accessToken,
        timeout: probeTimeout,
      );
    } on JellyfinApiException {
      // Logout cleanup must continue locally even if the server already dropped
      // the session or is temporarily unreachable.
    }
  }

  // ── Library & Browsing ───────────────────────────────────────────────────

  Future<List<JellyfinView>> getUserViews(JellyfinServerProfile server) async {
    final json = await _getJson(
      '${server.baseUrl}/Users/${server.userId}/Views',
      token: server.accessToken,
    );
    final map = _requireMap(json);
    final items = (map['Items'] as List<dynamic>?) ?? const [];
    return [
      for (final raw in items)
        if (raw is Map<String, dynamic>) JellyfinView.fromJson(raw),
    ];
  }

  Future<List<JellyfinItem>> getResumeItems(
    JellyfinServerProfile server, {
    int limit = 16,
  }) async {
    final uri =
        Uri.parse('${server.baseUrl}/Users/${server.userId}/Items/Resume')
            .replace(
              queryParameters: {
                'Limit': '$limit',
                'Recursive': 'true',
                'Fields': _itemFields,
                'MediaTypes': 'Video',
                'EnableImageTypes': 'Primary,Backdrop,Thumb',
              },
            );
    final json = await _getJsonUri(uri, token: server.accessToken);
    return JellyfinItemsPage.fromJson(_requireMap(json)).items;
  }

  Future<List<JellyfinItem>> getNextUp(
    JellyfinServerProfile server, {
    int limit = 16,
  }) async {
    final uri = Uri.parse('${server.baseUrl}/Shows/NextUp').replace(
      queryParameters: {
        'UserId': server.userId,
        'Limit': '$limit',
        'Fields': _itemFields,
        'EnableImageTypes': 'Primary,Backdrop,Thumb',
      },
    );
    final json = await _getJsonUri(uri, token: server.accessToken);
    return JellyfinItemsPage.fromJson(_requireMap(json)).items;
  }

  Future<List<JellyfinItem>> getLatestItems(
    JellyfinServerProfile server, {
    String? parentId,
    int limit = 16,
  }) async {
    final uri =
        Uri.parse(
          '${server.baseUrl}/Users/${server.userId}/Items/Latest',
        ).replace(
          queryParameters: {
            'Limit': '$limit',
            if (parentId != null && parentId.isNotEmpty) 'ParentId': parentId,
            'Fields': _itemFields,
            'IncludeItemTypes': 'Movie,Series,MusicVideo,Video',
            'EnableImageTypes': 'Primary,Backdrop,Thumb',
          },
        );
    final json = await _getJsonUri(uri, token: server.accessToken);
    if (json is List<dynamic>) {
      return [
        for (final raw in json)
          if (raw is Map<String, dynamic>) JellyfinItem.fromJson(raw),
      ];
    }
    return JellyfinItemsPage.fromJson(_requireMap(json)).items;
  }

  Future<JellyfinItemsPage> getItems(
    JellyfinServerProfile server, {
    String? parentId,
    String? searchTerm,
    String? includeItemTypes,
    String sortBy = 'SortName',
    String sortOrder = 'Ascending',
    String? filters,
    String? genre,
    bool? isFavorite,
    int startIndex = 0,
    int limit = 60,
    bool recursive = true,
  }) async {
    final query = <String, String>{
      'StartIndex': '$startIndex',
      'Limit': '$limit',
      'Recursive': recursive ? 'true' : 'false',
      'SortBy': sortBy,
      'SortOrder': sortOrder,
      'Fields': _itemFields,
      'EnableImageTypes': 'Primary,Backdrop,Thumb',
      if (parentId != null && parentId.isNotEmpty) 'ParentId': parentId,
      if (searchTerm != null && searchTerm.trim().isNotEmpty)
        'SearchTerm': searchTerm.trim(),
      if (includeItemTypes != null && includeItemTypes.isNotEmpty)
        'IncludeItemTypes': includeItemTypes,
      if (filters != null && filters.isNotEmpty) 'Filters': filters,
      if (genre != null && genre.isNotEmpty) 'Genres': genre,
      if (isFavorite != null) 'IsFavorite': isFavorite ? 'true' : 'false',
    };
    final uri = Uri.parse('${server.baseUrl}/Users/${server.userId}/Items')
        .replace(queryParameters: query);
    final json = await _getJsonUri(uri, token: server.accessToken);
    return JellyfinItemsPage.fromJson(_requireMap(json));
  }

  Future<List<String>> getGenres(
    JellyfinServerProfile server, {
    String? parentId,
  }) async {
    final uri = Uri.parse('${server.baseUrl}/Genres').replace(
      queryParameters: {
        'UserId': server.userId,
        'SortBy': 'SortName',
        'SortOrder': 'Ascending',
        'Recursive': 'true',
        if (parentId != null && parentId.isNotEmpty) 'ParentId': parentId,
      },
    );
    final json = await _getJsonUri(uri, token: server.accessToken);
    final page = JellyfinItemsPage.fromJson(_requireMap(json));
    return page.items
        .map((e) => e.name)
        .where((n) => n.isNotEmpty)
        .toList(growable: false);
  }

  // ── Item Detail & Organization (Parts, Seasons, Episodes, Specials) ──────

  Future<JellyfinItem> getItemDetail(
    JellyfinServerProfile server,
    String itemId,
  ) async {
    final uri = Uri.parse(
      '${server.baseUrl}/Users/${server.userId}/Items/$itemId',
    ).replace(queryParameters: {'Fields': _itemFields});
    final json = await _getJsonUri(uri, token: server.accessToken);
    return JellyfinItem.fromJson(_requireMap(json));
  }

  Future<List<JellyfinItem>> getAdditionalParts(
    JellyfinServerProfile server,
    String itemId,
  ) async {
    final uri = Uri.parse('${server.baseUrl}/Videos/$itemId/AdditionalParts')
        .replace(
          queryParameters: {'UserId': server.userId, 'Fields': _itemFields},
        );
    final json = await _getJsonUri(uri, token: server.accessToken);
    return JellyfinItemsPage.fromJson(_requireMap(json)).items;
  }

  Future<List<JellyfinItem>> getSeasons(
    JellyfinServerProfile server,
    String seriesId,
  ) async {
    final uri = Uri.parse('${server.baseUrl}/Shows/$seriesId/Seasons').replace(
      queryParameters: {
        'UserId': server.userId,
        'Fields': _itemFields,
        'EnableUserData': 'true',
        'EnableImageTypes': 'Primary,Backdrop,Thumb',
      },
    );
    final json = await _getJsonUri(uri, token: server.accessToken);
    return JellyfinItemsPage.fromJson(_requireMap(json)).items;
  }

  Future<List<JellyfinItem>> getEpisodes(
    JellyfinServerProfile server,
    String seriesId, {
    String? seasonId,
  }) async {
    final uri = Uri.parse('${server.baseUrl}/Shows/$seriesId/Episodes').replace(
      queryParameters: {
        'UserId': server.userId,
        if (seasonId != null && seasonId.isNotEmpty) 'SeasonId': seasonId,
        'Fields': _itemFields,
        'EnableUserData': 'true',
        'EnableImageTypes': 'Primary,Backdrop,Thumb',
      },
    );
    final json = await _getJsonUri(uri, token: server.accessToken);
    return JellyfinItemsPage.fromJson(_requireMap(json)).items;
  }

  Future<List<JellyfinItem>> getSpecialFeatures(
    JellyfinServerProfile server,
    String itemId,
  ) async {
    final uri = Uri.parse(
      '${server.baseUrl}/Users/${server.userId}/Items/$itemId/SpecialFeatures',
    ).replace(queryParameters: {'Fields': _itemFields});
    final json = await _getJsonUri(uri, token: server.accessToken);
    if (json is List<dynamic>) {
      return [
        for (final raw in json)
          if (raw is Map<String, dynamic>) JellyfinItem.fromJson(raw),
      ];
    }
    return JellyfinItemsPage.fromJson(_requireMap(json)).items;
  }

  Future<List<JellyfinItem>> getSimilarItems(
    JellyfinServerProfile server,
    String itemId, {
    int limit = 12,
  }) async {
    final uri = Uri.parse('${server.baseUrl}/Items/$itemId/Similar').replace(
      queryParameters: {
        'UserId': server.userId,
        'Limit': '$limit',
        'Fields': _itemFields,
      },
    );
    final json = await _getJsonUri(uri, token: server.accessToken);
    return JellyfinItemsPage.fromJson(_requireMap(json)).items;
  }

  // ── User State Mutations (Played / Favorite) ─────────────────────────────

  Future<void> setPlayed(
    JellyfinServerProfile server,
    String itemId, {
    required bool played,
  }) async {
    final uri = Uri.parse(
      '${server.baseUrl}/Users/${server.userId}/PlayedItems/$itemId',
    );
    await _send(played ? 'POST' : 'DELETE', uri, token: server.accessToken);
  }

  Future<void> setFavorite(
    JellyfinServerProfile server,
    String itemId, {
    required bool favorite,
  }) async {
    final uri = Uri.parse(
      '${server.baseUrl}/Users/${server.userId}/FavoriteItems/$itemId',
    );
    await _send(favorite ? 'POST' : 'DELETE', uri, token: server.accessToken);
  }

  // ── Playback & Session Reporting ─────────────────────────────────────────

  Future<JellyfinPlaybackInfo> getPlaybackInfo(
    JellyfinServerProfile server,
    String itemId, {
    String? mediaSourceId,
    int? startTimeTicks,
    int? audioStreamIndex,
    int? subtitleStreamIndex,
    required int maxStreamingBitrate,
    required Map<String, dynamic> deviceProfile,
    bool enableDirectPlay = false,
    bool enableDirectStream = false,
    bool enableTranscoding = true,
  }) async {
    final body = <String, dynamic>{
      'UserId': server.userId,
      'MaxStreamingBitrate': maxStreamingBitrate,
      if (mediaSourceId != null && mediaSourceId.isNotEmpty)
        'MediaSourceId': mediaSourceId,
      if (startTimeTicks != null && startTimeTicks > 0)
        'StartTimeTicks': startTimeTicks,
      'AudioStreamIndex': ?audioStreamIndex,
      'SubtitleStreamIndex': ?subtitleStreamIndex,
      'EnableDirectPlay': enableDirectPlay,
      'EnableDirectStream': enableDirectStream,
      'EnableTranscoding': enableTranscoding,
      'AllowVideoStreamCopy': true,
      'AllowAudioStreamCopy': true,
      'DeviceProfile': deviceProfile,
    };
    final json = await _postJson(
      '${server.baseUrl}/Items/$itemId/PlaybackInfo',
      token: server.accessToken,
      body: body,
    );
    return JellyfinPlaybackInfo.fromJson(_requireMap(json));
  }

  Future<void> reportPlaybackStart(
    JellyfinServerProfile server, {
    required String itemId,
    required String mediaSourceId,
    required String playSessionId,
    int positionTicks = 0,
    int? audioStreamIndex,
    int? subtitleStreamIndex,
    String playMethod = 'Transcode',
  }) async {
    await _postJsonVoid(
      '${server.baseUrl}/Sessions/Playing',
      token: server.accessToken,
      body: {
        'ItemId': itemId,
        'MediaSourceId': mediaSourceId,
        'PlaySessionId': playSessionId,
        'PositionTicks': positionTicks,
        'AudioStreamIndex': ?audioStreamIndex,
        'SubtitleStreamIndex': ?subtitleStreamIndex,
        'PlayMethod': playMethod,
        'CanSeek': true,
      },
    );
  }

  Future<void> reportPlaybackProgress(
    JellyfinServerProfile server, {
    required String itemId,
    required String mediaSourceId,
    required String playSessionId,
    required int positionTicks,
    required bool isPaused,
    int? audioStreamIndex,
    int? subtitleStreamIndex,
    String playMethod = 'Transcode',
  }) async {
    await _postJsonVoid(
      '${server.baseUrl}/Sessions/Playing/Progress',
      token: server.accessToken,
      body: {
        'ItemId': itemId,
        'MediaSourceId': mediaSourceId,
        'PlaySessionId': playSessionId,
        'PositionTicks': positionTicks,
        'IsPaused': isPaused,
        'AudioStreamIndex': ?audioStreamIndex,
        'SubtitleStreamIndex': ?subtitleStreamIndex,
        'PlayMethod': playMethod,
        'CanSeek': true,
      },
    );
  }

  Future<void> reportPlaybackStopped(
    JellyfinServerProfile server, {
    required String itemId,
    required String mediaSourceId,
    required String playSessionId,
    required int positionTicks,
  }) async {
    await _postJsonVoid(
      '${server.baseUrl}/Sessions/Playing/Stopped',
      token: server.accessToken,
      body: {
        'ItemId': itemId,
        'MediaSourceId': mediaSourceId,
        'PlaySessionId': playSessionId,
        'PositionTicks': positionTicks,
      },
    );
  }

  Future<void> stopActiveEncodings(
    JellyfinServerProfile server, {
    String? playSessionId,
  }) async {
    final uri = Uri.parse('${server.baseUrl}/Videos/ActiveEncodings').replace(
      queryParameters: {
        'deviceId': _deviceIdProvider(),
        if (playSessionId != null && playSessionId.isNotEmpty)
          'playSessionId': playSessionId,
      },
    );
    try {
      await _send(
        'DELETE',
        uri,
        token: server.accessToken,
        timeout: probeTimeout,
      );
    } on JellyfinApiException {
      // Best-effort server FFmpeg cleanup; do not throw during player dispose.
    }
  }

  // ── URL Builders ─────────────────────────────────────────────────────────

  String imageUrl(
    JellyfinServerProfile server, {
    required String itemId,
    String imageType = 'Primary',
    int maxWidth = 400,
    int quality = 85,
    String? tag,
  }) {
    final uri = Uri.parse('${server.baseUrl}/Items/$itemId/Images/$imageType')
        .replace(
          queryParameters: {
            'maxWidth': '$maxWidth',
            'quality': '$quality',
            if (tag != null && tag.isNotEmpty) 'tag': tag,
          },
        );
    return uri.toString();
  }

  String resolveServerUrl(JellyfinServerProfile server, String pathOrUrl) {
    final trimmed = pathOrUrl.trim();
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    final normalizedPath = trimmed.startsWith('/') ? trimmed : '/$trimmed';
    return '${server.baseUrl}$normalizedPath';
  }

  String directStreamUrl(
    JellyfinServerProfile server, {
    required String itemId,
    required String mediaSourceId,
    String? eTag,
    String? playSessionId,
  }) {
    final uri = Uri.parse('${server.baseUrl}/Videos/$itemId/stream').replace(
      queryParameters: {
        'Static': 'true',
        'MediaSourceId': mediaSourceId,
        'DeviceId': _deviceIdProvider(),
        if (eTag != null && eTag.isNotEmpty) 'Tag': eTag,
        if (playSessionId != null && playSessionId.isNotEmpty)
          'PlaySessionId': playSessionId,
      },
    );
    return uri.toString();
  }

  String subtitleUrl(
    JellyfinServerProfile server, {
    required String itemId,
    required String mediaSourceId,
    required JellyfinMediaStream stream,
  }) {
    if (stream.deliveryUrl != null && stream.deliveryUrl!.isNotEmpty) {
      return resolveServerUrl(server, stream.deliveryUrl!);
    }
    final ext = stream.externalSubtitleFormat;
    return '${server.baseUrl}/Videos/$itemId/$mediaSourceId/Subtitles/'
        '${stream.index}/Stream.$ext';
  }

  // ── Transport Internals ──────────────────────────────────────────────────

  Future<Object?> _getJson(
    String url, {
    String? token,
    Duration timeout = defaultTimeout,
  }) => _getJsonUri(Uri.parse(url), token: token, timeout: timeout);

  Future<Object?> _getJsonUri(
    Uri uri, {
    String? token,
    Duration timeout = defaultTimeout,
  }) async {
    final res = await _send('GET', uri, token: token, timeout: timeout);
    if (res.body.trim().isEmpty) return const <String, dynamic>{};
    try {
      return jsonDecode(utf8.decode(res.bodyBytes));
    } on FormatException {
      throw const JellyfinApiException(JellyfinErrorKind.invalidResponse);
    }
  }

  Future<Object?> _postJson(
    String url, {
    String? token,
    Map<String, dynamic>? body,
    Duration timeout = defaultTimeout,
  }) async {
    final res = await _send(
      'POST',
      Uri.parse(url),
      token: token,
      body: body == null ? null : jsonEncode(body),
      timeout: timeout,
    );
    if (res.body.trim().isEmpty) return const <String, dynamic>{};
    try {
      return jsonDecode(utf8.decode(res.bodyBytes));
    } on FormatException {
      throw const JellyfinApiException(JellyfinErrorKind.invalidResponse);
    }
  }

  Future<void> _postJsonVoid(
    String url, {
    String? token,
    Map<String, dynamic>? body,
    Duration timeout = probeTimeout,
  }) async {
    try {
      await _send(
        'POST',
        Uri.parse(url),
        token: token,
        body: body == null ? null : jsonEncode(body),
        timeout: timeout,
      );
    } on JellyfinApiException {
      // Heartbeats and stop signals are best-effort and must not disrupt UI.
    }
  }

  Future<http.Response> _send(
    String method,
    Uri uri, {
    String? token,
    String? body,
    Duration timeout = defaultTimeout,
  }) async {
    final req = http.Request(method, uri);
    req.headers.addAll(authHeaders(token: token, jsonBody: body != null));
    if (body != null) {
      req.body = body;
    }

    try {
      final streamed = await _http.send(req).timeout(timeout);
      final response = await http.Response.fromStream(streamed)
          .timeout(timeout);
      _checkStatus(response.statusCode);
      return response;
    } on JellyfinApiException {
      rethrow;
    } on TimeoutException {
      throw const JellyfinApiException(JellyfinErrorKind.timeout);
    } on HandshakeException {
      throw const JellyfinApiException(JellyfinErrorKind.tls);
    } on TlsException {
      throw const JellyfinApiException(JellyfinErrorKind.tls);
    } on SocketException {
      throw const JellyfinApiException(JellyfinErrorKind.network);
    } on http.ClientException {
      throw const JellyfinApiException(JellyfinErrorKind.network);
    } on FormatException {
      throw const JellyfinApiException(JellyfinErrorKind.invalidResponse);
    }
  }

  void _checkStatus(int status) {
    if (status >= 200 && status < 300) return;
    if (status == 401 || status == 403) {
      throw JellyfinApiException(
        JellyfinErrorKind.unauthorized,
        statusCode: status,
      );
    }
    if (status == 404) {
      throw JellyfinApiException(
        JellyfinErrorKind.notFound,
        statusCode: status,
      );
    }
    throw JellyfinApiException(
      JellyfinErrorKind.serverError,
      statusCode: status,
    );
  }

  Map<String, dynamic> _requireMap(Object? value) {
    if (value is Map<String, dynamic>) return value;
    throw const JellyfinApiException(JellyfinErrorKind.invalidResponse);
  }

  static String _escapeHeaderValue(String value) =>
      value.replaceAll('"', '\\"');
}
