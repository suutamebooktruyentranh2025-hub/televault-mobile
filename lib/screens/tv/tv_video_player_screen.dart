import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:provider/provider.dart';

import '../../models/vault_entry.dart';
import '../../models/video_player_preferences.dart';
import '../../providers/app_settings_provider.dart';
import '../../providers/tv_session_provider.dart';
import '../../services/crypto/encrypted_video_proxy_server.dart';
import '../../services/readers/external_subtitle_loader.dart';
import '../../services/telegram/video_source.dart';
import '../../services/tv/tv_watch_history_store.dart';
import '../../utils/video_playback_resume.dart';
import '../../utils/video_subtitle_discovery.dart';
import '../../utils/video_subtitle_style.dart';
import '../../widgets/tv/tv_focusable_card.dart';

enum _TvPlayerModal { none, subtitles, speed, audio }

/// Remote-first Android TV video player reusing `media_kit`, `TelegramVideoSource`,
/// and `video_playback_resume.dart`.
///
/// - 3-level debounced Back handling: close modal -> hide OSD -> exit player.
/// - Focus-trapped modals for Subtitles (+ font size), Speed, and Audio tracks.
/// - Reliable resume with surface-reset recovery and anti-clobber persistence guard.
/// - Immediately stops and pops if the active vault is revoked or locked mid-playback.
class TvVideoPlayerScreen extends StatefulWidget {
  const TvVideoPlayerScreen({
    super.key,
    required this.chatId,
    required this.entry,
    @visibleForTesting this.ensureMediaKitInitialized,
    @visibleForTesting this.forceControlsForTest = false,
  });

  final int chatId;
  final VaultEntry entry;
  final VoidCallback? ensureMediaKitInitialized;
  final bool forceControlsForTest;

  @override
  State<TvVideoPlayerScreen> createState() => _TvVideoPlayerScreenState();
}

class _TvVideoPlayerScreenState extends State<TvVideoPlayerScreen> {
  static const int _maxSnapBackRecoveries = 3;
  static const List<double> _speedPresets = <double>[
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    1.75,
    2.0,
  ];
  static const List<({String label, double size})> _subtitleSizePresets = [
    (label: 'Nhỏ', size: 22.0),
    (label: 'Vừa', size: 28.0),
    (label: 'Lớn', size: 36.0),
  ];

  Player? _player;
  VideoController? _controller;
  TelegramVideoSource? _source;
  EncryptedVideoSession? _proxyServer;
  StreamSubscription<int?>? _revSub;
  Timer? _hideTimer;
  Timer? _saveTimer;
  Timer? _seekHudTimer;
  String? _seekHudText;

  final FocusNode _playerFocusNode = FocusNode();
  final FocusNode _playPauseFocusNode = FocusNode();
  final FocusNode _modalFirstFocusNode = FocusNode();

  bool _showControls = true;
  bool _exiting = false;
  DateTime? _lastBackActionAt;
  _TvPlayerModal _activeModal = _TvPlayerModal.none;
  bool _loading = true;
  bool _playing = false;
  String? _error;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  double _playbackRate = 1.0;
  VideoFitMode _fitMode = VideoFitMode.contain;
  VideoSubtitleFont _subtitleFont = VideoSubtitleFont.system;
  double _subtitleFontSize = 28.0;
  String? _activeSubtitleId;
  String? _activeAudioId;
  List<SubtitleTrack> _subtitleTracks = const <SubtitleTrack>[];
  List<AudioTrack> _audioTracks = const <AudioTrack>[];

  // External subtitles (e.g. .srt / .ass / .vtt in the same folder or subs/)
  List<ExternalSubtitleCandidate> _externalSubtitles =
      const <ExternalSubtitleCandidate>[];
  ExternalSubtitleLoader? _externalSubtitleLoader;
  String? _activeExternalSubtitleId;
  String? _loadingExternalSubtitleId;
  bool _didAutoLoadSubtitle = false;
  bool _userSelectedSubtitle = false;

  // Resume & anti-clobber state
  int _targetResumeMs = 0;
  bool _resumeSettled = true;
  bool _userHasSeeked = false;
  int _lastPositionMs = 0;
  int _snapBackRecoveries = 0;
  DateTime? _resumeGuardUntil;

  @override
  void initState() {
    super.initState();
    final tv = context.read<TvSessionProvider>();
    final settings = context.read<AppSettingsProvider>();
    _subtitleFont = tv.subtitleFont;
    _subtitleFontSize = tv.subtitleFontSize;
    _externalSubtitles = discoverExternalSubtitles(
      videoEntry: widget.entry,
      vaultEntries: tv.activeEntries,
      preferredLanguage: settings.locale.name,
    );
    if (tv.tdClient != null) {
      _externalSubtitleLoader = ExternalSubtitleLoader(
        chatId: widget.chatId,
        td: tv.tdClient,
      );
    }
    _revSub = tv.revocationEvents.listen((id) {
      if (!mounted) return;
      if (id == null || id == widget.chatId) {
        unawaited(_stopAndExit());
      }
    });
    unawaited(_initPlayer());
  }

  Future<void> _initPlayer() async {
    final tv = context.read<TvSessionProvider>();
    final td = tv.tdClient;
    if (td == null) {
      setState(() {
        _loading = false;
        _error = 'TDLib chưa sẵn sàng để phát video.';
      });
      return;
    }
    try {
      await tv.offlineThumbnailService
          ?.cancelActiveRemotePreview()
          .timeout(const Duration(milliseconds: 500));
    } catch (_) {}
    try {
      final parts = widget.entry.parts;
      final source = TelegramVideoSource(
        td: td,
        size: widget.entry.size,
        cacheBudget: 16 * 1024 * 1024,
        parts: parts != null && parts.isNotEmpty
            ? parts
            : [
                VaultFilePart(
                  messageId: widget.entry.messageId,
                  offset: 0,
                  size: widget.entry.size,
                ),
              ],
        resolve: (messageId) async {
          final message = await td.send({
            '@type': 'getMessage',
            'chat_id': widget.chatId,
            'message_id': messageId,
          });
          final id = _extractFileId(message);
          if (id == null) {
            throw const FormatException('Missing video document');
          }
          return id;
        },
      );
      _source = source;

      final proxy = await EncryptedVideoProxyServer.startStream(
        name: widget.entry.name,
        size: widget.entry.size,
        read: source.read,
      );
      _proxyServer = proxy;

      (widget.ensureMediaKitInitialized ?? MediaKit.ensureInitialized)();
      final player = Player();
      final controller = VideoController(player);
      _player = player;
      _controller = controller;

      final saved = tv.accountId != null
          ? await tv.historyStore?.getProgress(
              accountId: tv.accountId!,
              chatId: widget.chatId,
              messageId: widget.entry.messageId,
            )
          : null;
      final resumeMs = resolveResumePositionMs(
        savedPositionMs: saved?.positionMs ?? 0,
        savedDurationMs: saved?.durationMs ?? 0,
      );
      _targetResumeMs = resumeMs;
      _resumeSettled = resumeMs <= 0;
      _userHasSeeked = false;
      _lastPositionMs = 0;
      _snapBackRecoveries = 0;
      _resumeGuardUntil =
          resumeMs > 0 ? DateTime.now().add(const Duration(seconds: 8)) : null;

      player.stream.playing.listen((v) {
        if (mounted) setState(() => _playing = v);
      });
      player.stream.position.listen((v) {
        if (!mounted) return;
        final posMs = v.inMilliseconds;
        final prevPosMs = _lastPositionMs;
        if (posMs > 0 || _userHasSeeked) {
          _lastPositionMs = posMs;
        }
        final durMs = _duration.inMilliseconds;
        final now = DateTime.now();
        final withinGuard =
            _resumeGuardUntil != null && now.isBefore(_resumeGuardUntil!);

        if (_targetResumeMs > 0 && !_userHasSeeked) {
          if ((posMs - _targetResumeMs).abs() <= kVideoResumeSeekToleranceMs) {
            _resumeSettled = true;
          } else if (_snapBackRecoveries < _maxSnapBackRecoveries &&
              shouldRecoverFromUnexpectedReset(
                targetResumeMs: _targetResumeMs,
                currentPositionMs: posMs,
                lastPositionMs: prevPosMs,
                durationMs: durMs,
                userHasSeeked: _userHasSeeked,
                isCompleted: false,
                withinStartupGuardWindow: withinGuard,
              )) {
            _snapBackRecoveries++;
            unawaited(player.seek(Duration(milliseconds: _targetResumeMs)));
            return;
          } else if (!_resumeSettled &&
              withinGuard &&
              shouldApplyFallbackSeek(
                targetResumeMs: _targetResumeMs,
                currentPositionMs: posMs,
                durationMs: durMs,
                userHasSeeked: _userHasSeeked,
              )) {
            _snapBackRecoveries++;
            unawaited(player.seek(Duration(milliseconds: _targetResumeMs)));
          }
        }
        setState(() => _position = v);
      });
      player.stream.duration.listen((v) {
        if (!mounted) return;
        setState(() => _duration = v);
        if (v > Duration.zero && !_didAutoLoadSubtitle) {
          _didAutoLoadSubtitle = true;
          final best = _externalSubtitles
              .where((c) => c.shouldAutoSelect)
              .firstOrNull;
          if (best != null && !_userSelectedSubtitle) {
            unawaited(_selectExternalSubtitle(best, userInitiated: false));
          }
        }
      });
      player.stream.track.listen((track) {
        if (!mounted) return;
        setState(() {
          if (track.audio.id != 'auto' && track.audio.id != 'no') {
            _activeAudioId = track.audio.id;
          }
          if (_activeExternalSubtitleId == null) {
            _activeSubtitleId =
                (track.subtitle.id == 'no' || track.subtitle.id == 'auto')
                    ? null
                    : track.subtitle.id;
          }
        });
      });
      player.stream.tracks.listen((tracks) {
        if (mounted) {
          setState(() {
            _subtitleTracks = tracks.subtitle
                .where((t) => t.id != 'auto' && t.id != 'no')
                .toList();
            _audioTracks = tracks.audio
                .where((t) => t.id != 'auto' && t.id != 'no')
                .toList();
          });
        }
      });

      await player.open(
        Media(
          proxy.streamUri.toString(),
          start: resumeMs > 0 ? Duration(milliseconds: resumeMs) : null,
        ),
      );

      _saveTimer = Timer.periodic(
        const Duration(seconds: 5),
        (_) => unawaited(_persistProgress()),
      );
      _scheduleAutoHide();
      if (mounted) setState(() => _loading = false);
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = e.toString();
        });
      }
    }
  }

  Future<void> _persistProgress() async {
    if (!mounted) return;
    final tv = context.read<TvSessionProvider>();
    final accId = tv.accountId;
    final durMs = _duration.inMilliseconds;
    final rawPosMs = _position.inMilliseconds > 0
        ? _position.inMilliseconds
        : _lastPositionMs;
    if (accId == null || durMs <= 0) return;
    if (!shouldPersistPlaybackPosition(
      positionMs: rawPosMs,
      durationMs: durMs,
      pendingResumeMs: _targetResumeMs,
      resumeSettled: _resumeSettled,
      userHasSeeked: _userHasSeeked,
    )) {
      return;
    }
    final pos = computePersistedPositionMs(
      positionMs: rawPosMs,
      durationMs: durMs,
    );
    await tv.saveWatchProgress(TvWatchHistoryEntry(
      accountId: accId,
      chatId: widget.chatId,
      messageId: widget.entry.messageId,
      title: widget.entry.name,
      positionMs: pos,
      durationMs: durMs,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      completed: pos >= durMs,
    ));
  }

  void _focusPlayPause() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _showControls &&
          _activeModal == _TvPlayerModal.none &&
          _playPauseFocusNode.canRequestFocus) {
        _playPauseFocusNode.requestFocus();
      }
    });
  }

  void _focusPlayerRoot() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          !_showControls &&
          _activeModal == _TvPlayerModal.none &&
          _playerFocusNode.canRequestFocus) {
        _playerFocusNode.requestFocus();
      }
    });
  }

  void _openModal(_TvPlayerModal modal) {
    _hideTimer?.cancel();
    setState(() => _activeModal = modal);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _activeModal != _TvPlayerModal.none &&
          _modalFirstFocusNode.canRequestFocus) {
        _modalFirstFocusNode.requestFocus();
      }
    });
  }

  void _closeModal() {
    setState(() => _activeModal = _TvPlayerModal.none);
    _scheduleAutoHide();
    _focusPlayPause();
  }

  void _scheduleAutoHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 7), () {
      if (mounted && _playing && _activeModal == _TvPlayerModal.none) {
        setState(() => _showControls = false);
        _focusPlayerRoot();
      }
    });
  }

  void _toggleControls() {
    setState(() => _showControls = !_showControls);
    if (_showControls) {
      _scheduleAutoHide();
      _focusPlayPause();
    } else {
      _hideTimer?.cancel();
      _focusPlayerRoot();
    }
  }

  void _seekBy(Duration delta) {
    final player = _player;
    if (player == null) return;
    _userHasSeeked = true;
    _resumeSettled = true;
    final target = _position + delta;
    final clamped = target < Duration.zero
        ? Duration.zero
        : (_duration > Duration.zero && target > _duration ? _duration : target);
    unawaited(player.seek(clamped));
    final secs = delta.inSeconds;
    final label = secs >= 0 ? '+${secs}s »' : '« ${secs}s';
    _seekHudTimer?.cancel();
    setState(() {
      _position = clamped;
      _seekHudText = '$label  •  ${_fmt(clamped)}';
    });
    _seekHudTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _seekHudText = null);
    });
    _scheduleAutoHide();
  }

  void _handleBack() {
    // Debounce duplicate KeyDownEvent(goBack) + PopScope callbacks on Android TV.
    final now = DateTime.now();
    if (_lastBackActionAt != null &&
        now.difference(_lastBackActionAt!) < const Duration(milliseconds: 250)) {
      return;
    }
    _lastBackActionAt = now;

    // Level 1: close active modal.
    if (_activeModal != _TvPlayerModal.none) {
      _closeModal();
      return;
    }
    // Level 2: hide OSD bar before exiting video.
    final osdVisible =
        _showControls && (_error == null || widget.forceControlsForTest);
    if (osdVisible) {
      _hideTimer?.cancel();
      setState(() => _showControls = false);
      _focusPlayerRoot();
      return;
    }
    // Level 3: save progress and exit video.
    unawaited(_stopAndExit());
  }

  Future<void> _stopAndExit() async {
    if (_exiting) return;
    _exiting = true;
    try {
      await _persistProgress().timeout(const Duration(seconds: 2));
    } catch (_) {}
    try {
      await _player?.stop().timeout(const Duration(seconds: 2));
    } catch (_) {}
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route != null && route.isCurrent && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  String _fitModeLabel(VideoFitMode mode) => switch (mode) {
        VideoFitMode.contain => 'Vừa khung',
        VideoFitMode.cover => 'Lấp đầy',
        VideoFitMode.fill => 'Kéo giãn',
      };

  int? _extractFileId(Map<String, dynamic> msg) {
    final content = msg['content'] as Map<String, dynamic>?;
    final type = content?['@type'];
    final Map<String, dynamic>? file;
    if (type == 'messageDocument') {
      file = (content!['document'] as Map<String, dynamic>?)?['document']
          as Map<String, dynamic>?;
    } else if (type == 'messageVideo') {
      file = (content!['video'] as Map<String, dynamic>?)?['video']
          as Map<String, dynamic>?;
    } else {
      return null;
    }
    final id = file?['id'];
    if (id is num) return id.toInt();
    return null;
  }

  Future<void> _selectExternalSubtitle(
    ExternalSubtitleCandidate candidate, {
    required bool userInitiated,
  }) async {
    final player = _player;
    if (player == null) return;
    if (userInitiated) _userSelectedSubtitle = true;
    setState(() => _loadingExternalSubtitleId = candidate.id);

    String? localPath;
    try {
      localPath = _externalSubtitleLoader != null
          ? await _externalSubtitleLoader!.resolveToLocalFile(candidate)
          : candidate.localPath;
    } catch (e) {
      debugPrint('[TvVideoPlayer] external subtitle load failed: $e');
      localPath = null;
    }

    if (!mounted || (!userInitiated && _userSelectedSubtitle)) return;
    if (localPath == null ||
        localPath.isEmpty ||
        !File(localPath).existsSync()) {
      setState(() {
        if (_loadingExternalSubtitleId == candidate.id) {
          _loadingExternalSubtitleId = null;
        }
      });
      if (userInitiated) _closeModal();
      return;
    }

    try {
      await player.setSubtitleTrack(
        SubtitleTrack.uri(
          Uri.file(localPath).toString(),
          title: candidate.label,
          language: candidate.languageCode,
        ),
      );
      if (!mounted) return;
      setState(() {
        _activeExternalSubtitleId = candidate.id;
        _activeSubtitleId = null;
        _loadingExternalSubtitleId = null;
      });
    } catch (e) {
      debugPrint('[TvVideoPlayer] setSubtitleTrack failed: $e');
      if (!mounted) return;
      setState(() {
        if (_loadingExternalSubtitleId == candidate.id) {
          _loadingExternalSubtitleId = null;
        }
      });
    }
    if (userInitiated && mounted) _closeModal();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _saveTimer?.cancel();
    _seekHudTimer?.cancel();
    _revSub?.cancel();
    _playerFocusNode.dispose();
    _playPauseFocusNode.dispose();
    _modalFirstFocusNode.dispose();
    unawaited(_externalSubtitleLoader?.dispose());
    unawaited(_player?.dispose());
    unawaited(_source?.dispose());
    unawaited(_proxyServer?.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final hasModal = _activeModal != _TvPlayerModal.none;
    final showOsd =
        _showControls && (_error == null || widget.forceControlsForTest);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _handleBack();
      },
      child: Focus(
        focusNode: _playerFocusNode,
        canRequestFocus: !showOsd && !hasModal,
        skipTraversal: showOsd || hasModal,
        autofocus: !showOsd && !hasModal,
        onKeyEvent: (_, event) {
          if (event is! KeyDownEvent) return KeyEventResult.ignored;
          final key = event.logicalKey;
          if (key == LogicalKeyboardKey.escape ||
              key == LogicalKeyboardKey.goBack) {
            _handleBack();
            return KeyEventResult.handled;
          }
          if (hasModal) return KeyEventResult.ignored;
          if (key == LogicalKeyboardKey.mediaPlayPause) {
            _player?.playOrPause();
            return KeyEventResult.handled;
          }
          if (!showOsd) {
            if (key == LogicalKeyboardKey.select ||
                key == LogicalKeyboardKey.enter ||
                key == LogicalKeyboardKey.arrowUp ||
                key == LogicalKeyboardKey.arrowDown) {
              _toggleControls();
              return KeyEventResult.handled;
            }
            if (key == LogicalKeyboardKey.arrowRight) {
              _seekBy(const Duration(seconds: 10));
              return KeyEventResult.handled;
            }
            if (key == LogicalKeyboardKey.arrowLeft) {
              _seekBy(const Duration(seconds: -10));
              return KeyEventResult.handled;
            }
          }
          // When OSD is visible, let D-pad Left/Right traverse the control bar
          // freely so the user can focus Subtitles, Speed, Audio, and Fit buttons.
          return KeyEventResult.ignored;
        },
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            fit: StackFit.expand,
            children: [
              if (_controller != null)
                Video(
                  controller: _controller!,
                  controls: NoVideoControls,
                  fit: _fitMode.boxFit,
                  subtitleViewConfiguration: SubtitleViewConfiguration(
                    style: buildVideoSubtitleTextStyle(
                      font: _subtitleFont,
                      fontSize: _subtitleFontSize,
                    ),
                    textAlign: TextAlign.center,
                    padding: const EdgeInsets.fromLTRB(32, 0, 32, 36),
                  ),
                ),
              if (_loading)
                const Center(
                  child: CircularProgressIndicator(
                    color: TvThemeColors.primaryCta,
                  ),
                ),
              if (_error != null && !widget.forceControlsForTest)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '${settings.t('tv_video_error')}\n$_error',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                          ),
                        ),
                        const SizedBox(height: 18),
                        TvFocusableCard(
                          autofocus: true,
                          backgroundColor: TvThemeColors.primaryCta,
                          borderRadius: BorderRadius.circular(10),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 22,
                            vertical: 10,
                          ),
                          onPressed: () => unawaited(_stopAndExit()),
                          child: const Text(
                            'Quay lại',
                            style: TextStyle(
                              color: TvThemeColors.primaryCtaText,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (showOsd && !hasModal)
                Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black54,
                        Colors.transparent,
                        Colors.black87,
                      ],
                    ),
                  ),
                  padding: const EdgeInsets.all(32),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.entry.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                      const Spacer(),
                      LinearProgressIndicator(
                        value: _duration.inMilliseconds > 0
                            ? (_position.inMilliseconds /
                                    _duration.inMilliseconds)
                                .clamp(0.0, 1.0)
                            : 0,
                        color: TvThemeColors.progressBar,
                        backgroundColor: Colors.white24,
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  TvFocusableCard(
                                    focusNode: _playPauseFocusNode,
                                    autofocus: true,
                                    backgroundColor: TvThemeColors.primaryCta,
                                    borderRadius: BorderRadius.circular(10),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 18,
                                      vertical: 10,
                                    ),
                                    onFocusChange: (focused) {
                                      if (focused) _scheduleAutoHide();
                                    },
                                    onPressed: () {
                                      _player?.playOrPause();
                                      _scheduleAutoHide();
                                    },
                                    child: Icon(
                                      _playing
                                          ? Icons.pause_rounded
                                          : Icons.play_arrow_rounded,
                                      color: TvThemeColors.primaryCtaText,
                                      size: 24,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  _osdChip(
                                    icon: Icons.subtitles_outlined,
                                    label: settings.t('tv_video_subtitles'),
                                    onPressed: () =>
                                        _openModal(_TvPlayerModal.subtitles),
                                  ),
                                  const SizedBox(width: 8),
                                  _osdChip(
                                    icon: Icons.speed_rounded,
                                    label: '${_playbackRate}x',
                                    onPressed: () =>
                                        _openModal(_TvPlayerModal.speed),
                                  ),
                                  if (_audioTracks.length > 1) ...[
                                    const SizedBox(width: 8),
                                    _osdChip(
                                      icon: Icons.audiotrack_outlined,
                                      label: 'Âm thanh',
                                      onPressed: () =>
                                          _openModal(_TvPlayerModal.audio),
                                    ),
                                  ],
                                  const SizedBox(width: 8),
                                  _osdChip(
                                    icon: Icons.aspect_ratio_rounded,
                                    label: _fitModeLabel(_fitMode),
                                    onPressed: () {
                                      setState(() => _fitMode = _fitMode.next);
                                      _scheduleAutoHide();
                                    },
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Text(
                            '${_fmt(_position)} / ${_fmt(_duration)}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        '← → chọn nút (khi ẩn thanh: tua ±10s)   •   Back ẩn thanh   •   Back lần 2 thoát',
                        style: TextStyle(
                          color: Colors.white60,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              if (_seekHudText != null)
                Positioned(
                  top: 28,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black87,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: Colors.white24),
                        ),
                        child: Text(
                          _seekHudText!,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (hasModal) _buildModalOverlay(settings),
            ],
          ),
        ),
      ),
    );
  }

  Widget _osdChip({
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
  }) =>
      TvFocusableCard(
        backgroundColor: TvThemeColors.surface,
        borderRadius: BorderRadius.circular(10),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        onFocusChange: (focused) {
          if (focused) _scheduleAutoHide();
        },
        onPressed: onPressed,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18, color: Colors.white),
            const SizedBox(width: 6),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      );

  Widget _buildModalOverlay(AppSettingsProvider settings) => FocusScope(
        autofocus: true,
        child: Container(
          color: Colors.black87,
          child: Center(
            child: Container(
              constraints: const BoxConstraints(maxWidth: 480, maxHeight: 540),
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: TvThemeColors.surfaceElevated,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: Colors.white12),
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    switch (_activeModal) {
                      _TvPlayerModal.subtitles => _buildSubtitlesModal(settings),
                      _TvPlayerModal.speed => _buildSpeedModal(),
                      _TvPlayerModal.audio => _buildAudioModal(),
                      _TvPlayerModal.none => const SizedBox.shrink(),
                    },
                    const SizedBox(height: 16),
                    const Text(
                      '↑↓ chọn   •   OK áp dụng   •   Back đóng',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white60,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

  Widget _modalOption({
    FocusNode? focusNode,
    bool autofocus = false,
    required String label,
    required bool selected,
    required VoidCallback onPressed,
  }) =>
      TvFocusableCard(
        focusNode: focusNode,
        autofocus: autofocus,
        scaleOnFocus: 1.02,
        backgroundColor:
            selected ? TvThemeColors.activePillBg : TvThemeColors.surface,
        borderRadius: BorderRadius.circular(10),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        onPressed: onPressed,
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
            if (selected)
              const Icon(
                Icons.check_circle_rounded,
                color: TvThemeColors.primaryCta,
                size: 20,
              ),
          ],
        ),
      );

  Widget _buildSubtitlesModal(AppSettingsProvider settings) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            settings.t('tv_video_subtitles'),
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 12),
          _modalOption(
            focusNode: _modalFirstFocusNode,
            autofocus: true,
            label: settings.t('tv_video_subtitles_off'),
            selected: _activeSubtitleId == null &&
                _activeExternalSubtitleId == null,
            onPressed: () {
              _userSelectedSubtitle = true;
              _activeExternalSubtitleId = null;
              _activeSubtitleId = null;
              unawaited(_player?.setSubtitleTrack(SubtitleTrack.no()));
              _closeModal();
            },
          ),
          for (final candidate in _externalSubtitles) ...[
            const SizedBox(height: 8),
            _modalOption(
              label: _loadingExternalSubtitleId == candidate.id
                  ? '${candidate.label} (Đang tải...)'
                  : candidate.label,
              selected: _activeExternalSubtitleId == candidate.id,
              onPressed: () {
                unawaited(
                  _selectExternalSubtitle(candidate, userInitiated: true),
                );
              },
            ),
          ],
          for (final track in _subtitleTracks) ...[
            const SizedBox(height: 8),
            _modalOption(
              label: track.title ?? track.language ?? track.id,
              selected: _activeExternalSubtitleId == null &&
                  _activeSubtitleId == track.id,
              onPressed: () {
                _userSelectedSubtitle = true;
                _activeExternalSubtitleId = null;
                _activeSubtitleId = track.id;
                unawaited(_player?.setSubtitleTrack(track));
                _closeModal();
              },
            ),
          ],
          const SizedBox(height: 16),
          const Text(
            'Cỡ chữ phụ đề',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: TvThemeColors.textMuted,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              for (final preset in _subtitleSizePresets)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: TvFocusableCard(
                      backgroundColor: _subtitleFontSize == preset.size
                          ? TvThemeColors.activePillBg
                          : TvThemeColors.surface,
                      borderRadius: BorderRadius.circular(10),
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      onPressed: () {
                        setState(() => _subtitleFontSize = preset.size);
                        unawaited(
                          context
                              .read<TvSessionProvider>()
                              .setSubtitleFontSize(preset.size),
                        );
                      },
                      child: Center(
                        child: Text(
                          preset.label,
                          style: TextStyle(
                            color: _subtitleFontSize == preset.size
                                ? TvThemeColors.primaryCta
                                : Colors.white,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 16),
          const Text(
            'Font chữ phụ đề',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: TvThemeColors.textMuted,
            ),
          ),
          const SizedBox(height: 8),
          for (var i = 0; i < VideoSubtitleFont.values.length; i += 2) ...[
            if (i > 0) const SizedBox(height: 8),
            Row(
              children: [
                for (var j = i;
                    j < i + 2 && j < VideoSubtitleFont.values.length;
                    j++)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: _subtitleFontChip(
                        settings,
                        VideoSubtitleFont.values[j],
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ],
      );

  Widget _subtitleFontChip(
    AppSettingsProvider settings,
    VideoSubtitleFont font,
  ) {
    final selected = _subtitleFont == font;
    final label = settings.locale.name == 'vi' ? font.labelVi : font.labelEn;
    return TvFocusableCard(
      scaleOnFocus: 1.02,
      backgroundColor:
          selected ? TvThemeColors.activePillBg : TvThemeColors.surface,
      borderRadius: BorderRadius.circular(10),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      onPressed: () {
        setState(() => _subtitleFont = font);
        unawaited(context.read<TvSessionProvider>().setSubtitleFont(font));
      },
      child: Center(
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontFamily: font.fallbackFamily,
            color: selected ? TvThemeColors.primaryCta : Colors.white,
            fontSize: 13,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }

  Widget _buildSpeedModal() => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Tốc độ phát',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < _speedPresets.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _modalOption(
              focusNode: i == 0 ? _modalFirstFocusNode : null,
              autofocus: i == 0,
              label: _speedPresets[i] == 1.0
                  ? '1.0x (Bình thường)'
                  : '${_speedPresets[i]}x',
              selected: _playbackRate == _speedPresets[i],
              onPressed: () {
                final rate = _speedPresets[i];
                unawaited(_player?.setRate(rate));
                _playbackRate = rate;
                _closeModal();
              },
            ),
          ],
        ],
      );

  Widget _buildAudioModal() => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Âm thanh',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < _audioTracks.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _modalOption(
              focusNode: i == 0 ? _modalFirstFocusNode : null,
              autofocus: i == 0,
              label: _audioTracks[i].title ??
                  _audioTracks[i].language ??
                  _audioTracks[i].id,
              selected: _activeAudioId == _audioTracks[i].id,
              onPressed: () {
                final track = _audioTracks[i];
                unawaited(_player?.setAudioTrack(track));
                _activeAudioId = track.id;
                _closeModal();
              },
            ),
          ],
        ],
      );

  String _fmt(Duration d) {
    final s = d.inSeconds;
    final h = s ~/ 3600;
    final m = (s % 3600) ~/ 60;
    final sec = s % 60;
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:${sec.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:${sec.toString().padLeft(2, '0')}';
  }
}
