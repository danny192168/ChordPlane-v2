import 'package:chord_diagrams/chord_diagrams.dart' show Instrument;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../../app/theme/app_theme.dart';
import '../../../core/chords/chord_detection.dart';
import '../../../core/chords/chord_document.dart';
import '../../../core/db/app_database.dart';
import '../../../core/settings/settings.dart';
import '../../../core/config/app_config.dart';
import '../../community/data/community_api.dart';
import '../../community/data/community_providers.dart';
import '../../community/data/published_feed.dart';
import '../../community/presentation/publish_song_sheet.dart';
import '../../community/presentation/song_rating_sheet.dart';
import '../../setlists/data/setlist_repository.dart';
import '../../sharing/share_service.dart';
import '../../sharing/share_sheet.dart';
import '../data/song_providers.dart';
import '../data/song_repository.dart';
import 'widgets/chord_sheets.dart';
import 'widgets/song_sheet.dart';

/// Opens a song. When the caller also passes a collection, the viewer becomes
/// a horizontal pager so the next song in that artist or setlist slides in.
class SongViewerScreen extends ConsumerWidget {
  const SongViewerScreen({
    super.key,
    required this.songId,
    this.collection,
    this.artistSlug,
    this.artistFilter,
    this.setlistId,
  });

  final String songId;

  /// `artist` or `setlist`. Null keeps the single-song deep-link behaviour.
  final String? collection;
  final String? artistSlug;
  final String? artistFilter;
  final String? setlistId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ids = _collectionSongIds(ref);
    if (ids == null || ids.length < 2 || !ids.contains(songId)) {
      return _SongPage(songId: songId);
    }
    return _SongPager(initialSongId: songId, songIds: ids);
  }

  List<String>? _collectionSongIds(WidgetRef ref) {
    if (collection == 'artist' && (artistSlug ?? '').isNotEmpty) {
      final slug = artistSlug!;
      final songs = switch (artistFilter) {
        'favorites' => ref.watch(favoriteArtistSongsProvider(slug)).value,
        'saved' => ref.watch(savedArtistSongsProvider(slug)).value,
        _ => ref.watch(artistSongsProvider(slug)).value,
      };
      return songs?.map((item) => item.song.id).toList(growable: false);
    }
    if (collection == 'setlist' && (setlistId ?? '').isNotEmpty) {
      final entries = ref.watch(setlistEntriesProvider(setlistId!)).value;
      return entries?.map((entry) => entry.song.id).toList(growable: false);
    }
    return null;
  }
}

class _SongPager extends StatefulWidget {
  const _SongPager({required this.initialSongId, required this.songIds});

  final String initialSongId;
  final List<String> songIds;

  @override
  State<_SongPager> createState() => _SongPagerState();
}

class _SongPagerState extends State<_SongPager> {
  late final PageController _controller;
  late int _index;

  @override
  void initState() {
    super.initState();
    _index = widget.songIds.indexOf(widget.initialSongId);
    if (_index < 0) _index = 0;
    _controller = PageController(initialPage: _index);
  }

  @override
  void didUpdateWidget(covariant _SongPager oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A live refresh can reorder or shorten the collection while it is open.
    // Keep the reader on the same song if it still exists.
    final currentId = _index >= 0 && _index < oldWidget.songIds.length
        ? oldWidget.songIds[_index]
        : widget.initialSongId;
    final nextIndex = widget.songIds.indexOf(currentId);
    if (nextIndex >= 0 && nextIndex != _index) {
      _index = nextIndex;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_controller.hasClients) _controller.jumpToPage(_index);
      });
    } else if (nextIndex < 0) {
      final fallback = widget.songIds.indexOf(widget.initialSongId);
      if (fallback >= 0 && fallback != _index) {
        _index = fallback;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_controller.hasClients) _controller.jumpToPage(_index);
        });
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PageView.builder(
      controller: _controller,
      itemCount: widget.songIds.length,
      onPageChanged: (index) => setState(() => _index = index),
      itemBuilder: (context, index) {
        return _SongPage(
          songId: widget.songIds[index],
          active: index == _index,
        );
      },
    );
  }
}

class _SongPage extends ConsumerStatefulWidget {
  const _SongPage({required this.songId, this.active = true});

  final String songId;
  final bool active;

  @override
  ConsumerState<_SongPage> createState() => _SongPageState();
}

class _SongPageState extends ConsumerState<_SongPage>
    with SingleTickerProviderStateMixin, AutomaticKeepAliveClientMixin {
  final ScrollController _scroll = ScrollController();
  final Map<int, Offset> _pointers = <int, Offset>{};

  late final Ticker _ticker;
  late double _fontScale;
  late double _speed;

  int _transpose = 0;
  bool _auto = false;
  bool _pausedForScroll = false;
  Duration _lastTick = Duration.zero;
  double _pinchStartDistance = 0;
  double _pinchStartScale = 1;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(settingsProvider);
    _fontScale = settings.textScale;
    _speed = ref.read(settingsProvider.notifier).autoscrollSpeed(widget.songId);
    _ticker = createTicker(_onTick);
  }

  @override
  bool get wantKeepAlive => true;

  @override
  void didUpdateWidget(covariant _SongPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active) {
      _ticker.muted = true;
    } else if (_auto && !_pausedForScroll) {
      _lastTick = Duration.zero;
      _ticker.muted = false;
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _scroll.dispose();
    if (_auto) WakelockPlus.disable().ignore();
    super.dispose();
  }

  void _onTick(Duration elapsed) {
    if (!_scroll.hasClients) return;
    final now = elapsed.inMicroseconds / 1e6;
    var dt = now - (_lastTick.inMicroseconds / 1e6);
    _lastTick = elapsed;
    if (dt <= 0 || dt > 0.25) dt = 1 / 60;

    final position = _scroll.position;
    final max = position.maxScrollExtent;
    if (max <= 0) {
      _stopAuto();
      return;
    }
    final next = (position.pixels + _speed * dt).clamp(0.0, max);
    _scroll.jumpTo(next);
    if (next >= max) _stopAuto();
  }

  void _toggleAuto() {
    if (_auto) {
      _stopAuto();
      return;
    }
    if (_scroll.hasClients &&
        _scroll.position.hasContentDimensions &&
        _scroll.position.pixels >= _scroll.position.maxScrollExtent) {
      _scroll.jumpTo(0);
    }
    _pausedForScroll = false;
    _ticker.muted = false;
    _lastTick = Duration.zero;
    _ticker.start();
    WakelockPlus.enable().ignore();
    setState(() => _auto = true);
  }

  void _stopAuto() {
    if (!_auto) return;
    _pausedForScroll = false;
    _ticker.stop();
    _ticker.muted = false;
    WakelockPlus.disable().ignore();
    if (mounted) setState(() => _auto = false);
  }

  /// Manual drags take priority over the ticker. Pausing here (rather than
  /// fighting the gesture) lets people scrub ahead or back, then picks up from
  /// wherever they left the sheet.
  bool _onScrollNotification(ScrollNotification notification) {
    if (!_auto) return false;
    if (notification is ScrollStartNotification) {
      if (notification.dragDetails != null) _pauseForUserScroll();
    } else if (notification is ScrollUpdateNotification) {
      if (notification.dragDetails != null) _pauseForUserScroll();
    } else if (notification is ScrollEndNotification) {
      _resumeAutoNow();
    }
    return false;
  }

  void _pauseForUserScroll() {
    if (!_auto || _pausedForScroll) return;
    _ticker.muted = true;
    setState(() => _pausedForScroll = true);
  }

  /// Autoscroll used to wait 650 ms after release. That felt like a stall in
  /// the middle of a verse, so it now resumes on the same frame the finger
  /// lifts (or when the list reports it has stopped).
  void _resumeAutoNow() {
    if (!_auto) return;
    _lastTick = Duration.zero;
    _ticker.muted = false;
    if (_pausedForScroll) {
      setState(() => _pausedForScroll = false);
    }
  }

  void _setInstrument(Instrument instrument) {
    if (ref.read(settingsProvider).instrument == instrument) return;
    HapticFeedback.selectionClick().ignore();
    ref.read(settingsProvider.notifier).setInstrument(instrument);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final songAsync = ref.watch(songProvider(widget.songId));

    return songAsync.when(
      loading: () =>
          const Scaffold(body: Center(child: CircularProgressIndicator())),
      error: (error, stack) => Scaffold(
        appBar: AppBar(),
        body: Center(child: Text('Could not open song: $error')),
      ),
      data: (song) {
        if (song == null) {
          return Scaffold(
            appBar: AppBar(),
            body: const Center(
              child: Text('This song is no longer available.'),
            ),
          );
        }
        return _buildSong(song);
      },
    );
  }

  Widget _buildSong(SongRow song) {
    final settings = ref.watch(settingsProvider);
    final isFavorite =
        ref.watch(favoriteProvider(widget.songId)).value ?? false;
    final document = ref.watch(
      chordDocumentProvider((
        body: song.body,
        originalKey: song.originalKey,
        transpose: _transpose,
        mode: ChordDetectionMode.fromStorage(song.chordDetectionMode),
      )),
    );
    final theme = Theme.of(context);
    // Community rows are offline cache entries until the user taps Edit. That
    // keeps someone else's song from being changed by accident.
    final readOnlyCached = song.origin == 'community' && !song.editedLocally;
    final remoteId = song.remoteId;
    final community = remoteId == null
        ? null
        : ref.watch(communitySongProvider(remoteId)).value;
    final ratingCount = community?.ratingCount ?? song.ratingCount;
    final ratingAverage =
        community?.ratingAverage ??
        (ratingCount == 0 ? 0 : song.ratingSum / ratingCount);

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 64,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              song.title.trim().isEmpty ? 'Untitled' : song.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
            if (song.artist.trim().isNotEmpty)
              GestureDetector(
                onTap: () => context.push(
                  '/artist/${song.artistSlug.isEmpty ? 'unknown' : song.artistSlug}',
                ),
                child: Text(
                  song.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
        actions: [
          if (readOnlyCached)
            IconButton(
              tooltip: 'Edit this copy',
              onPressed: () => context.push('/editor/${song.id}'),
              icon: const Icon(Icons.edit_outlined),
            ),
          IconButton(
            tooltip: isFavorite ? 'Remove favorite' : 'Favorite',
            onPressed: () =>
                ref.read(songRepositoryProvider).toggleFavorite(song.id),
            icon: Icon(
              isFavorite ? Icons.favorite : Icons.favorite_border,
              color: isFavorite ? theme.colorScheme.error : null,
            ),
          ),
          MenuAnchor(
            alignmentOffset: const Offset(-8, 0),
            builder: (context, controller, child) => IconButton(
              tooltip: 'More actions',
              onPressed: () =>
                  controller.isOpen ? controller.close() : controller.open(),
              icon: const Icon(Icons.more_vert),
            ),
            menuChildren: [
              MenuItemButton(
                leadingIcon: const Icon(Icons.edit_outlined),
                onPressed: () => _onMenu('edit', song),
                child: const Text('Edit song'),
              ),
              MenuItemButton(
                leadingIcon: const Icon(Icons.play_circle_outline),
                onPressed: song.youtubeUrl.trim().isEmpty
                    ? null
                    : () => _onMenu('youtube', song),
                child: const Text('Open YouTube'),
              ),
              MenuItemButton(
                leadingIcon: const Icon(Icons.copy_all_outlined),
                onPressed: () => _onMenu('copy', song),
                child: const Text('Copy as ChordPro'),
              ),
              SubmenuButton(
                leadingIcon: const Icon(Icons.music_note_outlined),
                menuChildren: [
                  MenuItemButton(
                    trailingIcon: settings.instrument == Instrument.guitar
                        ? const Icon(Icons.check, size: 18)
                        : null,
                    onPressed: () => _setInstrument(Instrument.guitar),
                    child: const Text('Guitar'),
                  ),
                  MenuItemButton(
                    trailingIcon: settings.instrument == Instrument.ukulele
                        ? const Icon(Icons.check, size: 18)
                        : null,
                    onPressed: () => _setInstrument(Instrument.ukulele),
                    child: const Text('Ukulele'),
                  ),
                ],
                child: Text(
                  'Instrument: ${settings.instrument == Instrument.ukulele ? 'Ukulele' : 'Guitar'}',
                ),
              ),
              if (AppConfig.hasSupabase && !readOnlyCached) ...[
                const Divider(height: 1),
                MenuItemButton(
                  leadingIcon: const Icon(Icons.public),
                  onPressed: () => _onMenu('publish', song),
                  child: Text(
                    song.remoteId == null || song.editedLocally
                        ? 'Publish as a new song'
                        : 'Update online version',
                  ),
                ),
                if (song.remoteId != null && !song.editedLocally)
                  MenuItemButton(
                    leadingIcon: const Icon(Icons.public_off),
                    onPressed: () => _onMenu('unpublish', song),
                    child: const Text('Remove from community'),
                  ),
              ],
              const Divider(height: 1),
              MenuItemButton(
                leadingIcon: const Icon(Icons.ios_share),
                onPressed: () => _onMenu('share', song),
                child: const Text('Share song'),
              ),
              const Divider(height: 1),
              MenuItemButton(
                leadingIcon: const Icon(Icons.delete_outline),
                onPressed: () => _onMenu('delete', song),
                child: const Text('Delete song'),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Listener(
              onPointerDown: _onPointerDown,
              onPointerMove: _onPointerMove,
              onPointerUp: _onPointerEnd,
              onPointerCancel: _onPointerEnd,
              child: NotificationListener<ScrollNotification>(
                onNotification: _onScrollNotification,
                child: ListView(
                  controller: _scroll,
                  physics: _pointers.length >= 2
                      ? const NeverScrollableScrollPhysics()
                      : null,
                  padding: const EdgeInsets.fromLTRB(18, 6, 18, 36),
                  children: [
                    if (readOnlyCached)
                      Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.secondaryContainer,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.info_outline,
                              size: 18,
                              color: theme.colorScheme.onSecondaryContainer,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Community copy · read-only',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: theme.colorScheme.onSecondaryContainer,
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: () =>
                                  context.push('/editor/${song.id}'),
                              child: const Text('Make mine'),
                            ),
                          ],
                        ),
                      ),
                    _SongHeader(
                      song: song,
                      document: document,
                      transpose: _transpose,
                      instrument: settings.instrument,
                      ratingAverage: ratingAverage,
                      ratingCount: ratingCount,
                      onInstrumentChanged: _setInstrument,
                      onRate: remoteId == null
                          ? null
                          : () => showSongRatingSheet(
                              context,
                              remoteId: remoteId,
                              songTitle: song.title,
                              average: ratingAverage,
                              count: ratingCount,
                              appliesToOriginal: song.editedLocally,
                            ),
                      onChordTap: (chord) => showChordVoicingsSheet(
                        context,
                        chord: chord,
                        instrument: settings.instrument,
                      ),
                    ),
                    const SizedBox(height: 8),
                    SongSheet(
                      document: document,
                      fontScale: _fontScale,
                      onChordTap: (chord) => showChordVoicingsSheet(
                        context,
                        chord: chord,
                        instrument: settings.instrument,
                      ),
                    ),
                    const SizedBox(height: 28),
                    Center(
                      child: Text(
                        _transpose == 0
                            ? 'Original key'
                            : 'Transposed ${_signed(_transpose)} semitones',
                        style: TextStyle(
                          fontSize: 11,
                          color: theme.colorScheme.onSurfaceVariant.withValues(
                            alpha: 0.65,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_auto) _buildSpeedPanel(theme),
            _buildToolbar(theme, document, settings.instrument),
          ],
        ),
      ),
    );
  }

  Widget _buildSpeedPanel(ThemeData theme) {
    return Container(
      color: theme.colorScheme.surfaceContainer,
      padding: const EdgeInsets.fromLTRB(12, 2, 14, 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Icon(Icons.speed, size: 17),
              Expanded(
                child: Slider(
                  value: _speed,
                  min: kAutoscrollMin,
                  max: kAutoscrollMax,
                  onChanged: (value) {
                    setState(() => _speed = value);
                    ref
                        .read(settingsProvider.notifier)
                        .setAutoscrollSpeed(widget.songId, value);
                  },
                ),
              ),
              SizedBox(
                width: 46,
                child: Text(
                  '${_speed.round()}',
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
          if (_pausedForScroll)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.pan_tool_alt_outlined,
                    size: 12,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    'Paused while you scroll',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildToolbar(
    ThemeData theme,
    ChordDocument document,
    Instrument instrument,
  ) {
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        border: Border(
          top: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(4, 5, 4, 5),
      child: Row(
        children: [
          Expanded(
            child: _ToolButton(
              icon: Icons.swap_vert,
              label: _transpose == 0 ? 'Key' : _signed(_transpose),
              active: _transpose != 0,
              onTap: () => _openTransposeSheet(document),
            ),
          ),
          Expanded(
            child: _ToolButton(
              icon: Icons.format_size,
              label: '${(_fontScale * 100).round()}%',
              onTap: _openTextSheet,
            ),
          ),
          Expanded(
            child: _ToolButton(
              icon: _auto ? Icons.pause : Icons.play_arrow,
              label: _auto ? 'Pause' : 'Auto',
              active: _auto,
              onTap: _toggleAuto,
            ),
          ),
          Expanded(
            child: _ToolButton(
              icon: Icons.piano_outlined,
              label: 'Chords',
              onTap: () => showSongChordsSheet(
                context,
                chords: document.chords,
                instrument: instrument,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openTransposeSheet(ChordDocument current) async {
    _ticker.muted = true;
    var offset = _transpose;

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            final songKey = offset == 0
                ? current.displayKey
                : _transposeKeyLabel(
                    ref.read(songProvider(widget.songId)).value,
                    offset,
                  );

            void change(int next) {
              final clamped = next.clamp(-11, 11);
              setSheetState(() => offset = clamped);
              setState(() => _transpose = clamped);
            }

            return Padding(
              padding: const EdgeInsets.fromLTRB(22, 0, 22, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Transpose',
                    style: Theme.of(sheetContext).textTheme.titleLarge
                        ?.copyWith(fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    [
                      if (songKey.isNotEmpty) 'Play in $songKey',
                      offset == 0
                          ? 'Original key'
                          : '${_signed(offset)} semitones',
                    ].join(' · '),
                    style: TextStyle(
                      color: Theme.of(sheetContext)
                          .colorScheme
                          .onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: offset <= -11
                              ? null
                              : () => change(offset - 1),
                          child: const Icon(Icons.remove),
                        ),
                      ),
                      const SizedBox(width: 10),
                      SizedBox(
                        width: 86,
                        child: Column(
                          children: [
                            Text(
                              _signed(offset),
                              style: const TextStyle(
                                fontSize: 30,
                                fontWeight: FontWeight.w800,
                                height: 1,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'semitones',
                              style: TextStyle(
                                fontSize: 10,
                                color: Theme.of(sheetContext)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton(
                          onPressed: offset >= 11
                              ? null
                              : () => change(offset + 1),
                          child: const Icon(Icons.add),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Slider(
                    value: offset.toDouble(),
                    min: -11,
                    max: 11,
                    divisions: 22,
                    label: _signed(offset),
                    onChanged: (value) => change(value.round()),
                  ),
                  Center(
                    child: TextButton.icon(
                      onPressed: () => change(0),
                      icon: const Icon(Icons.restart_alt, size: 18),
                      label: const Text('Reset to original'),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
    _ticker.muted = false;
  }

  String _transposeKeyLabel(SongRow? song, int offset) {
    if (song == null) return '';
    // A direct root transpose — no document parsing per slider frame.
    return ChordDocument.transposeKeyLabel(song.originalKey, offset);
  }

  Future<void> _openTextSheet() async {
    _ticker.muted = true;
    var scale = _fontScale;

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            void change(double next) {
              final clamped = next.clamp(0.7, 2.0);
              setSheetState(() => scale = clamped);
              setState(() => _fontScale = clamped);
            }

            return Padding(
              padding: const EdgeInsets.fromLTRB(22, 0, 22, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        'Text size',
                        style: Theme.of(sheetContext).textTheme.titleLarge
                            ?.copyWith(fontWeight: FontWeight.w800),
                      ),
                      const Spacer(),
                      Text(
                        '${(scale * 100).round()}%',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: Theme.of(sheetContext).colorScheme.primary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      IconButton.filledTonal(
                        onPressed: () => change(scale - 0.1),
                        icon: const Text('A', style: TextStyle(fontSize: 12)),
                      ),
                      Expanded(
                        child: Slider(
                          value: scale,
                          min: 0.7,
                          max: 2,
                          divisions: 13,
                          onChanged: change,
                        ),
                      ),
                      IconButton.filledTonal(
                        onPressed: () => change(scale + 0.1),
                        icon: const Text('A', style: TextStyle(fontSize: 20)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Center(
                    child: TextButton.icon(
                      onPressed: () => change(1),
                      icon: const Icon(Icons.restart_alt, size: 18),
                      label: const Text('Reset to 100%'),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
    ref.read(settingsProvider.notifier).setTextScale(scale);
    _ticker.muted = false;
  }

  Future<void> _onMenu(String value, SongRow song) async {
    switch (value) {
      case 'edit':
        await context.push('/editor/${song.id}');
        return;
      case 'youtube':
        final uri = Uri.tryParse(song.youtubeUrl.trim());
        if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('That YouTube link looks invalid.')),
          );
          return;
        }
        final opened = await launchUrl(
          uri,
          mode: LaunchMode.externalApplication,
        );
        if (!opened && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not open YouTube.')),
          );
        }
        return;
      case 'copy':
        final text = [
          '${song.title} — ${song.artist}'.trim(),
          if (song.originalKey.isNotEmpty) 'Key: ${song.originalKey}',
          if (song.capo > 0) 'Capo: ${song.capo}',
          '',
          song.body,
        ].join('\n');
        await Clipboard.setData(ClipboardData(text: text));
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('ChordPro copied to clipboard')),
        );
        return;
      case 'publish':
        // An edited copy keeps its source id for credit, but publishing must
        // create a new community row instead of overwriting the original.
        final remoteId = song.editedLocally ? null : song.remoteId;
        final changed = await showPublishSongSheet(
          context,
          ref: ref,
          song: song,
          remoteId: remoteId,
        );
        if (changed && mounted) {
          ref.invalidate(songProvider(song.id));
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                remoteId == null
                    ? 'Your copy is now published'
                    : 'Community version is up to date',
              ),
            ),
          );
        }
        return;
      case 'unpublish':
        if (song.remoteId == null) return;
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Remove from community?'),
            content: const Text(
              'The public copy will be deleted. Your local song stays here.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Remove'),
              ),
            ],
          ),
        );
        if (confirmed != true) return;
        try {
          await ref.read(communityApiProvider).unpublish(song.remoteId!);
          await ref.read(songRepositoryProvider).clearPublished(song.id);
          if (!mounted) return;
          ref.invalidate(songProvider(song.id));
          ref.invalidate(myUploadsProvider);
          ref.invalidate(myPublishedCountProvider);
          ref.invalidate(publishedFeedProvider);
          ref.invalidate(recentPublishedProvider);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Removed from the community')),
          );
        } on CommunityException catch (error) {
          if (!mounted) return;
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(error.message)));
        }
        return;
      case 'share':
        final bundle = await ref
            .read(shareServiceProvider)
            .bundleForSong(song.id);
        if (!mounted) return;
        await showShareSheet(context, bundle: bundle, localId: song.id);
        return;
      case 'delete':
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Delete song?'),
            content: Text('"${song.title}" will be removed from this device.'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Delete'),
              ),
            ],
          ),
        );
        if (confirmed != true) return;
        await ref.read(songRepositoryProvider).deleteSong(song.id);
        if (!mounted) return;
        if (context.canPop()) {
          context.pop();
        } else {
          context.go('/');
        }
    }
  }

  void _onPointerDown(PointerDownEvent event) {
    _pointers[event.pointer] = event.position;
    if (_pointers.length == 2) {
      _pauseForUserScroll();
      _pinchStartDistance = _pinchDistance();
      _pinchStartScale = _fontScale;
      setState(() {});
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (!_pointers.containsKey(event.pointer)) return;
    _pointers[event.pointer] = event.position;
    if (_pointers.length != 2 || _pinchStartDistance <= 0) return;
    final ratio = _pinchDistance() / _pinchStartDistance;
    if ((ratio - 1).abs() < 0.004) return;
    // Quantize to 5% steps: rebuilding the whole sheet every pointer frame
    // is what made pinch-to-zoom feel laggy.
    final raw = (_pinchStartScale * ratio).clamp(0.7, 2.0);
    final next = (raw / 0.05).roundToDouble() * 0.05;
    if ((next - _fontScale).abs() < 0.01) return;
    setState(() => _fontScale = next);
  }

  void _onPointerEnd(PointerEvent event) {
    _pointers.remove(event.pointer);
    if (_pointers.isEmpty) {
      _pinchStartDistance = 0;
      ref.read(settingsProvider.notifier).setTextScale(_fontScale);
      _resumeAutoNow();
      if (mounted) setState(() {});
    }
  }

  double _pinchDistance() {
    final points = _pointers.values.toList(growable: false);
    if (points.length < 2) return 0;
    return (points[0] - points[1]).distance;
  }

  static String _signed(int value) {
    if (value == 0) return '0';
    return value > 0 ? '+$value' : '$value';
  }
}

class _SongHeader extends StatelessWidget {
  const _SongHeader({
    required this.song,
    required this.document,
    required this.transpose,
    required this.instrument,
    required this.ratingAverage,
    required this.ratingCount,
    required this.onInstrumentChanged,
    this.onRate,
    required this.onChordTap,
  });

  final SongRow song;
  final ChordDocument document;
  final int transpose;
  final Instrument instrument;
  final double ratingAverage;
  final int ratingCount;
  final ValueChanged<Instrument> onInstrumentChanged;
  final VoidCallback? onRate;
  final ValueChanged<String> onChordTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ChordPlaneColors.of(context);
    final chips = <Widget>[
      if (document.displayKey.isNotEmpty)
        _MetaChip(label: 'Key', value: document.displayKey),
      if (song.capo > 0) _MetaChip(label: 'Capo', value: '${song.capo}'),
      if (song.tempo != null)
        _MetaChip(label: 'Tempo', value: '${song.tempo} BPM'),
      if (transpose != 0)
        _MetaChip(
          label: 'Transpose',
          value: transpose > 0 ? '+$transpose' : '$transpose',
          accent: true,
        ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (chips.isNotEmpty) Wrap(spacing: 8, runSpacing: 8, children: chips),
        if (onRate != null) ...[
          const SizedBox(height: 10),
          _RatingChip(
            average: ratingAverage,
            count: ratingCount,
            onTap: onRate!,
          ),
        ],
        if (song.youtubeUrl.trim().isNotEmpty) ...[
          const SizedBox(height: 10),
          TextButton.icon(
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              visualDensity: VisualDensity.compact,
            ),
            onPressed: () async {
              final uri = Uri.tryParse(song.youtubeUrl.trim());
              if (uri != null) {
                await launchUrl(uri, mode: LaunchMode.externalApplication);
              }
            },
            icon: const Icon(Icons.play_circle_outline, size: 19),
            label: const Text('Play reference video'),
          ),
        ],
        if (document.chords.isNotEmpty) ...[
          const SizedBox(height: 16),
          Row(
            children: [
              Text(
                'CHORDS',
                style: TextStyle(
                  fontSize: 10.5,
                  letterSpacing: 1.1,
                  fontWeight: FontWeight.w800,
                  color: colors.sectionLabel,
                ),
              ),
              const Spacer(),
              _InstrumentToggle(
                instrument: instrument,
                onChanged: onInstrumentChanged,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final chord in document.chords)
                ActionChip(
                  visualDensity: VisualDensity.compact,
                  backgroundColor: colors.chordSurface,
                  side: BorderSide.none,
                  label: Text(
                    chord,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontWeight: FontWeight.w700,
                      color: colors.chord,
                    ),
                  ),
                  onPressed: () => onChordTap(chord),
                ),
            ],
          ),
        ],
        const SizedBox(height: 16),
        Divider(height: 1, color: theme.colorScheme.outlineVariant),
      ],
    );
  }
}

class _RatingChip extends StatelessWidget {
  const _RatingChip({
    required this.average,
    required this.count,
    required this.onTap,
  });

  final double average;
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ChordPlaneColors.of(context);
    final label = count == 0
        ? 'Rate these chords'
        : '${average.toStringAsFixed(1)} · $count ${count == 1 ? 'rating' : 'ratings'}';

    return Material(
      color: colors.chordSurface,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                count == 0 ? Icons.star_border : Icons.star,
                size: 17,
                color: colors.chord,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: theme.colorScheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _InstrumentToggle extends StatelessWidget {
  const _InstrumentToggle({required this.instrument, required this.onChanged});

  final Instrument instrument;
  final ValueChanged<Instrument> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SegmentedButton<Instrument>(
      showSelectedIcon: false,
      style: ButtonStyle(
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        minimumSize: WidgetStateProperty.all(const Size(0, 30)),
        padding: WidgetStateProperty.all(
          const EdgeInsets.symmetric(horizontal: 8),
        ),
        textStyle: WidgetStateProperty.all(
          const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
        ),
        side: WidgetStateProperty.all(BorderSide(color: scheme.outlineVariant)),
      ),
      segments: const [
        ButtonSegment(value: Instrument.guitar, label: Text('Guitar')),
        ButtonSegment(value: Instrument.ukulele, label: Text('Ukulele')),
      ],
      selected: {instrument},
      onSelectionChanged: (selection) => onChanged(selection.first),
    );
  }
}

class _MetaChip extends StatelessWidget {
  const _MetaChip({
    required this.label,
    required this.value,
    this.accent = false,
  });

  final String label;
  final String value;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: accent ? scheme.primaryContainer : scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label.toUpperCase(),
            style: TextStyle(
              fontSize: 9.5,
              letterSpacing: 0.7,
              fontWeight: FontWeight.w800,
              color: accent
                  ? scheme.onPrimaryContainer.withValues(alpha: 0.75)
                  : scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            value,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: accent ? scheme.onPrimaryContainer : scheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = active ? scheme.primary : scheme.onSurfaceVariant;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 21, color: color),
            const SizedBox(height: 2),
            Text(
              label,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
