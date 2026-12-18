import 'dart:async';
import 'dart:math' show max;

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'jellyfin_auth_service.dart';
import 'jellyfin_client.dart';
import 'jellyfin_models.dart';
import 'jellyfin_stream_proxy.dart';

/// Abstraction over the underlying video engine (`media_kit` in production,
/// fake in unit/widget tests).
abstract class JellyfinPlayerBackend {
  Stream<Duration> get positionStream;
  Stream<Duration> get durationStream;
  Stream<bool> get playingStream;
  Stream<bool> get bufferingStream;
  Stream<bool> get completedStream;
  Stream<String> get errorStream;
  Stream<String?> get hwdecStream;

  VideoController? get videoController;

  Future<void> openMedia(
    String url, {
    Map<String, String>? httpHeaders,
    Duration? start,
  });

  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> setVolume(double volume);
  Future<void> setRate(double rate);
  Future<void> setEmbeddedAudioTrack(int trackNumber);
  Future<void> setEmbeddedSubtitleTrack(int trackNumber);
  Future<void> setExternalSubtitle(
    String url, {
    String? title,
    String? language,
  });
  Future<void> clearSubtitle();
  Future<void> stop();
  Future<void> dispose();
}

/// Strips URL query parameters (such as `ApiKey`, `DeviceId`, `Tag`) and
/// redacts standalone token values from raw engine error messages before display.
String sanitizePlaybackError(String raw) {
  final strippedUrls = raw.replaceAllMapped(
    RegExp(r'(https?://[^\s?]+)\?[^\s]*'),
    (m) => m.group(1)!,
  );
  final redactedTokens = strippedUrls.replaceAllMapped(
    RegExp(
      r'(api_?key|token|x-emby-token)\s*[:=]\s*[^\s&",;]+',
      caseSensitive: false,
    ),
    (m) => '${m.group(1)}=[REDACTED]',
  );
  return redactedTokens.trim();
}

/// Production backend backed by `media_kit`'s libmpv [Player] & [VideoController].
class MediaKitVideoBackend implements JellyfinPlayerBackend {
  static const List<String> _hlsProtocolWhitelist = [
    'udp',
    'rtp',
    'tcp',
    'tls',
    'data',
    'file',
    'http',
    'https',
    'crypto',
    'hls',
    'applehttp',
    'httpproxy',
    'subfile',
  ];

  static const Set<String> _diagnosticPrefixes = {
    'ffmpeg',
    'tls',
    'hls',
    'http',
    'https',
    'demux',
    'network',
  };

  final Player _player;
  late final VideoController _controller;
  final _errorController = StreamController<String>.broadcast();
  final _hwdecController = StreamController<String?>.broadcast();
  StreamSubscription<PlayerLog>? _logSub;
  StreamSubscription<String>? _errorSub;
  String? _lastEngineDiagnostic;
  bool _observingHwdec = false;
  bool _disposed = false;

  MediaKitVideoBackend({Player? player})
    : _player =
          player ??
          Player(
            configuration: const PlayerConfiguration(
              logLevel: MPVLogLevel.warn,
              bufferSize: 64 * 1024 * 1024,
              protocolWhitelist: _hlsProtocolWhitelist,
            ),
          ) {
    _controller = VideoController(
      _player,
      configuration: const VideoControllerConfiguration(
        hwdec: 'auto-safe',
        enableHardwareAcceleration: true,
      ),
    );
    if (_player.platform is NativePlayer) {
      unawaited(_configureNativePlayer(_player.platform as NativePlayer));
    }
    _logSub = _player.stream.log.listen((log) {
      final level = log.level.trim().toLowerCase();
      final prefix = log.prefix.trim().toLowerCase();
      final cleanText = sanitizePlaybackError(log.text);
      if (cleanText.isEmpty) return;

      if (kDebugMode &&
          (level == 'warn' || level == 'error' || level == 'fatal')) {
        debugPrint('[media_kit][$level][$prefix] $cleanText');
      }
      if ((level == 'error' || level == 'fatal') &&
          _diagnosticPrefixes.contains(prefix) &&
          !cleanText.startsWith('Failed to open')) {
        _lastEngineDiagnostic = '[$prefix] $cleanText';
      }
    });
    _errorSub = _player.stream.error.listen((err) {
      final clean = sanitizePlaybackError(err);
      if (clean.isEmpty || _errorController.isClosed) return;
      final diag = _lastEngineDiagnostic;
      final message = diag != null && !clean.contains(diag)
          ? '$clean\n$diag'
          : clean;
      _errorController.add(message);
    });
  }

  Future<void> _configureNativePlayer(NativePlayer native) async {
    try {
      await native.setProperty('cache-on-disk', 'no');
      await native.setProperty('video-sync', 'audio');
      await native.setProperty('hr-seek-framedrop', 'yes');
      await native.observeProperty('hwdec-current', (value) async {
        if (_disposed || _hwdecController.isClosed) return;
        final normalized = value.trim().toLowerCase();
        _hwdecController.add(
          normalized.isEmpty || normalized == 'no' || normalized == 'none'
              ? null
              : normalized,
        );
      });
      _observingHwdec = true;
    } catch (_) {
      // Ignore optional property errors on non-standard libmpv builds.
    }
  }

  @override
  VideoController get videoController => _controller;

  @override
  Stream<Duration> get positionStream => _player.stream.position;

  @override
  Stream<Duration> get durationStream => _player.stream.duration;

  @override
  Stream<bool> get playingStream => _player.stream.playing;

  @override
  Stream<bool> get bufferingStream => _player.stream.buffering;

  @override
  Stream<bool> get completedStream => _player.stream.completed;

  @override
  Stream<String> get errorStream => _errorController.stream;

  @override
  Stream<String?> get hwdecStream => _hwdecController.stream;

  @override
  Future<void> openMedia(
    String url, {
    Map<String, String>? httpHeaders,
    Duration? start,
  }) {
    _lastEngineDiagnostic = null;
    return _player.open(Media(url, httpHeaders: httpHeaders, start: start));
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> setVolume(double volume) => _player.setVolume(volume);

  @override
  Future<void> setRate(double rate) => _player.setRate(rate);

  @override
  Future<void> setEmbeddedAudioTrack(int trackNumber) =>
      _player.setAudioTrack(AudioTrack('$trackNumber', null, null));

  @override
  Future<void> setEmbeddedSubtitleTrack(int trackNumber) =>
      _player.setSubtitleTrack(SubtitleTrack('$trackNumber', null, null));

  @override
  Future<void> setExternalSubtitle(
    String url, {
    String? title,
    String? language,
  }) => _player.setSubtitleTrack(
    SubtitleTrack.uri(url, title: title, language: language),
  );

  @override
  Future<void> clearSubtitle() => _player.setSubtitleTrack(SubtitleTrack.no());

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> dispose() async {
    _disposed = true;
    if (_observingHwdec && _player.platform is NativePlayer) {
      try {
        await (_player.platform as NativePlayer).unobserveProperty(
          'hwdec-current',
        );
      } catch (_) {
        // Ignore unobserve failures during teardown.
      }
    }
    await _hwdecController.close();
    await _logSub?.cancel();
    await _errorSub?.cancel();
    await _errorController.close();
    await _player.dispose();
  }
}

/// Strategy pattern isolating decoding details between server HLS transcode
/// and local hardware-accelerated Direct Play.
abstract class JellyfinPlaybackStrategy {
  JellyfinDecodeMode get decodeMode;
  bool get enableDirectPlay;
  bool get enableDirectStream;

  Map<String, dynamic> buildDeviceProfile({required int maxStreamingBitrate});
}

/// Server-side HLS transcoding strategy: forces H.264/AAC HLS output,
/// `External` text subtitles, and `Encode` burn-in for bitmap subtitles.
class ServerTranscodePlaybackStrategy implements JellyfinPlaybackStrategy {
  const ServerTranscodePlaybackStrategy();

  @override
  JellyfinDecodeMode get decodeMode => JellyfinDecodeMode.serverTranscode;

  @override
  bool get enableDirectPlay => false;

  @override
  bool get enableDirectStream => false;

  @override
  Map<String, dynamic> buildDeviceProfile({required int maxStreamingBitrate}) {
    return {
      'Name': 'Jellyfin Media Management Tool · Phase 1 HLS',
      'MaxStreamingBitrate': maxStreamingBitrate,
      'DirectPlayProfiles': const <Map<String, dynamic>>[],
      'TranscodingProfiles': [
        {
          'Container': 'ts',
          'Type': 'Video',
          'VideoCodec': 'h264',
          'AudioCodec': 'aac,mp3',
          'Protocol': 'hls',
          'Context': 'Streaming',
          'MaxAudioChannels': '2',
          'CopyTimestamps': true,
          'BreakOnNonKeyFrames': true,
          'SegmentLength': 6,
          'MinSegments': 1,
        },
      ],
      'CodecProfiles': [
        {
          'Type': 'Video',
          'Codec': 'h264',
          'Conditions': [
            {
              'Condition': 'EqualsAny',
              'Property': 'VideoProfile',
              'Value': 'high|main|baseline|constrained baseline',
              'IsRequired': false,
            },
            {
              'Condition': 'LessThanEqual',
              'Property': 'VideoLevel',
              'Value': '51',
              'IsRequired': false,
            },
            {
              'Condition': 'LessThanEqual',
              'Property': 'VideoBitDepth',
              'Value': '8',
              'IsRequired': false,
            },
          ],
        },
      ],
      'SubtitleProfiles': [
        {'Format': 'vtt', 'Method': 'External'},
        {'Format': 'srt', 'Method': 'External'},
        {'Format': 'ass', 'Method': 'External'},
        {'Format': 'ssa', 'Method': 'External'},
        {'Format': 'subrip', 'Method': 'External'},
        {'Format': 'pgs', 'Method': 'Encode'},
        {'Format': 'pgssub', 'Method': 'Encode'},
        {'Format': 'hdmv_pgs_subtitle', 'Method': 'Encode'},
        {'Format': 'dvdsub', 'Method': 'Encode'},
        {'Format': 'vobsub', 'Method': 'Encode'},
        {'Format': 'dvbsub', 'Method': 'Encode'},
      ],
    };
  }
}

/// Direct Play strategy backed by `libmpv` local hardware decoding
/// (`hwdec=auto-safe`) with embedded audio/subtitle track support and HLS
/// transcode fallback profiles.
class LocalHardwarePlaybackStrategy implements JellyfinPlaybackStrategy {
  static const int directPlayBitrateCeiling = 200000000;

  const LocalHardwarePlaybackStrategy();

  @override
  JellyfinDecodeMode get decodeMode => JellyfinDecodeMode.localHardware;

  @override
  bool get enableDirectPlay => true;

  @override
  bool get enableDirectStream => true;

  @override
  Map<String, dynamic> buildDeviceProfile({required int maxStreamingBitrate}) {
    final ceiling = max(maxStreamingBitrate, directPlayBitrateCeiling);
    return {
      'Name': 'Jellyfin Media Management Tool · Direct Play',
      'MaxStreamingBitrate': ceiling,
      'MaxStaticBitrate': ceiling,
      'DirectPlayProfiles': [
        {
          'Container': 'mkv,mp4,m4v,mov,webm,ts,m2ts,mpegts,avi,wmv,asf,flv,mpg,mpeg,ogv,3gp',
          'Type': 'Video',
          'VideoCodec': 'h264,hevc,h265,av1,vp9,vp8,mpeg4,mpeg2video,mpeg1video,vc1,wmv3,msmpeg4v3,mjpeg,prores',
          'AudioCodec': 'aac,ac3,eac3,dts,dca,truehd,mlp,flac,opus,vorbis,mp3,mp2,pcm,pcm_s16le,pcm_s24le,pcm_s32le,pcm_f32le,alac,wma,wmav2',
        },
      ],
      'TranscodingProfiles': [
        {
          'Container': 'ts',
          'Type': 'Video',
          'VideoCodec': 'h264',
          'AudioCodec': 'aac,mp3',
          'Protocol': 'hls',
          'Context': 'Streaming',
          'MaxAudioChannels': '2',
          'CopyTimestamps': true,
          'BreakOnNonKeyFrames': true,
          'SegmentLength': 6,
          'MinSegments': 1,
        },
      ],
      'CodecProfiles': const <Map<String, dynamic>>[],
      'SubtitleProfiles': [
        for (final format in const [
          'srt',
          'subrip',
          'vtt',
          'webvtt',
          'ass',
          'ssa',
          'pgs',
          'pgssub',
          'hdmv_pgs_subtitle',
          'dvdsub',
          'dvd_subtitle',
          'vobsub',
          'dvbsub',
          'dvb_subtitle',
          'mov_text',
          'tx3g',
        ])
          {'Format': format, 'Method': 'Embed'},
        for (final format in const ['srt', 'subrip', 'vtt', 'ass', 'ssa'])
          {'Format': format, 'Method': 'External'},
      ],
    };
  }
}

/// Coordinates playback lifecycle for [JellyfinPlayerScreen]:
/// - Direct Play (`Static=true` + local `hwdec=auto-safe`) and HLS fallback
/// - Multi-part (`AdditionalParts`) & TV Episode queue progression
/// - Audio stream switching (instant embedded vs server transcode reconnect)
/// - Subtitle switching (instant embedded/external vs HLS bitmap burn-in)
/// - Multi-version (`MediaSources`) & quality/bitrate switching
/// - 10s progress heartbeat + guaranteed stop/ActiveEncodings cleanup
class JellyfinPlaybackController extends ChangeNotifier {
  static const Duration _positionUiThrottle = Duration(milliseconds: 250);

  final JellyfinAuthService _auth;
  final JellyfinPlayerBackend _backend;
  final JellyfinPlaybackStrategy? _fixedStrategy;

  final List<StreamSubscription<dynamic>> _subs = [];
  final ValueNotifier<Duration> _positionNotifier = ValueNotifier<Duration>(
    Duration.zero,
  );
  Timer? _heartbeatTimer;
  Timer? _countdownTimer;
  JellyfinStreamProxy? _httpsProxy;
  String? _httpsProxyKey;
  DateTime? _lastPositionUiPush;

  List<JellyfinItem> _partQueue = const [];
  int _currentPartIndex = 0;
  List<JellyfinItem> _episodeQueue = const [];
  int _currentEpisodeIndex = 0;

  JellyfinItem _currentItem;
  String? _playSessionId;
  JellyfinMediaSource? _activeMediaSource;
  JellyfinDecodeMode _activeDecodeMode;
  String _activePlayMethod = 'Transcode';
  bool _didFallbackToTranscode = false;
  bool _directPlayFallbackAttempted = false;
  bool _fallbackInProgress = false;
  String? _activeHwdec;
  int? _selectedAudioStreamIndex;
  int? _selectedSubtitleStreamIndex;
  int? _activeBurnInSubtitleIndex;
  int _maxStreamingBitrate;

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  double _volume = 100;
  double _rate = 1.0;
  bool _playing = false;
  bool _buffering = false;
  bool _loading = false;
  bool _disposed = false;
  JellyfinApiException? _lastApiError;
  String? _engineError;

  JellyfinItem? _nextQueuedItem;
  bool _nextIsPart = false;
  int? _nextCountdownSeconds;

  JellyfinPlaybackController({
    required JellyfinAuthService auth,
    required JellyfinItem initialItem,
    List<JellyfinItem>? partQueue,
    int initialPartIndex = 0,
    List<JellyfinItem>? episodeQueue,
    int initialEpisodeIndex = 0,
    JellyfinPlayerBackend? backend,
    JellyfinPlaybackStrategy? strategy,
  }) : _auth = auth,
       _currentItem = initialItem,
       _backend = backend ?? MediaKitVideoBackend(),
       _fixedStrategy = strategy,
       _activeDecodeMode =
           strategy?.decodeMode ?? auth.playbackPrefs.decodeMode,
       _maxStreamingBitrate = auth.playbackPrefs.maxStreamingBitrate {
    _partQueue = partQueue != null && partQueue.isNotEmpty
        ? List.unmodifiable(partQueue)
        : List.unmodifiable([initialItem]);
    _currentPartIndex = initialPartIndex.clamp(0, _partQueue.length - 1);
    _episodeQueue = List.unmodifiable(episodeQueue ?? const []);
    _currentEpisodeIndex = _episodeQueue.isEmpty
        ? 0
        : initialEpisodeIndex.clamp(0, _episodeQueue.length - 1);
    _currentItem = _partQueue[_currentPartIndex];

    _subs.addAll([
      _backend.positionStream.listen((pos) {
        _position = pos;
        final now = DateTime.now();
        if (_lastPositionUiPush == null ||
            now.difference(_lastPositionUiPush!) >= _positionUiThrottle ||
            (pos - _positionNotifier.value).abs() >=
                const Duration(seconds: 1)) {
          _lastPositionUiPush = now;
          _positionNotifier.value = pos;
        }
      }),
      _backend.durationStream.listen((dur) {
        if (_duration != dur) {
          _duration = dur;
          notifyListeners();
        }
      }),
      _backend.playingStream.listen((playing) {
        if (_playing != playing) {
          _playing = playing;
          notifyListeners();
          unawaited(_reportProgress());
        }
      }),
      _backend.bufferingStream.listen((buffering) {
        if (_buffering != buffering) {
          _buffering = buffering;
          notifyListeners();
        }
      }),
      _backend.completedStream.listen((completed) {
        if (completed) {
          unawaited(_handlePlaybackCompleted());
        }
      }),
      _backend.errorStream.listen((err) {
        if (isDirectPlaying &&
            !_directPlayFallbackAttempted &&
            !_fallbackInProgress) {
          _directPlayFallbackAttempted = true;
          _fallbackInProgress = true;
          _didFallbackToTranscode = true;
          _engineError = null;
          notifyListeners();
          unawaited(_fallbackDirectPlayToTranscode());
          return;
        }
        final sanitized = sanitizePlaybackError(err);
        if (sanitized.isNotEmpty) {
          _engineError = sanitized;
          notifyListeners();
        }
      }),
      _backend.hwdecStream.listen((hwdec) {
        if (_activeHwdec != hwdec) {
          _activeHwdec = hwdec;
          notifyListeners();
        }
      }),
    ]);
  }

  JellyfinAuthService get auth => _auth;
  JellyfinDecodeMode get decodeMode => _activeDecodeMode;
  bool get isDirectPlaying => _activePlayMethod == 'DirectPlay';
  bool get didFallbackToTranscode => _didFallbackToTranscode;
  String? get activeHwdec => _activeHwdec;
  VideoController? get videoController => _backend.videoController;

  JellyfinItem get currentItem => _currentItem;
  String? get playSessionId => _playSessionId;
  JellyfinMediaSource? get activeMediaSource => _activeMediaSource;
  List<JellyfinMediaSource> get availableMediaSources =>
      _currentItem.mediaSources;
  List<JellyfinMediaStream> get audioStreams =>
      _activeMediaSource?.audioStreams ?? const [];
  List<JellyfinMediaStream> get subtitleStreams =>
      _activeMediaSource?.subtitleStreams ?? const [];
  List<JellyfinChapter> get chapters => _currentItem.chapters;

  List<JellyfinItem> get partQueue => _partQueue;
  int get currentPartIndex => _currentPartIndex;
  bool get hasMultipleParts => _partQueue.length > 1;

  List<JellyfinItem> get episodeQueue => _episodeQueue;
  int get currentEpisodeIndex => _currentEpisodeIndex;
  bool get hasEpisodeQueue => _episodeQueue.length > 1;

  int? get selectedAudioStreamIndex => _selectedAudioStreamIndex;
  int? get selectedSubtitleStreamIndex => _selectedSubtitleStreamIndex;
  int? get activeBurnInSubtitleIndex => _activeBurnInSubtitleIndex;
  int get maxStreamingBitrate => _maxStreamingBitrate;

  Duration get position => _position;
  ValueListenable<Duration> get positionNotifier => _positionNotifier;
  Duration get duration {
    if (_duration > Duration.zero) return _duration;
    final ticks =
        _activeMediaSource?.runTimeTicks ?? _currentItem.runTimeTicks ?? 0;
    return ticksToDuration(ticks);
  }

  double get volume => _volume;
  double get rate => _rate;
  bool get isPlaying => _playing;
  bool get isBuffering => _buffering;
  bool get isLoading => _loading;
  JellyfinApiException? get lastApiError => _lastApiError;
  String? get engineError => _engineError;

  JellyfinItem? get nextQueuedItem => _nextQueuedItem;
  bool get nextIsPart => _nextIsPart;
  int? get nextCountdownSeconds => _nextCountdownSeconds;

  /// Begins streaming the current item (or [startPositionTicks] override).
  Future<void> start({String? mediaSourceId, int? startPositionTicks}) async {
    _cancelCountdown();
    final initialTicks =
        startPositionTicks ?? _currentItem.userData.playbackPositionTicks;
    await _openPlayback(
      item: _currentItem,
      mediaSourceId: mediaSourceId ?? _currentItem.mediaSources.firstOrNull?.id,
      startTimeTicks: initialTicks,
      useStreamDefaults: true,
    );
  }

  Future<void> _openPlayback({
    required JellyfinItem item,
    required String? mediaSourceId,
    required int startTimeTicks,
    int? audioStreamIndex,
    int? subtitleStreamIndex,
    bool useStreamDefaults = false,
    bool forceTranscode = false,
  }) async {
    final server = _auth.activeServer;
    if (server == null || !_auth.isAuthenticated) {
      _lastApiError = const JellyfinApiException(
        JellyfinErrorKind.unauthorized,
      );
      notifyListeners();
      return;
    }

    _loading = true;
    _lastApiError = null;
    _engineError = null;
    notifyListeners();

    await _stopCurrentServerSession();

    try {
      final effectiveMode = forceTranscode
          ? JellyfinDecodeMode.serverTranscode
          : _activeDecodeMode;
      final strategy = _strategyForMode(effectiveMode);
      final requestBitrate = strategy.enableDirectPlay
          ? max(
              _maxStreamingBitrate,
              LocalHardwarePlaybackStrategy.directPlayBitrateCeiling,
            )
          : _maxStreamingBitrate;
      final profile = strategy.buildDeviceProfile(
        maxStreamingBitrate: _maxStreamingBitrate,
      );
      final info = await _auth.client.getPlaybackInfo(
        server,
        item.id,
        mediaSourceId: mediaSourceId,
        startTimeTicks: startTimeTicks > 0 ? startTimeTicks : null,
        audioStreamIndex: audioStreamIndex,
        subtitleStreamIndex: subtitleStreamIndex,
        maxStreamingBitrate: requestBitrate,
        deviceProfile: profile,
        enableDirectPlay: strategy.enableDirectPlay,
        enableDirectStream: strategy.enableDirectStream,
        enableTranscoding: true,
      );
      if (_disposed) return;

      var activeInfo = info;
      var source = _resolveSource(
        info,
        item: item,
        mediaSourceId: mediaSourceId,
      );
      if (source == null) {
        throw const JellyfinApiException(JellyfinErrorKind.invalidResponse);
      }

      if (useStreamDefaults) {
        _selectedAudioStreamIndex =
            audioStreamIndex ??
            source.defaultAudioStreamIndex ??
            source.primaryAudio?.index;
        _selectedSubtitleStreamIndex =
            subtitleStreamIndex ?? source.defaultSubtitleStreamIndex;
      }

      if (strategy.enableDirectPlay && source.supportsDirectPlay) {
        _activePlayMethod = 'DirectPlay';
        _activeBurnInSubtitleIndex = null;
        _didFallbackToTranscode = false;
        _directPlayFallbackAttempted = false;

        final rawDirectUrl =
            source.directStreamUrl ??
            _auth.client.directStreamUrl(
              server,
              itemId: item.id,
              mediaSourceId: source.id,
              eTag: source.eTag,
              playSessionId: activeInfo.playSessionId,
            );
        await _launchBackendStream(
          server: server,
          item: item,
          playSessionId: activeInfo.playSessionId,
          source: source,
          startTimeTicks: startTimeTicks,
          rawStreamUrl: rawDirectUrl,
          playMethod: 'DirectPlay',
        );
        if (_disposed) return;
        await _applyDirectPlayTracks(
          server: server,
          item: item,
          source: source,
        );
        return;
      }

      if (strategy.enableDirectPlay && !source.supportsDirectPlay) {
        _didFallbackToTranscode = true;
        _directPlayFallbackAttempted = true;
        const fallbackStrategy = ServerTranscodePlaybackStrategy();
        final fallbackProfile = fallbackStrategy.buildDeviceProfile(
          maxStreamingBitrate: _maxStreamingBitrate,
        );
        activeInfo = await _auth.client.getPlaybackInfo(
          server,
          item.id,
          mediaSourceId: source.id,
          startTimeTicks: startTimeTicks > 0 ? startTimeTicks : null,
          audioStreamIndex: _selectedAudioStreamIndex,
          subtitleStreamIndex: null,
          maxStreamingBitrate: _maxStreamingBitrate,
          deviceProfile: fallbackProfile,
          enableDirectPlay: false,
          enableDirectStream: false,
          enableTranscoding: true,
        );
        if (_disposed) return;
        source =
            _resolveSource(activeInfo, item: item, mediaSourceId: source.id) ??
            source;
      } else if (!forceTranscode) {
        _didFallbackToTranscode = false;
        _directPlayFallbackAttempted = false;
      }

      _activePlayMethod = 'Transcode';
      final transcodeProfile = const ServerTranscodePlaybackStrategy()
          .buildDeviceProfile(maxStreamingBitrate: _maxStreamingBitrate);
      final selectedSub = _findSubtitleStream(
        source,
        _selectedSubtitleStreamIndex,
      );
      // If initial default subtitle is bitmap, request burn-in session.
      if (selectedSub != null &&
          selectedSub.isBitmapSubtitleStream &&
          subtitleStreamIndex != selectedSub.index) {
        final burnInInfo = await _auth.client.getPlaybackInfo(
          server,
          item.id,
          mediaSourceId: source.id,
          startTimeTicks: startTimeTicks > 0 ? startTimeTicks : null,
          audioStreamIndex: _selectedAudioStreamIndex,
          subtitleStreamIndex: selectedSub.index,
          maxStreamingBitrate: _maxStreamingBitrate,
          deviceProfile: transcodeProfile,
          enableDirectPlay: false,
          enableDirectStream: false,
          enableTranscoding: true,
        );
        if (_disposed) return;
        final burnSource = burnInInfo.mediaSources.firstOrNull ?? source;
        _activeBurnInSubtitleIndex = selectedSub.index;
        await _launchBackendStream(
          server: server,
          item: item,
          playSessionId: burnInInfo.playSessionId,
          source: burnSource,
          startTimeTicks: startTimeTicks,
          rawStreamUrl: _hlsStreamUrl(
            server: server,
            item: item,
            source: burnSource,
            playSessionId: burnInInfo.playSessionId,
          ),
          playMethod: 'Transcode',
        );
        return;
      }

      _activeBurnInSubtitleIndex =
          selectedSub != null &&
              selectedSub.isBitmapSubtitleStream &&
              subtitleStreamIndex == selectedSub.index
          ? selectedSub.index
          : null;

      await _launchBackendStream(
        server: server,
        item: item,
        playSessionId: activeInfo.playSessionId,
        source: source,
        startTimeTicks: startTimeTicks,
        rawStreamUrl: _hlsStreamUrl(
          server: server,
          item: item,
          source: source,
          playSessionId: activeInfo.playSessionId,
        ),
        playMethod: 'Transcode',
      );

      if (selectedSub != null && selectedSub.isTextSubtitleStream) {
        final subUrl = _auth.client.subtitleUrl(
          server,
          itemId: item.id,
          mediaSourceId: source.id,
          stream: selectedSub,
        );
        final resolvedSubUrl = await _preparePlaybackUrl(server, subUrl);
        if (_disposed) return;
        await _backend.setExternalSubtitle(
          resolvedSubUrl,
          title: selectedSub.readableTitle,
          language: selectedSub.language,
        );
      } else if (_activeBurnInSubtitleIndex == null) {
        await _backend.clearSubtitle();
      }
    } on JellyfinApiException catch (e) {
      _lastApiError = e;
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  JellyfinPlaybackStrategy _strategyForMode(JellyfinDecodeMode mode) {
    final fixed = _fixedStrategy;
    if (fixed != null && fixed.decodeMode == mode) {
      return fixed;
    }
    return mode == JellyfinDecodeMode.localHardware
        ? const LocalHardwarePlaybackStrategy()
        : const ServerTranscodePlaybackStrategy();
  }

  static JellyfinMediaSource? _resolveSource(
    JellyfinPlaybackInfo info, {
    required JellyfinItem item,
    required String? mediaSourceId,
  }) =>
      info.mediaSources
          .where((s) => mediaSourceId != null && s.id == mediaSourceId)
          .firstOrNull ??
      info.mediaSources.firstOrNull ??
      item.mediaSources.firstOrNull;

  String _hlsStreamUrl({
    required JellyfinServerProfile server,
    required JellyfinItem item,
    required JellyfinMediaSource source,
    required String playSessionId,
  }) =>
      source.transcodingUrl ??
      '/Videos/${item.id}/master.m3u8?MediaSourceId=${source.id}'
          '&PlaySessionId=$playSessionId&VideoCodec=h264&AudioCodec=aac'
          '&MaxStreamingBitrate=$_maxStreamingBitrate'
          '&api_key=${Uri.encodeQueryComponent(server.accessToken)}';

  Future<void> _applyDirectPlayTracks({
    required JellyfinServerProfile server,
    required JellyfinItem item,
    required JellyfinMediaSource source,
  }) async {
    final audioNum = embeddedAudioTrackNumber(
      source,
      _selectedAudioStreamIndex,
    );
    if (audioNum != null) {
      await _backend.setEmbeddedAudioTrack(audioNum);
    }
    if (_disposed) return;

    final selectedSub = _findSubtitleStream(
      source,
      _selectedSubtitleStreamIndex,
    );
    if (selectedSub == null) {
      await _backend.clearSubtitle();
      return;
    }
    if (selectedSub.isExternal) {
      final subUrl = _auth.client.subtitleUrl(
        server,
        itemId: item.id,
        mediaSourceId: source.id,
        stream: selectedSub,
      );
      final resolvedSubUrl = await _preparePlaybackUrl(server, subUrl);
      if (_disposed) return;
      await _backend.setExternalSubtitle(
        resolvedSubUrl,
        title: selectedSub.readableTitle,
        language: selectedSub.language,
      );
      return;
    }
    final subNum = embeddedSubtitleTrackNumber(source, selectedSub.index);
    if (subNum != null) {
      await _backend.setEmbeddedSubtitleTrack(subNum);
    }
  }

  Future<void> _fallbackDirectPlayToTranscode() async {
    try {
      await _openPlayback(
        item: _currentItem,
        mediaSourceId: _activeMediaSource?.id,
        startTimeTicks: durationToTicks(_position),
        audioStreamIndex: _selectedAudioStreamIndex,
        subtitleStreamIndex: null,
        forceTranscode: true,
      );
    } finally {
      _fallbackInProgress = false;
    }
  }

  @visibleForTesting
  bool get hasActiveHttpsProxy => _httpsProxy?.isRunning ?? false;

  Future<String> _preparePlaybackUrl(
    JellyfinServerProfile server,
    String rawUrl,
  ) async {
    if (!server.baseUrl.toLowerCase().startsWith('https://')) {
      return rawUrl;
    }
    final key = '${server.baseUrl}|${server.accessToken}';
    if (_httpsProxy == null ||
        _httpsProxyKey != key ||
        !_httpsProxy!.isRunning) {
      await _httpsProxy?.close();
      final proxy = JellyfinStreamProxy(
        baseUrl: server.baseUrl,
        accessToken: server.accessToken,
      );
      await proxy.start();
      if (_disposed) {
        await proxy.close();
        return rawUrl;
      }
      _httpsProxy = proxy;
      _httpsProxyKey = key;
    }
    return _httpsProxy!.wrapUrl(rawUrl);
  }

  Future<void> _launchBackendStream({
    required JellyfinServerProfile server,
    required JellyfinItem item,
    required String playSessionId,
    required JellyfinMediaSource source,
    required int startTimeTicks,
    required String rawStreamUrl,
    required String playMethod,
  }) async {
    final streamUrl = _auth.client.resolveServerUrl(server, rawStreamUrl);
    final resolvedUrl = await _preparePlaybackUrl(server, streamUrl);
    if (_disposed) return;
    final isProxied = resolvedUrl != streamUrl;

    _currentItem = item.copyWith(
      mediaSources: item.mediaSources.isNotEmpty ? item.mediaSources : [source],
    );
    _playSessionId = playSessionId;
    _activeMediaSource = source;
    _activeHwdec = null;
    _position = ticksToDuration(startTimeTicks);
    _lastPositionUiPush = null;
    _positionNotifier.value = _position;
    notifyListeners();

    await _backend.openMedia(
      resolvedUrl,
      httpHeaders: isProxied ? null : {'X-Emby-Token': server.accessToken},
      start: startTimeTicks > 0 ? ticksToDuration(startTimeTicks) : null,
    );
    if (_rate != 1.0) {
      await _backend.setRate(_rate);
    }
    if (_volume != 100) {
      await _backend.setVolume(_volume);
    }

    await _auth.client.reportPlaybackStart(
      server,
      itemId: item.id,
      mediaSourceId: source.id,
      playSessionId: playSessionId,
      positionTicks: startTimeTicks,
      audioStreamIndex: _selectedAudioStreamIndex,
      subtitleStreamIndex: playMethod == 'DirectPlay'
          ? _selectedSubtitleStreamIndex
          : _activeBurnInSubtitleIndex,
      playMethod: playMethod,
    );

    _startHeartbeat();
  }

  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) => unawaited(_reportProgress()),
    );
  }

  Future<void> _reportProgress() async {
    if (_disposed) return;
    final server = _auth.activeServer;
    final source = _activeMediaSource;
    final sessionId = _playSessionId;
    if (server == null || source == null || sessionId == null) return;
    await _auth.client.reportPlaybackProgress(
      server,
      itemId: _currentItem.id,
      mediaSourceId: source.id,
      playSessionId: sessionId,
      positionTicks: durationToTicks(_position),
      isPaused: !_playing,
      audioStreamIndex: _selectedAudioStreamIndex,
      subtitleStreamIndex: isDirectPlaying
          ? _selectedSubtitleStreamIndex
          : _activeBurnInSubtitleIndex,
      playMethod: _activePlayMethod,
    );
  }

  Future<void> _stopCurrentServerSession() async {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;

    final server = _auth.activeServer;
    final source = _activeMediaSource;
    final sessionId = _playSessionId;
    final sessionPlayMethod = _activePlayMethod;
    _playSessionId = null;
    if (server == null || source == null || sessionId == null) return;

    final ticks = durationToTicks(_position);
    await _auth.client.reportPlaybackStopped(
      server,
      itemId: _currentItem.id,
      mediaSourceId: source.id,
      playSessionId: sessionId,
      positionTicks: ticks,
    );
    if (sessionPlayMethod != 'DirectPlay') {
      await _auth.client.stopActiveEncodings(server, playSessionId: sessionId);
    }
  }

  Future<void> togglePlayPause() async {
    if (_playing) {
      await _backend.pause();
    } else {
      await _backend.play();
    }
  }

  Future<void> seek(Duration target) async {
    final maxDur = duration;
    final clamped = maxDur > Duration.zero
        ? Duration(
            milliseconds: target.inMilliseconds.clamp(0, maxDur.inMilliseconds),
          )
        : (target < Duration.zero ? Duration.zero : target);
    _position = clamped;
    _lastPositionUiPush = DateTime.now();
    _positionNotifier.value = clamped;
    await _backend.seek(clamped);
    unawaited(_reportProgress());
  }

  Future<void> seekRelative(Duration delta) => seek(_position + delta);

  Future<void> setVolume(double value) async {
    _volume = value.clamp(0, 100);
    notifyListeners();
    await _backend.setVolume(_volume);
  }

  Future<void> setPlaybackSpeed(double speed) async {
    _rate = speed.clamp(0.5, 2.0);
    notifyListeners();
    await _backend.setRate(_rate);
  }

  /// Switches audio stream:
  /// - In Direct Play mode, switches the embedded `libmpv` audio track
  ///   immediately with zero reconnect.
  /// - In Server Transcode mode, stops the prior server transcode and reopens
  ///   from the current timestamp with the new `AudioStreamIndex`.
  Future<void> selectAudioStream(int index) async {
    if (_selectedAudioStreamIndex == index) return;
    _selectedAudioStreamIndex = index;
    final source = _activeMediaSource;
    if (isDirectPlaying && source != null) {
      final trackNum = embeddedAudioTrackNumber(source, index);
      if (trackNum != null) {
        await _backend.setEmbeddedAudioTrack(trackNum);
        notifyListeners();
        unawaited(_reportProgress());
        return;
      }
    }
    notifyListeners();
    await _openPlayback(
      item: _currentItem,
      mediaSourceId: source?.id,
      startTimeTicks: durationToTicks(_position),
      audioStreamIndex: index,
      subtitleStreamIndex: _activeBurnInSubtitleIndex,
      forceTranscode: _didFallbackToTranscode,
    );
  }

  /// Tiered subtitle switching:
  /// - In Direct Play mode, embedded text/bitmap tracks (SRT/ASS/PGS/VobSub)
  ///   switch natively in `libmpv` with zero server burn-in or reconnect, while
  ///   external sidecars attach via `SubtitleTrack.uri`.
  /// - In Server Transcode mode, external text subtitles attach via
  ///   `SubtitleTrack.uri` and bitmap subtitles reconnect for burn-in encoding.
  /// - `null` turns subtitles off.
  Future<void> selectSubtitleStream(int? index) async {
    if (_selectedSubtitleStreamIndex == index) return;
    final server = _auth.activeServer;
    final source = _activeMediaSource;
    if (server == null || source == null) return;

    _selectedSubtitleStreamIndex = index;

    if (isDirectPlaying) {
      if (index == null) {
        await _backend.clearSubtitle();
        notifyListeners();
        unawaited(_reportProgress());
        return;
      }
      final stream = _findSubtitleStream(source, index);
      if (stream == null) return;
      if (stream.isExternal) {
        final subUrl = _auth.client.subtitleUrl(
          server,
          itemId: _currentItem.id,
          mediaSourceId: source.id,
          stream: stream,
        );
        final resolvedSubUrl = await _preparePlaybackUrl(server, subUrl);
        if (_disposed) return;
        await _backend.setExternalSubtitle(
          resolvedSubUrl,
          title: stream.readableTitle,
          language: stream.language,
        );
        notifyListeners();
        unawaited(_reportProgress());
        return;
      }
      final trackNum = embeddedSubtitleTrackNumber(source, index);
      if (trackNum != null) {
        await _backend.setEmbeddedSubtitleTrack(trackNum);
        notifyListeners();
        unawaited(_reportProgress());
        return;
      }
    }

    if (index == null) {
      if (_activeBurnInSubtitleIndex != null) {
        _activeBurnInSubtitleIndex = null;
        notifyListeners();
        await _openPlayback(
          item: _currentItem,
          mediaSourceId: source.id,
          startTimeTicks: durationToTicks(_position),
          audioStreamIndex: _selectedAudioStreamIndex,
          subtitleStreamIndex: null,
          forceTranscode: _didFallbackToTranscode,
        );
      } else {
        await _backend.clearSubtitle();
        notifyListeners();
      }
      return;
    }

    final stream = _findSubtitleStream(source, index);
    if (stream == null) return;

    if (stream.isTextSubtitleStream) {
      if (_activeBurnInSubtitleIndex != null) {
        _activeBurnInSubtitleIndex = null;
        notifyListeners();
        await _openPlayback(
          item: _currentItem,
          mediaSourceId: source.id,
          startTimeTicks: durationToTicks(_position),
          audioStreamIndex: _selectedAudioStreamIndex,
          subtitleStreamIndex: null,
          forceTranscode: _didFallbackToTranscode,
        );
        return;
      }
      final subUrl = _auth.client.subtitleUrl(
        server,
        itemId: _currentItem.id,
        mediaSourceId: source.id,
        stream: stream,
      );
      final resolvedSubUrl = await _preparePlaybackUrl(server, subUrl);
      if (_disposed) return;
      await _backend.setExternalSubtitle(
        resolvedSubUrl,
        title: stream.readableTitle,
        language: stream.language,
      );
      notifyListeners();
      return;
    }

    // Bitmap subtitle: reconnect HLS with burn-in SubtitleStreamIndex.
    await _backend.clearSubtitle();
    notifyListeners();
    await _openPlayback(
      item: _currentItem,
      mediaSourceId: source.id,
      startTimeTicks: durationToTicks(_position),
      audioStreamIndex: _selectedAudioStreamIndex,
      subtitleStreamIndex: stream.index,
      forceTranscode: _didFallbackToTranscode,
    );
  }

  /// Switches to a different [MediaSource] version at the current position.
  Future<void> selectMediaSource(String mediaSourceId) async {
    if (_activeMediaSource?.id == mediaSourceId) return;
    await _openPlayback(
      item: _currentItem,
      mediaSourceId: mediaSourceId,
      startTimeTicks: durationToTicks(_position),
      useStreamDefaults: true,
    );
  }

  /// Switches back to Direct Play (original stream + local hardware decoding)
  /// from the current timestamp.
  Future<void> selectDirectPlay() async {
    if (isDirectPlaying) return;
    _activeDecodeMode = JellyfinDecodeMode.localHardware;
    _didFallbackToTranscode = false;
    _directPlayFallbackAttempted = false;
    _activeBurnInSubtitleIndex = null;
    notifyListeners();
    await _openPlayback(
      item: _currentItem,
      mediaSourceId: _activeMediaSource?.id,
      startTimeTicks: durationToTicks(_position),
      audioStreamIndex: _selectedAudioStreamIndex,
      subtitleStreamIndex: _selectedSubtitleStreamIndex,
    );
  }

  /// Updates max streaming bitrate and switches to HLS server transcoding from
  /// the current position.
  Future<void> selectBitrate(int maxStreamingBitrate) async {
    if (!isDirectPlaying &&
        _activeDecodeMode == JellyfinDecodeMode.serverTranscode &&
        _maxStreamingBitrate == maxStreamingBitrate) {
      return;
    }
    _activeDecodeMode = JellyfinDecodeMode.serverTranscode;
    _didFallbackToTranscode = false;
    _directPlayFallbackAttempted = false;
    _maxStreamingBitrate = maxStreamingBitrate;
    notifyListeners();
    await _openPlayback(
      item: _currentItem,
      mediaSourceId: _activeMediaSource?.id,
      startTimeTicks: durationToTicks(_position),
      audioStreamIndex: _selectedAudioStreamIndex,
      subtitleStreamIndex: null,
    );
  }

  /// Jumps to a specific video part (`AdditionalParts`) by index.
  Future<void> selectPart(int index, {int startPositionTicks = 0}) async {
    if (index < 0 || index >= _partQueue.length) return;
    _cancelCountdown();
    _currentPartIndex = index;
    _currentItem = _partQueue[index];
    notifyListeners();
    await _openPlayback(
      item: _currentItem,
      mediaSourceId: _currentItem.mediaSources.firstOrNull?.id,
      startTimeTicks: startPositionTicks,
      useStreamDefaults: true,
    );
  }

  /// Jumps to another episode in [episodeQueue] by index.
  Future<void> selectEpisode(
    int index, {
    List<JellyfinItem>? resolvedParts,
  }) async {
    if (index < 0 || index >= _episodeQueue.length) return;
    _cancelCountdown();
    _currentEpisodeIndex = index;
    final episode = _episodeQueue[index];
    _partQueue = List.unmodifiable(
      resolvedParts != null && resolvedParts.isNotEmpty
          ? resolvedParts
          : [episode],
    );
    _currentPartIndex = 0;
    _currentItem = _partQueue.first;
    notifyListeners();
    await _openPlayback(
      item: _currentItem,
      mediaSourceId: _currentItem.mediaSources.firstOrNull?.id,
      startTimeTicks: 0,
      useStreamDefaults: true,
    );
  }

  Future<void> _handlePlaybackCompleted() async {
    if (_disposed) return;
    if (_currentPartIndex + 1 < _partQueue.length) {
      if (_auth.playbackPrefs.autoPlayNextPart) {
        await selectPart(_currentPartIndex + 1);
      } else {
        _startCountdown(item: _partQueue[_currentPartIndex + 1], isPart: true);
      }
      return;
    }

    if (_currentEpisodeIndex + 1 < _episodeQueue.length &&
        _auth.playbackPrefs.autoPlayNextEpisode) {
      _startCountdown(
        item: _episodeQueue[_currentEpisodeIndex + 1],
        isPart: false,
      );
    }
  }

  void _startCountdown({required JellyfinItem item, required bool isPart}) {
    _cancelCountdown();
    _nextQueuedItem = item;
    _nextIsPart = isPart;
    _nextCountdownSeconds = 8;
    notifyListeners();

    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      final current = _nextCountdownSeconds;
      if (current == null || current <= 1) {
        timer.cancel();
        unawaited(playNextNow());
      } else {
        _nextCountdownSeconds = current - 1;
        notifyListeners();
      }
    });
  }

  Future<void> playNextNow() async {
    final isPart = _nextIsPart;
    final target = _nextQueuedItem;
    _cancelCountdown();
    if (target == null) return;
    if (isPart && _currentPartIndex + 1 < _partQueue.length) {
      await selectPart(_currentPartIndex + 1);
    } else if (_currentEpisodeIndex + 1 < _episodeQueue.length) {
      await selectEpisode(_currentEpisodeIndex + 1);
    }
  }

  void cancelNextCountdown() {
    _cancelCountdown();
    notifyListeners();
  }

  void _cancelCountdown() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    _nextQueuedItem = null;
    _nextCountdownSeconds = null;
  }

  /// Stops local player and cleans up server playback session + ActiveEncodings.
  Future<void> stopAndCleanup() async {
    _cancelCountdown();
    await _stopCurrentServerSession();
    try {
      await _backend.stop();
    } catch (_) {
      // Ignore backend errors during teardown.
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cancelCountdown();
    _heartbeatTimer?.cancel();
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    _subs.clear();
    unawaited(
      _stopCurrentServerSession().whenComplete(() async {
        await _httpsProxy?.close();
        await _backend.dispose();
      }),
    );
    _positionNotifier.dispose();
    super.dispose();
  }

  @visibleForTesting
  static int? embeddedAudioTrackNumber(
    JellyfinMediaSource source,
    int? jellyfinStreamIndex,
  ) => _embeddedTrackOrdinal(source.audioStreams, jellyfinStreamIndex);

  @visibleForTesting
  static int? embeddedSubtitleTrackNumber(
    JellyfinMediaSource source,
    int? jellyfinStreamIndex,
  ) => _embeddedTrackOrdinal(source.subtitleStreams, jellyfinStreamIndex);

  static int? _embeddedTrackOrdinal(
    List<JellyfinMediaStream> streams,
    int? jellyfinStreamIndex,
  ) {
    if (jellyfinStreamIndex == null) return null;
    var ordinal = 0;
    for (final s in streams) {
      if (s.isExternal) continue;
      ordinal++;
      if (s.index == jellyfinStreamIndex) return ordinal;
    }
    return null;
  }

  static JellyfinMediaStream? _findSubtitleStream(
    JellyfinMediaSource source,
    int? index,
  ) {
    if (index == null) return null;
    for (final s in source.subtitleStreams) {
      if (s.index == index) return s;
    }
    return null;
  }
}
