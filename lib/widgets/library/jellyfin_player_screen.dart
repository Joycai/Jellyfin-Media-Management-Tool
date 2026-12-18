import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../../services/jellyfin/jellyfin_auth_service.dart';
import '../../services/jellyfin/jellyfin_client.dart';
import '../../services/jellyfin/jellyfin_library_service.dart';
import '../../services/jellyfin/jellyfin_models.dart';
import '../../services/jellyfin/jellyfin_playback_controller.dart';
import '../../theme/app_theme.dart';
import '../glass/glass_menu.dart';
import '../shell/caption_buttons.dart';
import '../shell/window_state.dart';
import '../ui/app_controls.dart';

/// Full-page Infuse-style video player built on [JellyfinPlaybackController]
/// and `media_kit_video` [Video] canvas (Direct Play + local hardware decoding
/// with HLS server transcoding fallback).
class JellyfinPlayerScreen extends StatefulWidget {
  final JellyfinItem initialItem;
  final List<JellyfinItem>? partQueue;
  final int initialPartIndex;
  final List<JellyfinItem>? episodeQueue;
  final int initialEpisodeIndex;
  final String? mediaSourceId;
  final int? startPositionTicks;
  final JellyfinPlayerBackend? backend;
  final JellyfinPlaybackController? controller;

  const JellyfinPlayerScreen({
    super.key,
    required this.initialItem,
    this.partQueue,
    this.initialPartIndex = 0,
    this.episodeQueue,
    this.initialEpisodeIndex = 0,
    this.mediaSourceId,
    this.startPositionTicks,
    this.backend,
    this.controller,
  });

  /// Resolves multi-part queue (if needed) and pushes [JellyfinPlayerScreen].
  static Future<void> playItem(
    BuildContext context, {
    required JellyfinItem item,
    List<JellyfinItem>? partQueue,
    int initialPartIndex = 0,
    List<JellyfinItem>? episodeQueue,
    int initialEpisodeIndex = 0,
    String? mediaSourceId,
    int? startPositionTicks,
  }) async {
    final lib = context.read<JellyfinLibraryService>();
    final List<JellyfinItem> resolvedParts;
    if (partQueue != null) {
      resolvedParts = partQueue;
    } else {
      try {
        resolvedParts = await lib.resolvePlayableParts(item);
      } on JellyfinApiException catch (e) {
        if (context.mounted) {
          final l10n = AppLocalizations.of(context)!;
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(e.localizedMessage(l10n))));
        }
        return;
      }
    }
    if (!context.mounted) return;
    await Navigator.of(context).push(
      AppPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => JellyfinPlayerScreen(
          initialItem: item,
          partQueue: resolvedParts,
          initialPartIndex: initialPartIndex,
          episodeQueue: episodeQueue,
          initialEpisodeIndex: initialEpisodeIndex,
          mediaSourceId: mediaSourceId,
          startPositionTicks: startPositionTicks,
        ),
      ),
    );
  }

  @override
  State<JellyfinPlayerScreen> createState() => _JellyfinPlayerScreenState();
}

class _JellyfinPlayerScreenState extends State<JellyfinPlayerScreen> {
  late final JellyfinPlaybackController _controller;
  late final bool _ownsController;
  final _focusNode = FocusNode();

  final _chaptersKey = GlobalKey();
  final _partsKey = GlobalKey();
  final _episodesKey = GlobalKey();
  final _versionKey = GlobalKey();
  final _audioKey = GlobalKey();
  final _subtitlesKey = GlobalKey();
  final _qualityKey = GlobalKey();
  final _speedKey = GlobalKey();

  bool _hudVisible = true;
  bool _hudMounted = true;
  bool _scrubbing = false;
  bool _exiting = false;
  bool _menuOpen = false;
  bool _wasPlaying = false;
  double? _scrubValue;
  Timer? _hideTimer;

  @override
  void initState() {
    super.initState();
    if (widget.controller != null) {
      _controller = widget.controller!;
      _ownsController = false;
    } else {
      _ownsController = true;
      _controller = JellyfinPlaybackController(
        auth: context.read<JellyfinAuthService>(),
        initialItem: widget.initialItem,
        partQueue: widget.partQueue,
        initialPartIndex: widget.initialPartIndex,
        episodeQueue: widget.episodeQueue,
        initialEpisodeIndex: widget.initialEpisodeIndex,
        backend: widget.backend,
      );
      unawaited(
        _controller.start(
          mediaSourceId: widget.mediaSourceId,
          startPositionTicks: widget.startPositionTicks,
        ),
      );
    }
    _wasPlaying = _controller.isPlaying;
    _controller.addListener(_onControllerChanged);
    _armHideTimer();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _controller.removeListener(_onControllerChanged);
    _focusNode.dispose();
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  void _onControllerChanged() {
    final playing = _controller.isPlaying;
    if (playing && !_wasPlaying && !_menuOpen && !_scrubbing) {
      _armHideTimer();
    }
    _wasPlaying = playing;
  }

  void _showHud() {
    if (!_hudVisible || !_hudMounted) {
      setState(() {
        _hudMounted = true;
        _hudVisible = true;
      });
    }
    _armHideTimer();
  }

  void _armHideTimer() {
    _hideTimer?.cancel();
    if (_menuOpen) return;
    _hideTimer = Timer(const Duration(milliseconds: 3500), () {
      if (mounted && _controller.isPlaying && !_scrubbing && !_menuOpen) {
        setState(() => _hudVisible = false);
      }
    });
  }

  Future<void> _runMenu(Future<void> Function() body) async {
    _menuOpen = true;
    _hideTimer?.cancel();
    try {
      await body();
    } finally {
      _menuOpen = false;
      if (mounted) {
        _focusNode.requestFocus();
        _armHideTimer();
      }
    }
  }

  Future<void> _exitPlayer() async {
    if (_exiting) return;
    _exiting = true;
    await _controller.stopAndCleanup();
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    _showHud();
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.space) {
      unawaited(_controller.togglePlayPause());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      unawaited(_controller.seekRelative(const Duration(seconds: -10)));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      unawaited(_controller.seekRelative(const Duration(seconds: 10)));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      unawaited(_controller.setVolume(_controller.volume + 10));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      unawaited(_controller.setVolume(_controller.volume - 10));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyM) {
      unawaited(_controller.setVolume(_controller.volume > 0 ? 0 : 100));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyF) {
      unawaited(WindowStateScope.of(context).toggleMaximize());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      unawaited(_exitPlayer());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Offset? _anchorFor(GlobalKey key) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero);
  }

  Future<void> _showAudioMenu() => _runMenu(() async {
    final anchor = _anchorFor(_audioKey);
    if (anchor == null) return;
    final l10n = AppLocalizations.of(context)!;
    final streams = _controller.audioStreams;
    final picked = await showGlassMenu<int>(
      context,
      globalPosition: anchor,
      items: [
        glassMenuHeader(context, l10n.jfPlayerAudio),
        for (final s in streams)
          glassMenuItem(
            context,
            value: s.index,
            icon: Icons.audiotrack_rounded,
            label: s.readableTitle,
            trailing: s.codec.toUpperCase(),
            selected: _controller.selectedAudioStreamIndex == s.index,
          ),
      ],
    );
    if (!mounted || picked == null) return;
    await _controller.selectAudioStream(picked);
  });

  Future<void> _showSubtitleMenu() => _runMenu(() async {
    final anchor = _anchorFor(_subtitlesKey);
    if (anchor == null) return;
    final l10n = AppLocalizations.of(context)!;
    final streams = _controller.subtitleStreams;
    final picked = await showGlassMenu<int>(
      context,
      globalPosition: anchor,
      minWidth: 260,
      items: [
        glassMenuHeader(context, l10n.jfPlayerSubtitles),
        glassMenuItem(
          context,
          value: -1,
          icon: Icons.subtitles_off_outlined,
          label: l10n.jfPlayerSubtitleOff,
          selected: _controller.selectedSubtitleStreamIndex == null,
        ),
        if (streams.isNotEmpty) glassMenuDivider(context),
        for (final s in streams)
          glassMenuItem(
            context,
            value: s.index,
            icon: Icons.closed_caption_rounded,
            label: s.readableTitle,
            trailing: _controller.isDirectPlaying
                ? (s.isExternal
                      ? l10n.jfPlayerSubExternal
                      : l10n.jfPlayerSubEmbedded)
                : (s.isBitmapSubtitleStream
                      ? l10n.jfPlayerSubBurnIn
                      : l10n.jfPlayerSubExternal),
            selected: _controller.selectedSubtitleStreamIndex == s.index,
          ),
      ],
    );
    if (!mounted || picked == null) return;
    await _controller.selectSubtitleStream(picked < 0 ? null : picked);
  });

  Future<void> _showQualityMenu() => _runMenu(() async {
    final anchor = _anchorFor(_qualityKey);
    if (anchor == null) return;
    final l10n = AppLocalizations.of(context)!;
    final options = [
      (40000000, l10n.jfPlayerQualityOriginalLimit),
      (20000000, l10n.jfPlayerQuality20M),
      (8000000, l10n.jfPlayerQuality8M),
      (4000000, l10n.jfPlayerQuality4M),
    ];
    final picked = await showGlassMenu<int>(
      context,
      globalPosition: anchor,
      minWidth: 260,
      items: [
        glassMenuHeader(context, l10n.jfPlayerQuality),
        glassMenuItem(
          context,
          value: -1,
          icon: Icons.auto_awesome_rounded,
          label: l10n.jfPlayerQualityAuto,
          trailing: l10n.jfPlayerQualityAutoTag,
          selected: _controller.decodeMode == JellyfinDecodeMode.auto,
        ),
        glassMenuItem(
          context,
          value: 0,
          icon: Icons.bolt_rounded,
          label: l10n.jfPlayerQualityDirectPlay,
          trailing: l10n.jfPlayerQualityDirectTag,
          selected: _controller.decodeMode == JellyfinDecodeMode.localHardware,
        ),
        glassMenuDivider(context),
        for (final (bps, label) in options)
          glassMenuItem(
            context,
            value: bps,
            icon: Icons.hd_outlined,
            label: label,
            trailing: l10n.jfPlayerQualityTranscodeTag,
            selected:
                _controller.decodeMode == JellyfinDecodeMode.serverTranscode &&
                _controller.maxStreamingBitrate == bps,
          ),
      ],
    );
    if (!mounted || picked == null) return;
    if (picked == -1) {
      await _controller.selectAuto();
    } else if (picked == 0) {
      await _controller.selectDirectPlay();
    } else {
      await _controller.selectBitrate(picked);
    }
  });

  Future<void> _showSpeedMenu() => _runMenu(() async {
    final anchor = _anchorFor(_speedKey);
    if (anchor == null) return;
    final l10n = AppLocalizations.of(context)!;
    const speeds = [0.75, 1.0, 1.25, 1.5, 2.0];
    final picked = await showGlassMenu<double>(
      context,
      globalPosition: anchor,
      items: [
        glassMenuHeader(context, l10n.jfPlayerSpeed),
        for (final speed in speeds)
          glassMenuItem(
            context,
            value: speed,
            icon: Icons.speed_rounded,
            label: '${speed}x',
            selected: (_controller.rate - speed).abs() < 0.01,
          ),
      ],
    );
    if (!mounted || picked == null) return;
    await _controller.setPlaybackSpeed(picked);
  });

  Future<void> _showChaptersMenu() => _runMenu(() async {
    final anchor = _anchorFor(_chaptersKey);
    if (anchor == null) return;
    final l10n = AppLocalizations.of(context)!;
    final chapters = _controller.chapters;
    final picked = await showGlassMenu<int>(
      context,
      globalPosition: anchor,
      minWidth: 260,
      items: [
        glassMenuHeader(context, l10n.jfPlayerChapters),
        if (chapters.isEmpty)
          glassMenuItem(
            context,
            value: -1,
            label: l10n.jfPlayerNoChapters,
            enabled: false,
          )
        else
          for (var i = 0; i < chapters.length; i++)
            glassMenuItem(
              context,
              value: i,
              icon: Icons.bookmark_outline_rounded,
              label: chapters[i].name.isEmpty ? '#${i + 1}' : chapters[i].name,
              trailing: formatPlaybackDuration(chapters[i].startPosition),
            ),
      ],
    );
    if (!mounted || picked == null || picked < 0 || picked >= chapters.length) {
      return;
    }
    await _controller.seek(chapters[picked].startPosition);
  });

  Future<void> _showPartsMenu() => _runMenu(() async {
    final anchor = _anchorFor(_partsKey);
    if (anchor == null) return;
    final l10n = AppLocalizations.of(context)!;
    final parts = _controller.partQueue;
    final picked = await showGlassMenu<int>(
      context,
      globalPosition: anchor,
      items: [
        glassMenuHeader(context, l10n.jfPlayerParts),
        for (var i = 0; i < parts.length; i++)
          glassMenuItem(
            context,
            value: i,
            icon: Icons.video_file_outlined,
            label: l10n.jfDetailPartLabel(i + 1),
            trailing: formatPlaybackDuration(parts[i].runtime),
            selected: _controller.currentPartIndex == i,
          ),
      ],
    );
    if (!mounted || picked == null) return;
    await _controller.selectPart(picked);
  });

  Future<void> _showEpisodesMenu() => _runMenu(() async {
    final anchor = _anchorFor(_episodesKey);
    if (anchor == null) return;
    final l10n = AppLocalizations.of(context)!;
    final episodes = _controller.episodeQueue;
    final picked = await showGlassMenu<int>(
      context,
      globalPosition: anchor,
      minWidth: 280,
      items: [
        glassMenuHeader(context, l10n.jfPlayerEpisodes),
        for (var i = 0; i < episodes.length; i++)
          glassMenuItem(
            context,
            value: i,
            icon: Icons.playlist_play_rounded,
            label: [
              if (episodes[i].episodeCode != null) episodes[i].episodeCode!,
              episodes[i].name,
            ].join(' · '),
            trailing: formatPlaybackDuration(episodes[i].runtime),
            selected: _controller.currentEpisodeIndex == i,
          ),
      ],
    );
    if (!mounted || picked == null) return;
    await _controller.selectEpisode(picked);
  });

  Future<void> _showVersionMenu() => _runMenu(() async {
    final anchor = _anchorFor(_versionKey);
    if (anchor == null) return;
    final l10n = AppLocalizations.of(context)!;
    final sources = _controller.availableMediaSources;
    final picked = await showGlassMenu<String>(
      context,
      globalPosition: anchor,
      minWidth: 280,
      items: [
        glassMenuHeader(context, l10n.jfPlayerVersion),
        for (final src in sources)
          glassMenuItem(
            context,
            value: src.id,
            icon: Icons.layers_outlined,
            label: src.displayLabel,
            selected: _controller.activeMediaSource?.id == src.id,
          ),
      ],
    );
    if (!mounted || picked == null) return;
    await _controller.selectMediaSource(picked);
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final t = context.tokens;
    final window = WindowStateScope.of(context);
    final isWindowsMaximized =
        defaultTargetPlatform == TargetPlatform.windows && window.isMaximized;

    return Scaffold(
      backgroundColor: AppPalette.terminalBase,
      body: Padding(
        padding: isWindowsMaximized
            ? const EdgeInsets.all(AppSizes.windowsMaximizedInset)
            : EdgeInsets.zero,
        child: Focus(
          focusNode: _focusNode,
          autofocus: true,
          onKeyEvent: _handleKey,
          child: MouseRegion(
            onHover: (_) => _showHud(),
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () {
                if (_hudVisible) {
                  unawaited(_controller.togglePlayPause());
                  _armHideTimer();
                } else {
                  _showHud();
                }
              },
              child: Stack(
                fit: StackFit.expand,
                children: [
                  RepaintBoundary(
                    child: Center(
                      child: _controller.videoController != null
                          ? Video(
                              controller: _controller.videoController!,
                              controls: NoVideoControls,
                              fill: AppPalette.terminalBase,
                            )
                          : const ColoredBox(
                              color: AppPalette.terminalBase,
                              child: SizedBox.expand(),
                            ),
                    ),
                  ),
                  ListenableBuilder(
                    listenable: _controller,
                    builder: (context, _) {
                      final item = _controller.currentItem;
                      final dur = _controller.duration;
                      final error =
                          _controller.lastApiError?.localizedMessage(l10n) ??
                          _controller.engineError;

                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          if (_controller.isLoading || _controller.isBuffering)
                            const Center(child: CircularProgressIndicator()),
                          if (error != null)
                            Center(
                              child: Padding(
                                padding: const EdgeInsets.all(AppSpacing.xl24),
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: AppSizes.dialogMaxWidth,
                                  ),
                                  child: _PlayerOverlaySurface(
                                    padding: const EdgeInsets.all(
                                      AppSpacing.xl,
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.center,
                                      children: [
                                        Icon(
                                          Icons.error_outline_rounded,
                                          size: 28,
                                          color: t.dangerText,
                                        ),
                                        const SizedBox(height: AppSpacing.md),
                                        Text(
                                          error,
                                          textAlign: TextAlign.center,
                                          maxLines: 8,
                                          overflow: TextOverflow.ellipsis,
                                          style: AppTypeScale.body.copyWith(
                                            color: t.textTitle,
                                          ),
                                        ),
                                        const SizedBox(height: AppSpacing.lg),
                                        AppButton.primary(
                                          label: l10n.jfPlayerRetry,
                                          icon: Icons.refresh_rounded,
                                          onPressed: _controller.retry,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          if (_controller.nextQueuedItem != null &&
                              _controller.nextCountdownSeconds != null)
                            Positioned(
                              right: AppSpacing.xxl,
                              bottom: 132,
                              child: _NextUpOverlayCard(
                                item: _controller.nextQueuedItem!,
                                isPart: _controller.nextIsPart,
                                seconds: _controller.nextCountdownSeconds!,
                                onPlayNow: () => _controller.playNextNow(),
                                onCancel: _controller.cancelNextCountdown,
                              ),
                            ),
                          if (_hudMounted)
                            AnimatedOpacity(
                              opacity: _hudVisible ? 1 : 0,
                              duration: AppMotion.respecting(
                                context,
                                AppMotion.panel,
                              ),
                              onEnd: () {
                                if (!_hudVisible && mounted && _hudMounted) {
                                  setState(() => _hudMounted = false);
                                  if (!_focusNode.hasFocus) {
                                    _focusNode.requestFocus();
                                  }
                                }
                              },
                              child: IgnorePointer(
                                ignoring: !_hudVisible,
                                child: RepaintBoundary(
                                  child: Theme(
                                    data: t.isDark
                                        ? Theme.of(context)
                                        : AppTheme.dark(
                                            accent: t.accent,
                                            glassIntensity: t.reduceEffects
                                                ? 0
                                                : null,
                                          ),
                                    child: Column(
                                      children: [
                                        _PlayerTopBar(
                                          item: item,
                                          partIndex:
                                              _controller.currentPartIndex,
                                          partCount:
                                              _controller.partQueue.length,
                                          isDirectPlaying:
                                              _controller.isDirectPlaying,
                                          activeHwdec: _controller.activeHwdec,
                                          didFallbackToSoftware:
                                              _controller.didFallbackToSoftware,
                                          didFallbackToTranscode: _controller
                                              .didFallbackToTranscode,
                                          onBack: _exitPlayer,
                                          window: window,
                                        ),
                                        const Spacer(),
                                        _PlayerBottomHud(
                                          controller: _controller,
                                          duration: dur,
                                          scrubbing: _scrubbing,
                                          scrubValue: _scrubValue,
                                          onScrubStart: () {
                                            _hideTimer?.cancel();
                                            setState(() => _scrubbing = true);
                                          },
                                          onScrubUpdate: (v) =>
                                              setState(() => _scrubValue = v),
                                          onScrubEnd: (v) {
                                            setState(() {
                                              _scrubbing = false;
                                              _scrubValue = null;
                                            });
                                            if (dur > Duration.zero) {
                                              unawaited(
                                                _controller.seek(
                                                  Duration(
                                                    milliseconds:
                                                        (dur.inMilliseconds * v)
                                                            .round(),
                                                  ),
                                                ),
                                              );
                                            }
                                            _focusNode.requestFocus();
                                            _armHideTimer();
                                          },
                                          chaptersKey: _chaptersKey,
                                          partsKey: _partsKey,
                                          episodesKey: _episodesKey,
                                          versionKey: _versionKey,
                                          audioKey: _audioKey,
                                          subtitlesKey: _subtitlesKey,
                                          qualityKey: _qualityKey,
                                          speedKey: _speedKey,
                                          onChapters: _showChaptersMenu,
                                          onParts: _showPartsMenu,
                                          onEpisodes: _showEpisodesMenu,
                                          onVersion: _showVersionMenu,
                                          onAudio: _showAudioMenu,
                                          onSubtitles: _showSubtitleMenu,
                                          onQuality: _showQualityMenu,
                                          onSpeed: _showSpeedMenu,
                                          onInteraction: _armHideTimer,
                                          window: window,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PlayerTopBar extends StatelessWidget {
  final JellyfinItem item;
  final int partIndex;
  final int partCount;
  final bool isDirectPlaying;
  final String? activeHwdec;
  final bool didFallbackToSoftware;
  final bool didFallbackToTranscode;
  final VoidCallback onBack;
  final WindowStateNotifier window;

  const _PlayerTopBar({
    required this.item,
    required this.partIndex,
    required this.partCount,
    required this.isDirectPlaying,
    required this.activeHwdec,
    required this.didFallbackToSoftware,
    required this.didFallbackToTranscode,
    required this.onBack,
    required this.window,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final t = context.tokens;
    final isMac = defaultTargetPlatform == TargetPlatform.macOS;
    final title = [
      if (item.seriesName != null) item.seriesName!,
      if (item.episodeCode != null) item.episodeCode!,
      item.name,
      if (partCount > 1) l10n.jfDetailPartLabel(partIndex + 1),
    ].join(' · ');
    final String badgeLabel;
    final Color badgeColor;
    if (isDirectPlaying) {
      if (didFallbackToSoftware) {
        badgeColor = t.warning;
        badgeLabel = l10n.jfPlayerDirectPlaySwBadge;
      } else {
        badgeColor = t.success;
        badgeLabel = activeHwdec != null
            ? l10n.jfPlayerDirectPlayHwBadge(activeHwdec!.toUpperCase())
            : l10n.jfPlayerDirectPlayBadge;
      }
    } else if (didFallbackToTranscode) {
      badgeColor = t.warning;
      badgeLabel = l10n.jfPlayerTranscodeFallbackBadge;
    } else {
      badgeColor = t.accent;
      badgeLabel = l10n.jfPlayerTranscodeBadge;
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            AppPalette.terminalChrome.withValues(alpha: 0.88),
            AppPalette.terminalChrome.withValues(alpha: 0.55),
            AppPalette.terminalChrome.withValues(alpha: 0),
          ],
        ),
      ),
      child: SizedBox(
        height: AppSizes.topBar,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: (_) => window.startDragging(),
                onDoubleTap: window.toggleMaximize,
                onSecondaryTapUp: (d) =>
                    window.showSystemMenu(d.globalPosition),
              ),
            ),
            Row(
              children: [
                SizedBox(
                  width: isMac && !window.isFullScreen
                      ? AppSizes.macTrafficLightInset
                      : AppSizes.topBarLeftInset,
                ),
                AppButton(
                  label: l10n.back,
                  icon: Icons.arrow_back_rounded,
                  height: AppSizes.controlSm,
                  onPressed: onBack,
                ),
                const SizedBox(width: AppSpacing.md12),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypeScale.bodyStrong.copyWith(
                      color: AppPalette.onTerminal,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                AppTag(label: badgeLabel, color: badgeColor, mono: true),
                if (!isMac) ...[
                  const AppVerticalDivider(),
                  WindowCaptionButtons(window: window),
                ] else
                  const SizedBox(width: AppSizes.topBarLeftInset),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PlayerBottomHud extends StatelessWidget {
  final JellyfinPlaybackController controller;
  final Duration duration;
  final bool scrubbing;
  final double? scrubValue;
  final VoidCallback onScrubStart;
  final ValueChanged<double> onScrubUpdate;
  final ValueChanged<double> onScrubEnd;

  final GlobalKey chaptersKey;
  final GlobalKey partsKey;
  final GlobalKey episodesKey;
  final GlobalKey versionKey;
  final GlobalKey audioKey;
  final GlobalKey subtitlesKey;
  final GlobalKey qualityKey;
  final GlobalKey speedKey;

  final VoidCallback onChapters;
  final VoidCallback onParts;
  final VoidCallback onEpisodes;
  final VoidCallback onVersion;
  final VoidCallback onAudio;
  final VoidCallback onSubtitles;
  final VoidCallback onQuality;
  final VoidCallback onSpeed;
  final VoidCallback onInteraction;
  final WindowStateNotifier window;

  const _PlayerBottomHud({
    required this.controller,
    required this.duration,
    required this.scrubbing,
    required this.scrubValue,
    required this.onScrubStart,
    required this.onScrubUpdate,
    required this.onScrubEnd,
    required this.chaptersKey,
    required this.partsKey,
    required this.episodesKey,
    required this.versionKey,
    required this.audioKey,
    required this.subtitlesKey,
    required this.qualityKey,
    required this.speedKey,
    required this.onChapters,
    required this.onParts,
    required this.onEpisodes,
    required this.onVersion,
    required this.onAudio,
    required this.onSubtitles,
    required this.onQuality,
    required this.onSpeed,
    required this.onInteraction,
    required this.window,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final t = context.tokens;
    final durMs = duration.inMilliseconds;

    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [
            AppPalette.terminalChrome.withValues(alpha: 0.92),
            AppPalette.terminalChrome.withValues(alpha: 0.72),
            AppPalette.terminalChrome.withValues(alpha: 0),
          ],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.xl24,
          AppSpacing.lg,
          AppSpacing.xl24,
          AppSpacing.lg,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ValueListenableBuilder<Duration>(
              valueListenable: controller.positionNotifier,
              builder: (_, pos, _) {
                final fraction = durMs <= 0
                    ? 0.0
                    : (scrubbing && scrubValue != null
                          ? scrubValue!
                          : (pos.inMilliseconds / durMs).clamp(0.0, 1.0));
                return _ChapterSeekBar(
                  fraction: fraction,
                  duration: duration,
                  chapters: controller.chapters,
                  onScrubStart: onScrubStart,
                  onScrubUpdate: onScrubUpdate,
                  onScrubEnd: onScrubEnd,
                );
              },
            ),
            const SizedBox(height: AppSpacing.xs),
            Row(
              children: [
                ValueListenableBuilder<Duration>(
                  valueListenable: controller.positionNotifier,
                  builder: (_, pos, _) {
                    final displayedPos =
                        (scrubbing && scrubValue != null && durMs > 0)
                        ? Duration(milliseconds: (durMs * scrubValue!).round())
                        : pos;
                    return Text(
                      formatPlaybackDuration(displayedPos),
                      style: t.monoSmall.copyWith(color: AppPalette.onTerminal),
                    );
                  },
                ),
                const SizedBox(width: AppSpacing.xs),
                Text(
                  '/',
                  style: t.monoSmall.copyWith(
                    color: AppPalette.onTerminalFaint,
                  ),
                ),
                const SizedBox(width: AppSpacing.xs),
                Text(
                  formatPlaybackDuration(duration),
                  style: t.monoSmall.copyWith(
                    color: AppPalette.onTerminalMuted,
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                AppIconButton(
                  icon: controller.isPlaying
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  onPressed: () {
                    onInteraction();
                    unawaited(controller.togglePlayPause());
                  },
                ),
                const SizedBox(width: AppSpacing.xs),
                AppIconButton(
                  icon: Icons.replay_10_rounded,
                  onPressed: () {
                    onInteraction();
                    unawaited(
                      controller.seekRelative(const Duration(seconds: -10)),
                    );
                  },
                ),
                const SizedBox(width: AppSpacing.xs),
                AppIconButton(
                  icon: Icons.forward_10_rounded,
                  onPressed: () {
                    onInteraction();
                    unawaited(
                      controller.seekRelative(const Duration(seconds: 10)),
                    );
                  },
                ),
                if (controller.hasEpisodeQueue) ...[
                  const SizedBox(width: AppSpacing.xs),
                  AppIconButton(
                    icon: Icons.skip_previous_rounded,
                    onPressed: controller.currentEpisodeIndex > 0
                        ? () {
                            onInteraction();
                            unawaited(
                              controller.selectEpisode(
                                controller.currentEpisodeIndex - 1,
                              ),
                            );
                          }
                        : null,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  AppIconButton(
                    icon: Icons.skip_next_rounded,
                    onPressed:
                        controller.currentEpisodeIndex + 1 <
                            controller.episodeQueue.length
                        ? () {
                            onInteraction();
                            unawaited(
                              controller.selectEpisode(
                                controller.currentEpisodeIndex + 1,
                              ),
                            );
                          }
                        : null,
                  ),
                ],
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          AppIconButton(
                            icon: controller.volume <= 0
                                ? Icons.volume_off_rounded
                                : Icons.volume_up_rounded,
                            tooltip: controller.volume <= 0
                                ? l10n.jfPlayerUnmute
                                : l10n.jfPlayerMute,
                            onPressed: () {
                              onInteraction();
                              unawaited(
                                controller.setVolume(
                                  controller.volume <= 0 ? 100 : 0,
                                ),
                              );
                            },
                          ),
                          SizedBox(
                            // Fixed compact volume slider width from prototype player HUD.
                            width: 90,
                            child: Focus(
                              canRequestFocus: false,
                              descendantsAreFocusable: false,
                              child: Slider(
                                value: controller.volume.clamp(0, 100),
                                max: 100,
                                onChanged: (v) {
                                  onInteraction();
                                  unawaited(controller.setVolume(v));
                                },
                              ),
                            ),
                          ),
                          if (controller.chapters.isNotEmpty) ...[
                            const SizedBox(width: AppSpacing.xs),
                            KeyedSubtree(
                              key: chaptersKey,
                              child: AppButton(
                                label: l10n.jfPlayerChapters,
                                height: AppSizes.controlSm,
                                onPressed: onChapters,
                              ),
                            ),
                          ],
                          if (controller.hasMultipleParts) ...[
                            const SizedBox(width: AppSpacing.xs),
                            KeyedSubtree(
                              key: partsKey,
                              child: AppButton(
                                label: l10n.jfPlayerParts,
                                height: AppSizes.controlSm,
                                onPressed: onParts,
                              ),
                            ),
                          ],
                          if (controller.hasEpisodeQueue) ...[
                            const SizedBox(width: AppSpacing.xs),
                            KeyedSubtree(
                              key: episodesKey,
                              child: AppButton(
                                label: l10n.jfPlayerEpisodes,
                                height: AppSizes.controlSm,
                                onPressed: onEpisodes,
                              ),
                            ),
                          ],
                          if (controller.availableMediaSources.length > 1) ...[
                            const SizedBox(width: AppSpacing.xs),
                            KeyedSubtree(
                              key: versionKey,
                              child: AppButton(
                                label: l10n.jfPlayerVersion,
                                height: AppSizes.controlSm,
                                onPressed: onVersion,
                              ),
                            ),
                          ],
                          const SizedBox(width: AppSpacing.xs),
                          KeyedSubtree(
                            key: audioKey,
                            child: AppButton(
                              label: l10n.jfPlayerAudio,
                              icon: Icons.audiotrack_rounded,
                              height: AppSizes.controlSm,
                              onPressed: controller.audioStreams.isNotEmpty
                                  ? onAudio
                                  : null,
                            ),
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          KeyedSubtree(
                            key: subtitlesKey,
                            child: AppButton(
                              label: l10n.jfPlayerSubtitles,
                              icon: Icons.closed_caption_rounded,
                              height: AppSizes.controlSm,
                              onPressed: onSubtitles,
                            ),
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          KeyedSubtree(
                            key: qualityKey,
                            child: AppButton(
                              label: l10n.jfPlayerQuality,
                              height: AppSizes.controlSm,
                              onPressed: onQuality,
                            ),
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          KeyedSubtree(
                            key: speedKey,
                            child: AppButton(
                              label: '${controller.rate}x',
                              height: AppSizes.controlSm,
                              onPressed: onSpeed,
                            ),
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          AppIconButton(
                            icon: window.isMaximized
                                ? Icons.fullscreen_exit_rounded
                                : Icons.fullscreen_rounded,
                            tooltip: window.isMaximized
                                ? l10n.jfPlayerExitFullscreen
                                : l10n.jfPlayerFullscreen,
                            onPressed: () => window.toggleMaximize(),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ChapterSeekBar extends StatelessWidget {
  final double fraction;
  final Duration duration;
  final List<JellyfinChapter> chapters;
  final VoidCallback onScrubStart;
  final ValueChanged<double> onScrubUpdate;
  final ValueChanged<double> onScrubEnd;

  const _ChapterSeekBar({
    required this.fraction,
    required this.duration,
    required this.chapters,
    required this.onScrubStart,
    required this.onScrubUpdate,
    required this.onScrubEnd,
  });

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final durMs = duration.inMilliseconds;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth <= 0 ? 1.0 : constraints.maxWidth;
        return Stack(
          alignment: Alignment.centerLeft,
          children: [
            Focus(
              canRequestFocus: false,
              descendantsAreFocusable: false,
              child: Slider(
                value: fraction.clamp(0.0, 1.0),
                onChangeStart: (_) => onScrubStart(),
                onChanged: onScrubUpdate,
                onChangeEnd: onScrubEnd,
              ),
            ),
            if (durMs > 0 && chapters.isNotEmpty)
              IgnorePointer(
                child: SizedBox(
                  width: width,
                  height: AppSizes.controlXs,
                  child: Stack(
                    children: [
                      for (final ch in chapters)
                        if (ch.startPositionTicks > 0)
                          Positioned(
                            left:
                                (ch.startPosition.inMilliseconds / durMs).clamp(
                                      0.0,
                                      1.0,
                                    ) *
                                    width -
                                1,
                            top: 8,
                            bottom: 8,
                            child: Container(
                              width: 2,
                              color: t.warning.withValues(alpha: 0.9),
                            ),
                          ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _NextUpOverlayCard extends StatelessWidget {
  final JellyfinItem item;
  final bool isPart;
  final int seconds;
  final VoidCallback onPlayNow;
  final VoidCallback onCancel;

  const _NextUpOverlayCard({
    required this.item,
    required this.isPart,
    required this.seconds,
    required this.onPlayNow,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final t = context.tokens;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: AppSizes.popoverWidth),
      child: _PlayerOverlaySurface(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              isPart ? l10n.jfPlayerNextPartTitle : l10n.jfPlayerNextUpTitle,
              style: AppTypeScale.groupLabel.copyWith(color: t.accentText),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              item.episodeCode == null
                  ? item.name
                  : '${item.episodeCode} · ${item.name}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppTypeScale.title.copyWith(color: t.textTitle),
            ),
            const SizedBox(height: AppSpacing.md),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                AppButton(
                  label: l10n.cancel,
                  height: AppSizes.controlSm,
                  onPressed: onCancel,
                ),
                const SizedBox(width: AppSpacing.sm),
                AppButton.primary(
                  label: l10n.jfPlayerPlayNow(seconds),
                  icon: Icons.play_arrow_rounded,
                  height: AppSizes.controlSm,
                  onPressed: onPlayNow,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PlayerOverlaySurface extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;

  const _PlayerOverlaySurface({required this.child, required this.padding});

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: t.strokeStrong),
        boxShadow: t.elevation.window,
      ),
      child: Padding(padding: padding, child: child),
    );
  }
}
