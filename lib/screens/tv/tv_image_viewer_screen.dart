import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../models/vault_entry.dart';
import '../../providers/tv_session_provider.dart';

/// Fullscreen D-pad image viewer with Left/Right prev/next navigation
/// and guarded single-pop exit so Back never pops the root TV shell.
class TvImageViewerScreen extends StatefulWidget {
  const TvImageViewerScreen({
    super.key,
    required this.chatId,
    required this.images,
    this.initialIndex = 0,
  });

  final int chatId;
  final List<VaultEntry> images;
  final int initialIndex;

  @override
  State<TvImageViewerScreen> createState() => _TvImageViewerScreenState();
}

class _TvImageViewerScreenState extends State<TvImageViewerScreen> {
  late int _index = widget.initialIndex.clamp(0, widget.images.length - 1);
  StreamSubscription<int?>? _revSub;
  bool _exiting = false;

  @override
  void initState() {
    super.initState();
    _revSub = context.read<TvSessionProvider>().revocationEvents.listen((id) {
      if (!mounted) return;
      if (id == null || id == widget.chatId) {
        _exit();
      }
    });
  }

  void _exit() {
    if (_exiting || !mounted) return;
    _exiting = true;
    final route = ModalRoute.of(context);
    if (route != null && route.isCurrent && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  @override
  void dispose() {
    _revSub?.cancel();
    super.dispose();
  }

  void _step(int delta) {
    final next = _index + delta;
    if (next < 0 || next >= widget.images.length) return;
    setState(() => _index = next);
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.images[_index];
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _exit();
      },
      child: Focus(
        autofocus: true,
        onKeyEvent: (_, event) {
          if (event is! KeyDownEvent) return KeyEventResult.ignored;
          if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
            _step(1);
            return KeyEventResult.handled;
          }
          if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
            _step(-1);
            return KeyEventResult.handled;
          }
          if (event.logicalKey == LogicalKeyboardKey.escape ||
              event.logicalKey == LogicalKeyboardKey.goBack) {
            _exit();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            children: [
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.image_outlined,
                      size: 96,
                      color: Colors.white54,
                    ),
                    const SizedBox(height: 16),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 32),
                      child: Text(
                        current.name,
                        maxLines: 2,
                        textAlign: TextAlign.center,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 20,
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Positioned(
                bottom: 24,
                left: 0,
                right: 0,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      '${_index + 1} / ${widget.images.length}   •   ← → chuyển ảnh   •   Back quay lại',
                      style:
                          const TextStyle(color: Colors.white70, fontSize: 14),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
