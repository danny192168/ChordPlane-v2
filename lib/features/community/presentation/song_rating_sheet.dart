import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme/app_theme.dart';
import '../../../core/auth/auth_gateway.dart';
import '../../sharing/cloud/auth_gate_sheet.dart';
import '../data/community_api.dart';
import '../data/community_providers.dart';

/// Rating sheet shared by the song viewer. It keeps the community page's
/// eligibility rules, but is reachable without leaving the song.
Future<void> showSongRatingSheet(
  BuildContext context, {
  required String remoteId,
  required String songTitle,
  required double average,
  required int count,
  bool appliesToOriginal = false,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (context) => _SongRatingSheet(
      remoteId: remoteId,
      songTitle: songTitle,
      average: average,
      count: count,
      appliesToOriginal: appliesToOriginal,
    ),
  );
}

class _SongRatingSheet extends ConsumerStatefulWidget {
  const _SongRatingSheet({
    required this.remoteId,
    required this.songTitle,
    required this.average,
    required this.count,
    required this.appliesToOriginal,
  });

  final String remoteId;
  final String songTitle;
  final double average;
  final int count;
  final bool appliesToOriginal;

  @override
  ConsumerState<_SongRatingSheet> createState() => _SongRatingSheetState();
}

class _SongRatingSheetState extends ConsumerState<_SongRatingSheet> {
  final TextEditingController _comment = TextEditingController();
  int? _score;
  bool _busy = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadMyRating();
  }

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  Future<void> _loadMyRating() async {
    final signedIn =
        ref.read(signedInProvider).value ??
        ref.read(authGatewayProvider).isSignedIn;
    if (!signedIn) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    try {
      final rating = await ref
          .read(communityApiProvider)
          .myRating(widget.remoteId);
      if (!mounted) return;
      setState(() {
        _score = rating?.score;
        _comment.text = rating?.comment ?? '';
        _loading = false;
      });
    } catch (_) {
      // A missing migration or an offline device must not block the sheet.
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    final score = _score;
    if (score == null) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(communityApiProvider)
          .rate(widget.remoteId, score, _comment.text);
      ref.invalidate(communitySongProvider(widget.remoteId));
      if (!mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Thanks — your rating was saved')),
      );
    } on CommunityException catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error.message)));
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save your rating. Try again.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = ChordPlaneColors.of(context);
    final signedIn =
        ref.watch(signedInProvider).value ??
        ref.read(authGatewayProvider).isSignedIn;
    final eligibility = ref.watch(ratingEligibilityProvider);

    return SingleChildScrollView(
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
          Row(
            children: [
              Icon(Icons.star_outline, size: 20, color: colors.chord),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Rate chord accuracy',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              if (widget.count > 0)
                Text(
                  '${widget.average.toStringAsFixed(1)} (${widget.count})',
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            widget.songTitle.trim().isEmpty ? 'This song' : widget.songTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (widget.appliesToOriginal) ...[
            const SizedBox(height: 4),
            Text(
              'Your local edit is separate; this rating applies to the '
              'published version.',
              style: TextStyle(
                fontSize: 11.5,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 16),
          if (_loading)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(18),
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else if (!signedIn)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Sign in to rate how accurate these chords are.',
                  style: TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 10),
                FilledButton.tonal(
                  onPressed: () => showSignInGate(context),
                  child: const Text('Sign in'),
                ),
              ],
            )
          else
            eligibility.when(
              loading: () => const Center(
                child: Padding(
                  padding: EdgeInsets.all(18),
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
              error: (error, stack) => Text(
                'Ratings are unavailable right now. $error',
                style: TextStyle(
                  fontSize: 12.5,
                  color: theme.colorScheme.error,
                ),
              ),
              data: (state) {
                if (!state.allowed) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Ratings unlock after 3 days and one day of use.',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 6),
                      for (final reason in state.reasons)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 3),
                          child: Text(
                            '• $reason',
                            style: TextStyle(
                              fontSize: 12,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        for (var value = 1; value <= 5; value++)
                          IconButton(
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 40,
                              minHeight: 40,
                            ),
                            tooltip: '$value out of 5',
                            onPressed: _busy
                                ? null
                                : () => setState(() => _score = value),
                            icon: Icon(
                              value <= (_score ?? 0)
                                  ? Icons.star
                                  : Icons.star_border,
                              color: value <= (_score ?? 0)
                                  ? colors.chord
                                  : theme.colorScheme.outline,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _comment,
                      enabled: !_busy,
                      maxLength: 500,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        labelText: 'Comment (optional, private)',
                        hintText: 'What could be clearer?',
                      ),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: _busy || _score == null ? null : _save,
                        icon: const Icon(Icons.rate_review_outlined, size: 18),
                        label: Text(
                          _score == null ? 'Choose a rating' : 'Save rating',
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
        ],
      ),
    );
  }
}
