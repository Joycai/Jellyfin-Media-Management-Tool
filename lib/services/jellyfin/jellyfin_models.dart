/// Hand-rolled JSON models and helpers for the Jellyfin Media Library client.
///
/// Follows repository convention: no codegen (`freezed`/`json_serializable`).
const int jellyfinTicksPerSecond = 10000000;

/// Converts Jellyfin 100-nanosecond ticks into a [Duration].
Duration ticksToDuration(int ticks) {
  if (ticks <= 0) return Duration.zero;
  return Duration(microseconds: ticks ~/ 10);
}

/// Converts a [Duration] into Jellyfin 100-nanosecond ticks.
int durationToTicks(Duration duration) {
  if (duration <= Duration.zero) return 0;
  return duration.inMicroseconds * 10;
}

/// Formats a playback duration as `H:MM:SS` or `MM:SS`.
String formatPlaybackDuration(Duration duration) {
  final totalSeconds = duration.inSeconds < 0 ? 0 : duration.inSeconds;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final mm = minutes.toString().padLeft(2, '0');
  final ss = seconds.toString().padLeft(2, '0');
  if (hours > 0) return '$hours:$mm:$ss';
  return '$minutes:$ss';
}

enum JellyfinDecodeMode {
  serverTranscode('serverTranscode'),
  localHardware('localHardware');

  final String wireValue;
  const JellyfinDecodeMode(this.wireValue);

  static JellyfinDecodeMode fromWire(String? value) {
    for (final mode in JellyfinDecodeMode.values) {
      if (mode.wireValue == value) return mode;
    }
    return JellyfinDecodeMode.localHardware;
  }
}

class JellyfinPlaybackPrefs {
  final JellyfinDecodeMode decodeMode;
  final int maxStreamingBitrate;
  final bool autoPlayNextEpisode;
  final bool autoPlayNextPart;

  const JellyfinPlaybackPrefs({
    this.decodeMode = JellyfinDecodeMode.localHardware,
    this.maxStreamingBitrate = 20000000,
    this.autoPlayNextEpisode = true,
    this.autoPlayNextPart = true,
  });

  factory JellyfinPlaybackPrefs.fromJson(Map<String, dynamic> json) {
    return JellyfinPlaybackPrefs(
      decodeMode: JellyfinDecodeMode.fromWire(json['decodeMode'] as String?),
      maxStreamingBitrate:
          (json['maxStreamingBitrate'] as num?)?.toInt() ?? 20000000,
      autoPlayNextEpisode: (json['autoPlayNextEpisode'] as bool?) ?? true,
      autoPlayNextPart: (json['autoPlayNextPart'] as bool?) ?? true,
    );
  }

  Map<String, dynamic> toJson() => {
    'decodeMode': decodeMode.wireValue,
    'maxStreamingBitrate': maxStreamingBitrate,
    'autoPlayNextEpisode': autoPlayNextEpisode,
    'autoPlayNextPart': autoPlayNextPart,
  };

  JellyfinPlaybackPrefs copyWith({
    JellyfinDecodeMode? decodeMode,
    int? maxStreamingBitrate,
    bool? autoPlayNextEpisode,
    bool? autoPlayNextPart,
  }) => JellyfinPlaybackPrefs(
    decodeMode: decodeMode ?? this.decodeMode,
    maxStreamingBitrate: maxStreamingBitrate ?? this.maxStreamingBitrate,
    autoPlayNextEpisode: autoPlayNextEpisode ?? this.autoPlayNextEpisode,
    autoPlayNextPart: autoPlayNextPart ?? this.autoPlayNextPart,
  );

  @override
  bool operator ==(Object other) =>
      other is JellyfinPlaybackPrefs &&
      other.decodeMode == decodeMode &&
      other.maxStreamingBitrate == maxStreamingBitrate &&
      other.autoPlayNextEpisode == autoPlayNextEpisode &&
      other.autoPlayNextPart == autoPlayNextPart;

  @override
  int get hashCode => Object.hash(
    decodeMode,
    maxStreamingBitrate,
    autoPlayNextEpisode,
    autoPlayNextPart,
  );
}

class JellyfinServerProfile {
  final String id;
  final String serverId;
  final String name;
  final String baseUrl;
  final String userId;
  final String username;
  final String accessToken;
  final String serverVersion;
  final DateTime? lastConnectedAt;

  const JellyfinServerProfile({
    required this.id,
    required this.serverId,
    required this.name,
    required this.baseUrl,
    required this.userId,
    required this.username,
    required this.accessToken,
    this.serverVersion = '',
    this.lastConnectedAt,
  });

  bool get hasToken => accessToken.isNotEmpty && userId.isNotEmpty;

  factory JellyfinServerProfile.fromJson(Map<String, dynamic> json) {
    final rawDate = json['lastConnectedAt'] as String?;
    return JellyfinServerProfile(
      id: json['id'] as String? ?? '',
      serverId: json['serverId'] as String? ?? '',
      name: json['name'] as String? ?? '',
      baseUrl: json['baseUrl'] as String? ?? '',
      userId: json['userId'] as String? ?? '',
      username: json['username'] as String? ?? '',
      accessToken: json['accessToken'] as String? ?? '',
      serverVersion: json['serverVersion'] as String? ?? '',
      lastConnectedAt: rawDate == null ? null : DateTime.tryParse(rawDate),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'serverId': serverId,
    'name': name,
    'baseUrl': baseUrl,
    'userId': userId,
    'username': username,
    'accessToken': accessToken,
    'serverVersion': serverVersion,
    if (lastConnectedAt != null)
      'lastConnectedAt': lastConnectedAt!.toUtc().toIso8601String(),
  };

  JellyfinServerProfile copyWith({
    String? id,
    String? serverId,
    String? name,
    String? baseUrl,
    String? userId,
    String? username,
    String? accessToken,
    String? serverVersion,
    DateTime? lastConnectedAt,
  }) => JellyfinServerProfile(
    id: id ?? this.id,
    serverId: serverId ?? this.serverId,
    name: name ?? this.name,
    baseUrl: baseUrl ?? this.baseUrl,
    userId: userId ?? this.userId,
    username: username ?? this.username,
    accessToken: accessToken ?? this.accessToken,
    serverVersion: serverVersion ?? this.serverVersion,
    lastConnectedAt: lastConnectedAt ?? this.lastConnectedAt,
  );
}

class JellyfinPublicSystemInfo {
  final String id;
  final String serverName;
  final String version;
  final bool startupWizardCompleted;

  const JellyfinPublicSystemInfo({
    required this.id,
    required this.serverName,
    required this.version,
    this.startupWizardCompleted = true,
  });

  factory JellyfinPublicSystemInfo.fromJson(Map<String, dynamic> json) {
    final rawWizard =
        json['StartupWizardCompleted'] ?? json['startupWizardCompleted'];
    return JellyfinPublicSystemInfo(
      id: (json['Id'] ?? json['id'] ?? '').toString(),
      serverName: (json['ServerName'] ?? json['serverName'] ?? 'Jellyfin')
          .toString(),
      version: (json['Version'] ?? json['version'] ?? '').toString(),
      startupWizardCompleted: rawWizard is bool ? rawWizard : true,
    );
  }
}

class JellyfinQuickConnectState {
  final String secret;
  final String code;
  final bool authenticated;
  final DateTime? dateAdded;

  const JellyfinQuickConnectState({
    required this.secret,
    required this.code,
    this.authenticated = false,
    this.dateAdded,
  });

  factory JellyfinQuickConnectState.fromJson(Map<String, dynamic> json) {
    final rawDate = json['DateAdded'] ?? json['dateAdded'];
    final rawAuth = json['Authenticated'] ?? json['authenticated'];
    return JellyfinQuickConnectState(
      secret: (json['Secret'] ?? json['secret'] ?? '').toString(),
      code: (json['Code'] ?? json['code'] ?? '').toString(),
      authenticated: rawAuth is bool ? rawAuth : false,
      dateAdded: rawDate is String ? DateTime.tryParse(rawDate) : null,
    );
  }
}

class JellyfinUser {
  final String id;
  final String name;
  final String? primaryImageTag;

  const JellyfinUser({
    required this.id,
    required this.name,
    this.primaryImageTag,
  });

  factory JellyfinUser.fromJson(Map<String, dynamic> json) {
    return JellyfinUser(
      id: (json['Id'] ?? json['id'] ?? '').toString(),
      name: (json['Name'] ?? json['name'] ?? '').toString(),
      primaryImageTag:
          (json['PrimaryImageTag'] ?? json['primaryImageTag']) as String?,
    );
  }
}

class JellyfinAuthResult {
  final String accessToken;
  final String serverId;
  final JellyfinUser user;

  const JellyfinAuthResult({
    required this.accessToken,
    required this.serverId,
    required this.user,
  });

  factory JellyfinAuthResult.fromJson(Map<String, dynamic> json) {
    final userMap = _asMap(json['User'] ?? json['user']);
    return JellyfinAuthResult(
      accessToken: (json['AccessToken'] ?? json['accessToken'] ?? '')
          .toString(),
      serverId: (json['ServerId'] ?? json['serverId'] ?? '').toString(),
      user: JellyfinUser.fromJson(userMap),
    );
  }
}

class JellyfinView {
  final String id;
  final String name;
  final String collectionType;
  final Map<String, String> imageTags;

  const JellyfinView({
    required this.id,
    required this.name,
    this.collectionType = 'mixed',
    this.imageTags = const {},
  });

  factory JellyfinView.fromJson(Map<String, dynamic> json) {
    return JellyfinView(
      id: (json['Id'] ?? '').toString(),
      name: (json['Name'] ?? '').toString(),
      collectionType: (json['CollectionType'] ?? 'mixed').toString(),
      imageTags: _stringMap(json['ImageTags']),
    );
  }
}

class JellyfinUserData {
  final int playbackPositionTicks;
  final double playedPercentage;
  final bool played;
  final bool isFavorite;
  final int? unplayedItemCount;

  const JellyfinUserData({
    this.playbackPositionTicks = 0,
    this.playedPercentage = 0,
    this.played = false,
    this.isFavorite = false,
    this.unplayedItemCount,
  });

  factory JellyfinUserData.fromJson(Map<String, dynamic> json) {
    return JellyfinUserData(
      playbackPositionTicks:
          (json['PlaybackPositionTicks'] as num?)?.toInt() ?? 0,
      playedPercentage: (json['PlayedPercentage'] as num?)?.toDouble() ?? 0.0,
      played: (json['Played'] as bool?) ?? false,
      isFavorite: (json['IsFavorite'] as bool?) ?? false,
      unplayedItemCount: (json['UnplayedItemCount'] as num?)?.toInt(),
    );
  }

  JellyfinUserData copyWith({
    int? playbackPositionTicks,
    double? playedPercentage,
    bool? played,
    bool? isFavorite,
    int? unplayedItemCount,
  }) => JellyfinUserData(
    playbackPositionTicks: playbackPositionTicks ?? this.playbackPositionTicks,
    playedPercentage: playedPercentage ?? this.playedPercentage,
    played: played ?? this.played,
    isFavorite: isFavorite ?? this.isFavorite,
    unplayedItemCount: unplayedItemCount ?? this.unplayedItemCount,
  );
}

enum JellyfinStreamType {
  video('Video'),
  audio('Audio'),
  subtitle('Subtitle'),
  unknown('Unknown');

  final String wireValue;
  const JellyfinStreamType(this.wireValue);

  static JellyfinStreamType fromWire(String? value) {
    for (final type in JellyfinStreamType.values) {
      if (type.wireValue.toLowerCase() == value?.toLowerCase()) return type;
    }
    return JellyfinStreamType.unknown;
  }
}

class JellyfinMediaStream {
  final int index;
  final JellyfinStreamType type;
  final String codec;
  final String displayTitle;
  final String? language;
  final String? title;
  final bool isDefault;
  final bool isForced;
  final bool isExternal;
  final String? deliveryMethod;
  final String? deliveryUrl;
  final int? width;
  final int? height;
  final String? videoRange;
  final String? videoRangeType;
  final int? channels;
  final String? channelLayout;

  const JellyfinMediaStream({
    required this.index,
    required this.type,
    this.codec = '',
    this.displayTitle = '',
    this.language,
    this.title,
    this.isDefault = false,
    this.isForced = false,
    this.isExternal = false,
    this.deliveryMethod,
    this.deliveryUrl,
    this.width,
    this.height,
    this.videoRange,
    this.videoRangeType,
    this.channels,
    this.channelLayout,
  });

  static const Set<String> _textSubCodecs = {
    'srt',
    'subrip',
    'vtt',
    'webvtt',
    'ass',
    'ssa',
    'smi',
    'sami',
    'mov_text',
    'tx3g',
    'ttml',
    'dfxp',
    'text',
  };

  static const Set<String> _bitmapSubCodecs = {
    'pgs',
    'pgssub',
    'hdmv_pgs_subtitle',
    'dvdsub',
    'dvd_subtitle',
    'vobsub',
    'dvbsub',
    'dvb_subtitle',
    'xsub',
  };

  bool get isBitmapSubtitleStream {
    if (type != JellyfinStreamType.subtitle) return false;
    final c = codec.toLowerCase();
    if (_bitmapSubCodecs.contains(c)) return true;
    return deliveryMethod?.toLowerCase() == 'encode';
  }

  bool get isTextSubtitleStream {
    if (type != JellyfinStreamType.subtitle) return false;
    if (isBitmapSubtitleStream) return false;
    final c = codec.toLowerCase();
    return _textSubCodecs.contains(c) ||
        deliveryMethod?.toLowerCase() == 'external' ||
        c.isEmpty;
  }

  /// Extension to request when loading an external text subtitle track.
  String get externalSubtitleFormat {
    final c = codec.toLowerCase();
    if (c == 'ass' || c == 'ssa') return c;
    return 'vtt';
  }

  String get resolutionLabel {
    final w = width ?? 0;
    final h = height ?? 0;
    if (w >= 3800 || h >= 2100) return '4K';
    if (w >= 1900 || h >= 1060) return '1080p';
    if (w >= 1260 || h >= 700) return '720p';
    if (h > 0) return '${h}p';
    return '';
  }

  String get readableTitle {
    if (displayTitle.trim().isNotEmpty) return displayTitle.trim();
    final parts = <String>[
      if (title != null && title!.trim().isNotEmpty) title!.trim(),
      if (language != null && language!.trim().isNotEmpty)
        language!.trim().toUpperCase(),
      if (codec.isNotEmpty) codec.toUpperCase(),
      if (channelLayout != null && channelLayout!.isNotEmpty) channelLayout!,
    ];
    return parts.isEmpty ? '#$index' : parts.join(' · ');
  }

  factory JellyfinMediaStream.fromJson(Map<String, dynamic> json) {
    return JellyfinMediaStream(
      index: (json['Index'] as num?)?.toInt() ?? 0,
      type: JellyfinStreamType.fromWire(json['Type'] as String?),
      codec: (json['Codec'] ?? '').toString(),
      displayTitle: (json['DisplayTitle'] ?? '').toString(),
      language: json['Language'] as String?,
      title: json['Title'] as String?,
      isDefault: (json['IsDefault'] as bool?) ?? false,
      isForced: (json['IsForced'] as bool?) ?? false,
      isExternal: (json['IsExternal'] as bool?) ?? false,
      deliveryMethod: json['DeliveryMethod'] as String?,
      deliveryUrl: json['DeliveryUrl'] as String?,
      width: (json['Width'] as num?)?.toInt(),
      height: (json['Height'] as num?)?.toInt(),
      videoRange: json['VideoRange'] as String?,
      videoRangeType: json['VideoRangeType'] as String?,
      channels: (json['Channels'] as num?)?.toInt(),
      channelLayout: json['ChannelLayout'] as String?,
    );
  }
}

class JellyfinMediaSource {
  final String id;
  final String name;
  final String? path;
  final String? container;
  final int? size;
  final int? bitrate;
  final int? runTimeTicks;
  final bool supportsDirectPlay;
  final bool supportsDirectStream;
  final bool supportsTranscoding;
  final String? eTag;
  final String? directStreamUrl;
  final String? transcodingUrl;
  final int? defaultAudioStreamIndex;
  final int? defaultSubtitleStreamIndex;
  final List<JellyfinMediaStream> mediaStreams;

  const JellyfinMediaSource({
    required this.id,
    this.name = '',
    this.path,
    this.container,
    this.size,
    this.bitrate,
    this.runTimeTicks,
    this.supportsDirectPlay = false,
    this.supportsDirectStream = false,
    this.supportsTranscoding = true,
    this.eTag,
    this.directStreamUrl,
    this.transcodingUrl,
    this.defaultAudioStreamIndex,
    this.defaultSubtitleStreamIndex,
    this.mediaStreams = const [],
  });

  List<JellyfinMediaStream> get videoStreams => mediaStreams
      .where((s) => s.type == JellyfinStreamType.video)
      .toList(growable: false);

  List<JellyfinMediaStream> get audioStreams => mediaStreams
      .where((s) => s.type == JellyfinStreamType.audio)
      .toList(growable: false);

  List<JellyfinMediaStream> get subtitleStreams => mediaStreams
      .where((s) => s.type == JellyfinStreamType.subtitle)
      .toList(growable: false);

  JellyfinMediaStream? get primaryVideo => videoStreams.firstOrNull;

  JellyfinMediaStream? get primaryAudio =>
      audioStreams
          .where((a) => a.index == defaultAudioStreamIndex)
          .firstOrNull ??
      audioStreams.where((a) => a.isDefault).firstOrNull ??
      audioStreams.firstOrNull;

  String get displayLabel {
    final video = primaryVideo;
    final parts = <String>[
      if (name.isNotEmpty) name,
      if (video != null && video.resolutionLabel.isNotEmpty)
        video.resolutionLabel,
      if (video != null && video.codec.isNotEmpty) video.codec.toUpperCase(),
      if (container != null && container!.isNotEmpty) container!.toUpperCase(),
    ];
    return parts.isEmpty ? id : parts.join(' · ');
  }

  factory JellyfinMediaSource.fromJson(Map<String, dynamic> json) {
    final rawStreams = (json['MediaStreams'] as List<dynamic>?) ?? const [];
    return JellyfinMediaSource(
      id: (json['Id'] ?? '').toString(),
      name: (json['Name'] ?? '').toString(),
      path: json['Path'] as String?,
      container: json['Container'] as String?,
      size: (json['Size'] as num?)?.toInt(),
      bitrate: (json['Bitrate'] as num?)?.toInt(),
      runTimeTicks: (json['RunTimeTicks'] as num?)?.toInt(),
      supportsDirectPlay: (json['SupportsDirectPlay'] as bool?) ?? false,
      supportsDirectStream: (json['SupportsDirectStream'] as bool?) ?? false,
      supportsTranscoding: (json['SupportsTranscoding'] as bool?) ?? true,
      eTag: json['ETag'] as String?,
      directStreamUrl: json['DirectStreamUrl'] as String?,
      transcodingUrl: json['TranscodingUrl'] as String?,
      defaultAudioStreamIndex: (json['DefaultAudioStreamIndex'] as num?)
          ?.toInt(),
      defaultSubtitleStreamIndex: (json['DefaultSubtitleStreamIndex'] as num?)
          ?.toInt(),
      mediaStreams: [
        for (final entry in rawStreams)
          if (entry is Map<String, dynamic>)
            JellyfinMediaStream.fromJson(entry),
      ],
    );
  }
}

class JellyfinChapter {
  final int startPositionTicks;
  final String name;
  final String? imageTag;

  const JellyfinChapter({
    required this.startPositionTicks,
    required this.name,
    this.imageTag,
  });

  Duration get startPosition => ticksToDuration(startPositionTicks);

  factory JellyfinChapter.fromJson(Map<String, dynamic> json) {
    return JellyfinChapter(
      startPositionTicks: (json['StartPositionTicks'] as num?)?.toInt() ?? 0,
      name: (json['Name'] ?? '').toString(),
      imageTag: json['ImageTag'] as String?,
    );
  }
}

class JellyfinPerson {
  final String id;
  final String name;
  final String? role;
  final String type;
  final String? primaryImageTag;

  const JellyfinPerson({
    required this.id,
    required this.name,
    this.role,
    this.type = '',
    this.primaryImageTag,
  });

  factory JellyfinPerson.fromJson(Map<String, dynamic> json) {
    return JellyfinPerson(
      id: (json['Id'] ?? '').toString(),
      name: (json['Name'] ?? '').toString(),
      role: json['Role'] as String?,
      type: (json['Type'] ?? '').toString(),
      primaryImageTag: json['PrimaryImageTag'] as String?,
    );
  }
}

class JellyfinItem {
  final String id;
  final String name;
  final String? originalTitle;
  final String type;
  final String? overview;
  final int? productionYear;
  final String? officialRating;
  final double? communityRating;
  final int? runTimeTicks;
  final List<String> genres;
  final List<String> studios;
  final List<String> taglines;
  final List<JellyfinPerson> people;
  final List<JellyfinChapter> chapters;
  final int partCount;
  final String? seriesId;
  final String? seriesName;
  final String? seasonId;
  final int? parentIndexNumber;
  final int? indexNumber;
  final JellyfinUserData userData;
  final Map<String, String> imageTags;
  final List<String> backdropImageTags;
  final String? parentBackdropItemId;
  final List<String> parentBackdropImageTags;
  final String? seriesPrimaryImageTag;
  final List<JellyfinMediaSource> mediaSources;

  const JellyfinItem({
    required this.id,
    required this.name,
    this.originalTitle,
    required this.type,
    this.overview,
    this.productionYear,
    this.officialRating,
    this.communityRating,
    this.runTimeTicks,
    this.genres = const [],
    this.studios = const [],
    this.taglines = const [],
    this.people = const [],
    this.chapters = const [],
    this.partCount = 1,
    this.seriesId,
    this.seriesName,
    this.seasonId,
    this.parentIndexNumber,
    this.indexNumber,
    this.userData = const JellyfinUserData(),
    this.imageTags = const {},
    this.backdropImageTags = const [],
    this.parentBackdropItemId,
    this.parentBackdropImageTags = const [],
    this.seriesPrimaryImageTag,
    this.mediaSources = const [],
  });

  bool get isSeries => type == 'Series';
  bool get isSeason => type == 'Season';
  bool get isEpisode => type == 'Episode';
  bool get isBoxSet => type == 'BoxSet';
  bool get isMovie => type == 'Movie';
  bool get isPlayable => !isSeries && !isSeason && !isBoxSet;

  bool get hasPrimaryImage => imageTags.containsKey('Primary');
  bool get hasThumbImage => imageTags.containsKey('Thumb');
  bool get hasBackdropImage =>
      backdropImageTags.isNotEmpty || parentBackdropImageTags.isNotEmpty;

  String? get effectiveBackdropItemId =>
      backdropImageTags.isNotEmpty ? id : parentBackdropItemId;

  String? get effectiveBackdropTag => backdropImageTags.isNotEmpty
      ? backdropImageTags.first
      : parentBackdropImageTags.firstOrNull;

  Duration get runtime => ticksToDuration(runTimeTicks ?? 0);
  Duration get resumePosition =>
      ticksToDuration(userData.playbackPositionTicks);

  /// Playback progress fraction normalized to `0..1`.
  double get resumeFraction {
    if (userData.playedPercentage > 0) {
      return (userData.playedPercentage / 100.0).clamp(0.0, 1.0);
    }
    final total = runTimeTicks ?? 0;
    if (total <= 0 || userData.playbackPositionTicks <= 0) return 0;
    return (userData.playbackPositionTicks / total).clamp(0.0, 1.0);
  }

  /// Formatted episode tag like `S02·E04` when indices are present.
  String? get episodeCode {
    if (!isEpisode) return null;
    final s = parentIndexNumber;
    final e = indexNumber;
    if (s == null && e == null) return null;
    final sPart = s == null ? '' : 'S${s.toString().padLeft(2, '0')}';
    final ePart = e == null ? '' : 'E${e.toString().padLeft(2, '0')}';
    if (sPart.isNotEmpty && ePart.isNotEmpty) return '$sPart·$ePart';
    return sPart.isNotEmpty ? sPart : ePart;
  }

  JellyfinItem copyWith({
    JellyfinUserData? userData,
    List<JellyfinMediaSource>? mediaSources,
  }) => JellyfinItem(
    id: id,
    name: name,
    originalTitle: originalTitle,
    type: type,
    overview: overview,
    productionYear: productionYear,
    officialRating: officialRating,
    communityRating: communityRating,
    runTimeTicks: runTimeTicks,
    genres: genres,
    studios: studios,
    taglines: taglines,
    people: people,
    chapters: chapters,
    partCount: partCount,
    seriesId: seriesId,
    seriesName: seriesName,
    seasonId: seasonId,
    parentIndexNumber: parentIndexNumber,
    indexNumber: indexNumber,
    userData: userData ?? this.userData,
    imageTags: imageTags,
    backdropImageTags: backdropImageTags,
    parentBackdropItemId: parentBackdropItemId,
    parentBackdropImageTags: parentBackdropImageTags,
    seriesPrimaryImageTag: seriesPrimaryImageTag,
    mediaSources: mediaSources ?? this.mediaSources,
  );

  factory JellyfinItem.fromJson(Map<String, dynamic> json) {
    final rawGenres = (json['Genres'] as List<dynamic>?) ?? const [];
    final rawStudios = (json['Studios'] as List<dynamic>?) ?? const [];
    final rawTaglines = (json['Taglines'] as List<dynamic>?) ?? const [];
    final rawPeople = (json['People'] as List<dynamic>?) ?? const [];
    final rawChapters = (json['Chapters'] as List<dynamic>?) ?? const [];
    final rawBackdrops =
        (json['BackdropImageTags'] as List<dynamic>?) ?? const [];
    final rawParentBackdrops =
        (json['ParentBackdropImageTags'] as List<dynamic>?) ?? const [];
    final rawSources = (json['MediaSources'] as List<dynamic>?) ?? const [];

    return JellyfinItem(
      id: (json['Id'] ?? '').toString(),
      name: (json['Name'] ?? '').toString(),
      originalTitle: json['OriginalTitle'] as String?,
      type: (json['Type'] ?? '').toString(),
      overview: json['Overview'] as String?,
      productionYear: (json['ProductionYear'] as num?)?.toInt(),
      officialRating: json['OfficialRating'] as String?,
      communityRating: (json['CommunityRating'] as num?)?.toDouble(),
      runTimeTicks: (json['RunTimeTicks'] as num?)?.toInt(),
      genres: [for (final g in rawGenres) g.toString()],
      studios: [
        for (final s in rawStudios)
          if (s is Map<String, dynamic>)
            (s['Name'] ?? '').toString()
          else
            s.toString(),
      ],
      taglines: [for (final t in rawTaglines) t.toString()],
      people: [
        for (final p in rawPeople)
          if (p is Map<String, dynamic>) JellyfinPerson.fromJson(p),
      ],
      chapters: [
        for (final c in rawChapters)
          if (c is Map<String, dynamic>) JellyfinChapter.fromJson(c),
      ],
      partCount: (json['PartCount'] as num?)?.toInt() ?? 1,
      seriesId: json['SeriesId'] as String?,
      seriesName: json['SeriesName'] as String?,
      seasonId: json['SeasonId'] as String?,
      parentIndexNumber: (json['ParentIndexNumber'] as num?)?.toInt(),
      indexNumber: (json['IndexNumber'] as num?)?.toInt(),
      userData: json['UserData'] is Map<String, dynamic>
          ? JellyfinUserData.fromJson(json['UserData'] as Map<String, dynamic>)
          : const JellyfinUserData(),
      imageTags: _stringMap(json['ImageTags']),
      backdropImageTags: [for (final tag in rawBackdrops) tag.toString()],
      parentBackdropItemId: json['ParentBackdropItemId'] as String?,
      parentBackdropImageTags: [
        for (final tag in rawParentBackdrops) tag.toString(),
      ],
      seriesPrimaryImageTag: json['SeriesPrimaryImageTag'] as String?,
      mediaSources: [
        for (final s in rawSources)
          if (s is Map<String, dynamic>) JellyfinMediaSource.fromJson(s),
      ],
    );
  }
}

class JellyfinItemsPage {
  final List<JellyfinItem> items;
  final int totalRecordCount;
  final int startIndex;

  const JellyfinItemsPage({
    required this.items,
    required this.totalRecordCount,
    this.startIndex = 0,
  });

  bool get hasMore => startIndex + items.length < totalRecordCount;

  factory JellyfinItemsPage.fromJson(Map<String, dynamic> json) {
    final rawItems = (json['Items'] as List<dynamic>?) ?? const [];
    return JellyfinItemsPage(
      items: [
        for (final item in rawItems)
          if (item is Map<String, dynamic>) JellyfinItem.fromJson(item),
      ],
      totalRecordCount: (json['TotalRecordCount'] as num?)?.toInt() ?? 0,
      startIndex: (json['StartIndex'] as num?)?.toInt() ?? 0,
    );
  }
}

class JellyfinPlaybackInfo {
  final String playSessionId;
  final List<JellyfinMediaSource> mediaSources;

  const JellyfinPlaybackInfo({
    required this.playSessionId,
    required this.mediaSources,
  });

  factory JellyfinPlaybackInfo.fromJson(Map<String, dynamic> json) {
    final rawSources = (json['MediaSources'] as List<dynamic>?) ?? const [];
    return JellyfinPlaybackInfo(
      playSessionId: (json['PlaySessionId'] ?? '').toString(),
      mediaSources: [
        for (final s in rawSources)
          if (s is Map<String, dynamic>) JellyfinMediaSource.fromJson(s),
      ],
    );
  }
}

Map<String, dynamic> _asMap(Object? value) {
  if (value is Map<String, dynamic>) return value;
  return const {};
}

Map<String, String> _stringMap(Object? value) {
  if (value is! Map) return const {};
  return {
    for (final entry in value.entries)
      entry.key.toString(): entry.value.toString(),
  };
}
