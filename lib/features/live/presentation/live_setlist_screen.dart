import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

import '../../../app/theme/app_theme.dart';
import '../../../core/auth/auth_gateway.dart';
import '../../../core/utils/relative_time.dart';
import '../../sharing/cloud/auth_gate_sheet.dart';
import '../../sharing/cpl.dart';
import '../../songs/data/song_providers.dart';
import '../data/live_providers.dart';
import '../data/live_setlist_api.dart';

/// Live, collaborative view of a shared setlist. The token in the URL is the
/// link secret; the server decides what the current viewer may change.
class LiveSetlistScreen extends ConsumerWidget {
  const LiveSetlistScreen({super.key, required this.token});

  final String token;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final setlistAsync = ref.watch(liveSetlistProvider(token));
    final itemsAsync = ref.watch(liveItemsProvider(token));

    return setlistAsync.when(
      loading: () =>
          const Scaffold(body: Center(child: CircularProgressIndicator())),
      error: (error, stack) => Scaffold(
        appBar: AppBar(),
        body: Center(child: Text('Could not open setlist: $error')),
      ),
      data: (setlist) {
        if (setlist == null) {
          return Scaffold(
            appBar: AppBar(title: const Text('Live setlist')),
            body: const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'This live link is not available. Check that the host has '
                  'not revoked it.',
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          );
        }
        return _build(context, ref, setlist, itemsAsync);
      },
    );
  }

  Widget _build(
    BuildContext context,
    WidgetRef ref,
    LiveSetlist setlist,
    AsyncValue<List<LiveSetlistItem>> itemsAsync,
  ) {
    final theme = Theme.of(context);
    final colors = ChordPlaneColors.of(context);
    final comments =
        ref.watch(liveCommentsProvider(token)).value ?? const <LiveComment>[];
    final discussionCount = comments.where((c) => c.itemId == null).length;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const _LiveBadge(),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                setlist.title.isEmpty ? 'Live setlist' : setlist.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Setlist discussion',
            onPressed: () => _showCommentsSheet(
              context,
              token: token,
              itemId: null,
              title: setlist.title.isEmpty ? 'Setlist' : setlist.title,
              canComment: setlist.canComment,
            ),
            icon: Badge.count(
              count: discussionCount,
              isLabelVisible: discussionCount > 0,
              child: const Icon(Icons.forum_outlined),
            ),
          ),
          IconButton(
            tooltip: 'History',
            onPressed: () => _showHistorySheet(context),
            icon: const Icon(Icons.history),
          ),
          IconButton(
            tooltip: 'Share live link',
            onPressed: () => _showShareSheet(context, setlist),
            icon: const Icon(Icons.ios_share),
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
            color: theme.colorScheme.surfaceContainerLow,
            child: Row(
              children: [
                Icon(Icons.lock_outline, size: 15, color: colors.sectionLabel),
                const SizedBox(width: 6),
                Text(
                  setlist.permissionLabel,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: colors.sectionLabel,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '· ${setlist.audience == 'anyone' ? 'Anyone with link' : 'Signed in only'}',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const Spacer(),
                if (setlist.isOwner)
                  TextButton(
                    onPressed: () => _showHostControls(context, ref, setlist),
                    child: const Text('Link settings'),
                  ),
              ],
            ),
          ),
          Expanded(
            child: itemsAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, stack) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    'Could not load songs: $error',
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
              data: (items) {
                if (items.isEmpty) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.queue_music_outlined,
                            size: 42,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            setlist.canEdit
                                ? 'No songs in this set yet'
                                : 'Waiting for the host to add songs',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }
                return ListView.separated(
                  padding: const EdgeInsets.only(bottom: 100),
                  itemCount: items.length,
                  separatorBuilder: (_, _) => Divider(
                    height: 1,
                    indent: 70,
                    endIndent: 16,
                    color: theme.colorScheme.outlineVariant,
                  ),
                  itemBuilder: (context, index) {
                    final item = items[index];
                    final songComments = comments
                        .where((comment) => comment.itemId == item.id)
                        .toList(growable: false);
                    final meta = [
                      if (item.artist.isNotEmpty) item.artist,
                      if (item.originalKey.isNotEmpty)
                        'Key ${item.originalKey}',
                      if (item.capo > 0) 'Capo ${item.capo}',
                      if (item.note.isNotEmpty) item.note,
                    ].join(' · ');
                    final addedBy = item.createdByName.isEmpty
                        ? 'Someone'
                        : item.createdByName;
                    final editedBy = item.updatedByName;
                    final wasEdited =
                        editedBy.isNotEmpty &&
                        editedBy != addedBy &&
                        item.updatedAt
                                .difference(item.createdAt)
                                .inSeconds
                                .abs() >
                            1;

                    return ListTile(
                      onTap: () => _showCommentsSheet(
                        context,
                        token: token,
                        itemId: item.id,
                        title: item.title,
                        canComment: setlist.canComment,
                      ),
                      contentPadding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
                      leading: CircleAvatar(
                        backgroundColor: theme.colorScheme.secondaryContainer,
                        child: Text(
                          '${index + 1}',
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            color: theme.colorScheme.onSecondaryContainer,
                          ),
                        ),
                      ),
                      title: Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (meta.isNotEmpty)
                            Text(
                              meta,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          const SizedBox(height: 2),
                          Text(
                            [
                              '$addedBy · ${relativeTime(item.createdAt)}',
                              if (wasEdited)
                                'edited by $editedBy · '
                                    '${relativeTime(item.updatedAt)}',
                            ].join('  ·  '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          InkWell(
                            borderRadius: BorderRadius.circular(999),
                            onTap: () => _showCommentsSheet(
                              context,
                              token: token,
                              itemId: item.id,
                              title: item.title,
                              canComment: setlist.canComment,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 8,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    songComments.isEmpty
                                        ? Icons.mode_comment_outlined
                                        : Icons.mode_comment,
                                    size: 17,
                                    color: songComments.isEmpty
                                        ? theme.colorScheme.onSurfaceVariant
                                        : colors.chord,
                                  ),
                                  if (songComments.isNotEmpty) ...[
                                    const SizedBox(width: 3),
                                    Text(
                                      '${songComments.length}',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: colors.chord,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                          if (setlist.canComment)
                            PopupMenuButton<String>(
                              tooltip: 'Song options',
                              onSelected: (value) {
                                if (value == 'edit') {
                                  _showItemSheet(context, ref, setlist, item);
                                } else if (value == 'delete' &&
                                    setlist.canEdit) {
                                  _deleteItem(context, ref, item);
                                }
                              },
                              itemBuilder: (context) => [
                                PopupMenuItem(
                                  value: 'edit',
                                  child: ListTile(
                                    dense: true,
                                    contentPadding: EdgeInsets.zero,
                                    leading: const Icon(Icons.edit_outlined),
                                    title: Text(
                                      setlist.canEdit
                                          ? 'Edit song'
                                          : 'Edit note',
                                    ),
                                  ),
                                ),
                                if (setlist.canEdit)
                                  const PopupMenuItem(
                                    value: 'delete',
                                    child: ListTile(
                                      dense: true,
                                      contentPadding: EdgeInsets.zero,
                                      leading: Icon(Icons.delete_outline),
                                      title: Text('Remove from set'),
                                    ),
                                  ),
                              ],
                            ),
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
      floatingActionButton: setlist.canEdit
          ? FloatingActionButton.extended(
              heroTag: 'live-fab',
              onPressed: () => _showAddSongSheet(context, ref, token),
              icon: const Icon(Icons.add),
              label: const Text('Add song'),
            )
          : null,
    );
  }

  void _showShareSheet(BuildContext context, LiveSetlist setlist) {
    final theme = Theme.of(context);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const _LiveBadge(),
                const SizedBox(width: 8),
                Text(
                  'Share live link',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Anyone you send this to can follow edits in real time. Their '
              'permissions come from the host settings.',
              style: TextStyle(
                fontSize: 12.5,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            Center(
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: theme.colorScheme.outlineVariant),
                ),
                child: QrImageView(
                  data: setlist.link,
                  version: QrVersions.auto,
                  size: 200,
                  gapless: true,
                  backgroundColor: Colors.white,
                  eyeStyle: const QrEyeStyle(
                    eyeShape: QrEyeShape.square,
                    color: Color(0xFF14121A),
                  ),
                  dataModuleStyle: const QrDataModuleStyle(
                    dataModuleShape: QrDataModuleShape.square,
                    color: Color(0xFF14121A),
                  ),
                  semanticsLabel: 'QR code for the live setlist',
                ),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      await Clipboard.setData(
                        ClipboardData(text: setlist.link),
                      );
                      if (context.mounted) {
                        Navigator.pop(context);
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Live link copied')),
                        );
                      }
                    },
                    icon: const Icon(Icons.link, size: 18),
                    label: const Text('Copy link'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      SharePlus.instance.share(
                        ShareParams(
                          text: setlist.link,
                          subject: setlist.title.isEmpty
                              ? 'Live ChordPlane setlist'
                              : setlist.title,
                        ),
                      );
                    },
                    icon: const Icon(Icons.send_outlined, size: 18),
                    label: const Text('Send link'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _showHistorySheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => _HistorySheet(token: token),
    );
  }

  void _showCommentsSheet(
    BuildContext context, {
    required String token,
    required String? itemId,
    required String title,
    required bool canComment,
  }) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => _CommentSheet(
        token: token,
        itemId: itemId,
        title: title,
        canComment: canComment,
      ),
    );
  }

  void _showHostControls(
    BuildContext context,
    WidgetRef ref,
    LiveSetlist setlist,
  ) {
    var permission = setlist.permission == 'owner'
        ? 'edit'
        : setlist.permission;
    var audience = setlist.audience;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setState) => Padding(
            padding: EdgeInsets.fromLTRB(
              20,
              0,
              20,
              20 + MediaQuery.of(context).viewInsets.bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Link permissions',
                  style: Theme.of(context).textTheme.titleLarge
                      ?.copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Applies to everyone who opens this link.',
                  style: TextStyle(fontSize: 12.5),
                ),
                const SizedBox(height: 16),
                const Text(
                  'What guests can do',
                  style: TextStyle(fontSize: 12),
                ),
                SegmentedButton<String>(
                  showSelectedIcon: false,
                  expandedInsets: EdgeInsets.zero,
                  segments: const [
                    ButtonSegment(
                      value: 'view',
                      icon: Icon(Icons.visibility_outlined),
                      label: Text('View'),
                    ),
                    ButtonSegment(
                      value: 'comment',
                      icon: Icon(Icons.comment_outlined),
                      label: Text('Comment'),
                    ),
                    ButtonSegment(
                      value: 'edit',
                      icon: Icon(Icons.edit_outlined),
                      label: Text('Edit'),
                    ),
                  ],
                  selected: {permission},
                  onSelectionChanged: (value) =>
                      setState(() => permission = value.first),
                ),
                const SizedBox(height: 16),
                const Text('Who can open it', style: TextStyle(fontSize: 12)),
                SegmentedButton<String>(
                  showSelectedIcon: false,
                  expandedInsets: EdgeInsets.zero,
                  segments: const [
                    ButtonSegment(
                      value: 'anyone',
                      icon: Icon(Icons.link),
                      label: Text('Anyone with link'),
                    ),
                    ButtonSegment(
                      value: 'signed_in',
                      icon: Icon(Icons.person_outline),
                      label: Text('Signed in only'),
                    ),
                  ],
                  selected: {audience},
                  onSelectionChanged: (value) =>
                      setState(() => audience = value.first),
                ),
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () async {
                      try {
                        await ref
                            .read(liveApiProvider)
                            .setAccess(
                              token,
                              permission: permission,
                              audience: audience,
                            );
                        if (context.mounted) Navigator.pop(context);
                        ref.invalidate(liveSetlistProvider(token));
                      } on LiveException catch (error) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(error.message)),
                          );
                        }
                      }
                    },
                    child: const Text('Save permissions'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showAddSongSheet(BuildContext context, WidgetRef ref, String token) {
    var query = '';
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) {
        final library = ref.watch(libraryProvider);
        return StatefulBuilder(
          builder: (context, setState) => SizedBox(
            height: MediaQuery.of(context).size.height * 0.75,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                  child: TextField(
                    autofocus: true,
                    decoration: const InputDecoration(
                      hintText: 'Search your library',
                      prefixIcon: Icon(Icons.search),
                    ),
                    onChanged: (value) => setState(() => query = value),
                  ),
                ),
                Expanded(
                  child: library.when(
                    loading: () =>
                        const Center(child: CircularProgressIndicator()),
                    error: (error, stack) =>
                        Center(child: Text('Could not load library: $error')),
                    data: (songs) {
                      final term = query.trim().toLowerCase();
                      final matches = songs.where((item) {
                        if (term.isEmpty) return true;
                        return item.song.title.toLowerCase().contains(term) ||
                            item.song.artist.toLowerCase().contains(term);
                      }).toList();
                      if (matches.isEmpty) {
                        return const Center(
                          child: Text('No songs match that search.'),
                        );
                      }
                      return ListView.builder(
                        itemCount: matches.length,
                        itemBuilder: (context, index) {
                          final song = matches[index].song;
                          return ListTile(
                            title: Text(song.title),
                            subtitle: Text(
                              song.artist.isEmpty
                                  ? 'Unknown artist'
                                  : song.artist,
                            ),
                            onTap: () async {
                              try {
                                await ref
                                    .read(liveApiProvider)
                                    .addItem(token, CplSong.fromLocal(song));
                                if (context.mounted) Navigator.pop(context);
                              } on LiveException catch (error) {
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text(error.message)),
                                  );
                                }
                              }
                            },
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showItemSheet(
    BuildContext context,
    WidgetRef ref,
    LiveSetlist setlist,
    LiveSetlistItem item,
  ) {
    final title = TextEditingController(text: item.title);
    final artist = TextEditingController(text: item.artist);
    final key = TextEditingController(text: item.originalKey);
    final capo = TextEditingController(text: '${item.capo}');
    final body = TextEditingController(text: item.body);
    final note = TextEditingController(text: item.note);
    final editable = setlist.canEdit;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          20,
          0,
          20,
          20 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              editable ? 'Edit song' : 'Add a comment',
              style: Theme.of(context).textTheme.titleLarge
                  ?.copyWith(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: title,
              enabled: editable,
              decoration: const InputDecoration(labelText: 'Title'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: artist,
              enabled: editable,
              decoration: const InputDecoration(labelText: 'Artist'),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: key,
                    enabled: editable,
                    decoration: const InputDecoration(labelText: 'Key'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: capo,
                    enabled: editable,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Capo'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              controller: body,
              enabled: editable,
              minLines: 5,
              maxLines: 10,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              decoration: const InputDecoration(
                labelText: 'Chords & lyrics',
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: note,
              minLines: 2,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'Note',
                hintText: 'Comment for the rest of the band',
              ),
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () async {
                  final parsedCapo = int.tryParse(capo.text.trim()) ?? 0;
                  try {
                    await ref
                        .read(liveApiProvider)
                        .updateItem(
                          item,
                          note: note.text,
                          body: editable ? body.text : null,
                          originalKey: editable ? key.text : null,
                          title: editable ? title.text : null,
                          artist: editable ? artist.text : null,
                          capo: editable ? parsedCapo.clamp(0, 12) : null,
                        );
                    if (context.mounted) Navigator.pop(context);
                  } on LiveException catch (error) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context)
                          .showSnackBar(SnackBar(content: Text(error.message)));
                    }
                  }
                },
                child: Text(editable ? 'Save changes' : 'Add comment'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _deleteItem(
    BuildContext context,
    WidgetRef ref,
    LiveSetlistItem item,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove song?'),
        content: Text('"${item.title}" will be removed from this live set.'),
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
      await ref.read(liveApiProvider).deleteItem(item.id);
    } on LiveException catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.message)));
      }
    }
  }
}

/// Newest-first timeline of who changed what on this link.
class _HistorySheet extends ConsumerWidget {
  const _HistorySheet({required this.token});

  final String token;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final activityAsync = ref.watch(liveActivityProvider(token));

    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.75,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'History',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  'Every change to this live setlist, newest first.',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: activityAsync.when(
              loading: () => const Center(
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              error: (error, stack) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    'Could not load history. $error',
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
              data: (activity) {
                if (activity.isEmpty) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        'No changes yet. Adds, edits and removals will show '
                        'up here.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  );
                }
                final newestFirst = activity.reversed.toList(growable: false);
                return ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                  itemCount: newestFirst.length,
                  itemBuilder: (context, index) =>
                      _ActivityRow(activity: newestFirst[index]),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _ActivityRow extends StatelessWidget {
  const _ActivityRow({required this.activity});

  final LiveActivity activity;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final actor = activity.actorName.isEmpty ? 'Someone' : activity.actorName;
    final detail = activity.detail.trim();
    final quoted = detail.isEmpty ? '' : ' "$detail"';
    final (icon, phrase) = switch (activity.action) {
      'added' => (Icons.add_circle_outline, '$actor added$quoted'),
      'edited' => (Icons.edit_outlined, '$actor edited$quoted'),
      'noted' => (
        Icons.sticky_note_2_outlined,
        '$actor changed the note on$quoted',
      ),
      'removed' => (Icons.remove_circle_outline, '$actor removed$quoted'),
      'reordered' => (Icons.swap_vert, '$actor reordered the set'),
      _ => (Icons.history, '$actor updated the setlist'),
    };

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 19, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(phrase, style: const TextStyle(fontSize: 13)),
                const SizedBox(height: 1),
                Text(
                  relativeTime(activity.createdAt),
                  style: TextStyle(
                    fontSize: 11,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Setlist discussion and per-song threads share this sheet. [itemId] is null
/// for the whole-setlist discussion.
class _CommentSheet extends ConsumerStatefulWidget {
  const _CommentSheet({
    required this.token,
    required this.itemId,
    required this.title,
    required this.canComment,
  });

  final String token;
  final String? itemId;
  final String title;
  final bool canComment;

  @override
  ConsumerState<_CommentSheet> createState() => _CommentSheetState();
}

class _CommentSheetState extends ConsumerState<_CommentSheet> {
  final TextEditingController _composer = TextEditingController();
  final FocusNode _composerFocus = FocusNode();
  bool _sending = false;

  @override
  void dispose() {
    _composer.dispose();
    _composerFocus.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final body = _composer.text.trim();
    if (body.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await ref
          .read(liveApiProvider)
          .addComment(widget.token, itemId: widget.itemId, body: body);
      if (!mounted) return;
      _composer.clear();
      _composerFocus.unfocus();
      setState(() => _sending = false);
    } on LiveException catch (error) {
      if (!mounted) return;
      setState(() => _sending = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error.message)));
    } catch (_) {
      if (!mounted) return;
      setState(() => _sending = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not post that comment.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final signedIn =
        ref.watch(signedInProvider).value ??
        ref.read(authGatewayProvider).isSignedIn;
    final currentUserId = ref.read(authGatewayProvider).currentUserId;
    final commentsAsync = ref.watch(liveCommentsProvider(widget.token));
    final comments = (commentsAsync.value ?? const <LiveComment>[])
        .where((comment) => comment.itemId == widget.itemId)
        .toList(growable: false);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final sheetHeight = (MediaQuery.sizeOf(context).height * 0.75 - keyboard)
        .clamp(260.0, MediaQuery.sizeOf(context).height);

    return Padding(
      padding: EdgeInsets.only(bottom: keyboard),
      child: SizedBox(
        height: sheetHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.itemId == null ? 'Setlist discussion' : widget.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    comments.isEmpty
                        ? (widget.itemId == null
                              ? 'Talk about the set as a whole.'
                              : 'No comments on this song yet.')
                        : '${comments.length} ${comments.length == 1 ? 'comment' : 'comments'}',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: commentsAsync.when(
                loading: () => const Center(
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                error: (error, stack) => Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'Could not load comments. $error',
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
                data: (_) {
                  if (comments.isEmpty) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Icon(
                          Icons.forum_outlined,
                          size: 38,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    );
                  }
                  return ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    itemCount: comments.length,
                    itemBuilder: (context, index) {
                      final comment = comments[index];
                      return _CommentBubble(
                        comment: comment,
                        canManage: signedIn && comment.userId == currentUserId,
                      );
                    },
                  );
                },
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 8, 12),
              child: widget.canComment
                  ? (signedIn
                        ? Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _composer,
                                  focusNode: _composerFocus,
                                  enabled: !_sending,
                                  minLines: 1,
                                  maxLines: 4,
                                  textCapitalization:
                                      TextCapitalization.sentences,
                                  decoration: const InputDecoration(
                                    hintText: 'Write a comment',
                                    isDense: true,
                                  ),
                                  onSubmitted: (_) => _send(),
                                ),
                              ),
                              IconButton.filled(
                                tooltip: 'Post comment',
                                onPressed: _sending ? null : _send,
                                icon: _sending
                                    ? const SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Icon(Icons.send, size: 19),
                              ),
                            ],
                          )
                        : SizedBox(
                            width: double.infinity,
                            child: FilledButton.tonalIcon(
                              onPressed: () => showSignInGate(context),
                              icon: const Icon(Icons.login, size: 18),
                              label: const Text('Sign in to comment'),
                            ),
                          ))
                  : Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(
                        'This link is view-only.',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CommentBubble extends ConsumerWidget {
  const _CommentBubble({required this.comment, required this.canManage});

  final LiveComment comment;
  final bool canManage;

  Future<void> _edit(BuildContext context, WidgetRef ref) async {
    final controller = TextEditingController(text: comment.body);
    final body = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Edit comment'),
        content: TextField(
          controller: controller,
          autofocus: true,
          minLines: 2,
          maxLines: 5,
          maxLength: 2000,
          decoration: const InputDecoration(hintText: 'Comment'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (body == null || body.isEmpty || body == comment.body) return;
    try {
      await ref.read(liveApiProvider).updateComment(comment.id, body);
    } on LiveException catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.message)));
      }
    }
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete comment?'),
        content: const Text('This cannot be undone.'),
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
    try {
      await ref.read(liveApiProvider).deleteComment(comment.id);
    } on LiveException catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.message)));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final author = comment.authorName.isEmpty ? 'Someone' : comment.authorName;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Flexible(
                child: Text(
                  author,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                relativeTime(comment.createdAt),
                style: TextStyle(
                  fontSize: 11,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              if (comment.edited) ...[
                const SizedBox(width: 4),
                Text(
                  '· edited',
                  style: TextStyle(
                    fontSize: 11,
                    fontStyle: FontStyle.italic,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              const Spacer(),
              if (canManage)
                PopupMenuButton<String>(
                  tooltip: 'Comment options',
                  iconSize: 18,
                  padding: EdgeInsets.zero,
                  onSelected: (value) {
                    if (value == 'edit') _edit(context, ref);
                    if (value == 'delete') _delete(context, ref);
                  },
                  itemBuilder: (context) => const [
                    PopupMenuItem(
                      value: 'edit',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.edit_outlined),
                        title: Text('Edit'),
                      ),
                    ),
                    PopupMenuItem(
                      value: 'delete',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.delete_outline),
                        title: Text('Delete'),
                      ),
                    ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 2),
          Text(comment.body, style: const TextStyle(fontSize: 13.5)),
        ],
      ),
    );
  }
}

class _LiveBadge extends StatelessWidget {
  const _LiveBadge();

  @override
  Widget build(BuildContext context) {
    final colors = ChordPlaneColors.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: colors.chord.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: colors.chord,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 4),
          Text(
            'LIVE',
            style: TextStyle(
              fontSize: 9.5,
              letterSpacing: 0.8,
              fontWeight: FontWeight.w900,
              color: colors.chord,
            ),
          ),
        ],
      ),
    );
  }
}
