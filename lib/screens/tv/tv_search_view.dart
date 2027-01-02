import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../providers/app_settings_provider.dart';
import '../../providers/tv_session_provider.dart';
import '../../utils/cover_picker.dart';
import '../../utils/file_viewer_kind.dart';
import '../../widgets/tv/tv_focusable_card.dart';
import '../../widgets/tv/tv_media_thumbnail.dart';
import 'tv_home_view.dart';

/// TV Search view: strictly filters images, videos, and folders inside the
/// current authorized vault only, displayed as a 16:9 poster grid.
class TvSearchView extends StatefulWidget {
  const TvSearchView({
    super.key,
    this.onBackToMenu,
  });

  final VoidCallback? onBackToMenu;

  @override
  State<TvSearchView> createState() => _TvSearchViewState();
}

class _TvSearchViewState extends State<TvSearchView> {
  final _ctrl = TextEditingController();
  final FocusNode _firstResultFocusNode = FocusNode();
  late final FocusNode _searchFocusNode = FocusNode(
    onKeyEvent: (_, event) {
      if (event is KeyDownEvent) {
        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          if (_focusFirstResult()) return KeyEventResult.handled;
          return KeyEventResult.ignored;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowUp ||
            event.logicalKey == LogicalKeyboardKey.escape ||
            event.logicalKey == LogicalKeyboardKey.goBack) {
          FocusManager.instance.primaryFocus?.unfocus();
          widget.onBackToMenu?.call();
          return KeyEventResult.handled;
        }
      }
      return KeyEventResult.ignored;
    },
  );
  String _query = '';

  bool _focusFirstResult() {
    if (_firstResultFocusNode.canRequestFocus) {
      _firstResultFocusNode.requestFocus();
      return true;
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searchFocusNode.canRequestFocus) {
        _searchFocusNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _firstResultFocusNode.dispose();
    _searchFocusNode.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final tv = context.watch<TvSessionProvider>();
    final palette = TvPalette.of(context);
    final q = _query.trim().toLowerCase();

    final results = q.isEmpty
        ? tv.activeEntries.where((e) {
            if (e.isDir) return false;
            final kind = viewerKindOf(
              e.displayName,
              isEncryptedVideo: e.isEncrypted,
            );
            return kind == ViewerKind.video || kind == ViewerKind.image;
          }).take(24).toList()
        : tv.activeEntries.where((e) {
            final n = e.displayName.toLowerCase();
            if (!n.contains(q)) return false;
            if (e.isDir) return true;
            final kind = viewerKindOf(
              e.displayName,
              isEncryptedVideo: e.isEncrypted,
            );
            return kind == ViewerKind.video || kind == ViewerKind.image;
          }).toList();

    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 22, 28, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _ctrl,
            focusNode: _searchFocusNode,
            autofocus: true,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _focusFirstResult(),
            onChanged: (v) => setState(() => _query = v),
            style: TextStyle(color: palette.text, fontSize: 17),
            decoration: InputDecoration(
              hintText: settings.t('tv_search_hint'),
              hintStyle: TextStyle(color: palette.textMuted),
              prefixIcon: Icon(
                Icons.search_rounded,
                color: palette.accent,
              ),
              filled: true,
              fillColor: palette.surface,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide(color: palette.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide(color: palette.border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide(
                  color: palette.focusRing,
                  width: 2.5,
                ),
              ),
            ),
          ),
          const SizedBox(height: 18),
          Expanded(
            child: results.isEmpty
                ? Center(
                    child: Text(
                      settings.t('tv_search_empty'),
                      style: TextStyle(
                        fontSize: 18,
                        color: palette.textMuted,
                      ),
                    ),
                  )
                : GridView.builder(
                    padding: const EdgeInsets.all(4),
                    addAutomaticKeepAlives: false,
                    cacheExtent: 260,
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 260,
                      mainAxisSpacing: 16,
                      crossAxisSpacing: 16,
                      childAspectRatio: 1.25,
                    ),
                    itemCount: results.length,
                    itemBuilder: (_, i) {
                      final entry = results[i];
                      return TvFocusableCard(
                        focusNode: i == 0 ? _firstResultFocusNode : null,
                        backgroundColor: palette.surface,
                        unfocusedBorderColor: palette.border,
                        borderRadius: BorderRadius.circular(12),
                        onPressed: entry.isDir
                            ? null
                            : () {
                                final chatId = tv.activeVaultChatId;
                                if (chatId == null) return;
                                openTvMediaEntry(
                                  context,
                                  chatId: chatId,
                                  entry: entry,
                                  allEntries: results,
                                );
                              },
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: entry.isDir
                                  ? TvFolderThumbnail(
                                      chatId: tv.activeVaultChatId,
                                      folderPath: entry.path,
                                      coverMeta: pickFolderCoverAndFormats(
                                        tv.activeEntries,
                                        entry.path,
                                        folderName: entry.displayName,
                                      ),
                                      allEntries: tv.activeEntries,
                                      coverService: tv.coverCacheService,
                                      videoThumbnailService:
                                          tv.offlineThumbnailService,
                                      borderRadius: BorderRadius.zero,
                                      iconSize: 38,
                                    )
                                  : TvMediaEntryThumbnail(
                                      chatId: tv.activeVaultChatId,
                                      entry: entry,
                                      coverService: tv.coverCacheService,
                                      videoThumbnailService:
                                          tv.offlineThumbnailService,
                                      borderRadius: BorderRadius.zero,
                                      iconSize: 38,
                                    ),
                            ),
                            Padding(
                              padding: const EdgeInsets.all(10),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    entry.displayName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: palette.text,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    entry.parent,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: palette.textMuted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
