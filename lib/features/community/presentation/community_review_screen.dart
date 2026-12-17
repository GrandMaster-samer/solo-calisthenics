import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/providers.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/units.dart';
import '../../../l10n/app_l10n.dart';
import '../../cloud/application/cloud_providers.dart';
import '../../cloud/domain/cloud_backend.dart';
import '../../cloud/presentation/coach_screens.dart'
    show clipPlayerBuilderProvider;
import '../application/community_providers.dart';
import '../domain/community_clip.dart';
import 'community_clip_screen.dart' show clipErrorText;

/// Admin only: community clips waiting for a decision.
class CommunityReviewScreen extends ConsumerWidget {
  const CommunityReviewScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppL10n.of(context);
    final lang = Localizations.localeOf(context).languageCode;
    final library = ref.watch(exerciseLibraryProvider);
    final pending = ref.watch(pendingCommunityClipsProvider).value ?? const [];
    final dates = MaterialLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l.reviewTitle)),
      body: pending.isEmpty
          ? Center(
              child: Text(
                l.reviewEmpty,
                style: const TextStyle(color: AppColors.textSecondary),
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                for (final s in pending)
                  Card(
                    margin: const EdgeInsets.only(bottom: 10),
                    clipBehavior: Clip.antiAlias,
                    child: ListTile(
                      key: Key('review-${s.id}'),
                      leading: const Icon(
                        Icons.play_circle_outline,
                        color: AppColors.secondary,
                      ),
                      title: Text(
                        library.byId(s.exerciseId)?.name.of(lang) ??
                            s.exerciseId,
                      ),
                      subtitle: Text(
                        '${s.creditName} · ${westernDigits(dates.formatMediumDate(s.createdAt))}',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => CommunityReviewDetail(submission: s),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}

class CommunityReviewDetail extends ConsumerStatefulWidget {
  const CommunityReviewDetail({super.key, required this.submission});
  final CommunitySubmission submission;

  @override
  ConsumerState<CommunityReviewDetail> createState() =>
      _CommunityReviewDetailState();
}

class _CommunityReviewDetailState extends ConsumerState<CommunityReviewDetail> {
  late final Future<Uri> _url = ref
      .read(cloudBackendProvider)!
      .communityClipUrl(widget.submission);
  bool _busy = false;

  Future<void> _decide({required bool approve}) async {
    final l = AppL10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    String? reason;
    if (!approve) {
      reason = await showDialog<String>(
        context: context,
        builder: (_) => const _ReasonDialog(),
      );
      if (reason == null) return;
    }
    setState(() => _busy = true);
    try {
      await ref
          .read(cloudBackendProvider)!
          .reviewCommunityClip(
            widget.submission.id,
            approve: approve,
            reason: reason,
          );
      ref.invalidate(pendingCommunityClipsProvider);
      ref.invalidate(myCommunityClipsProvider);
      messenger.showSnackBar(
        SnackBar(content: Text(approve ? l.reviewApproved : l.reviewRejected)),
      );
      if (mounted) Navigator.of(context).pop();
    } on CommunityClipException catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text(clipErrorText(l, e.error))),
      );
    } on Object {
      messenger.showSnackBar(SnackBar(content: Text(l.clipErrorFailed)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final lang = Localizations.localeOf(context).languageCode;
    final s = widget.submission;
    final name =
        ref.watch(exerciseLibraryProvider).byId(s.exerciseId)?.name.of(lang) ??
        s.exerciseId;
    final player = ref.watch(clipPlayerBuilderProvider);
    return Scaffold(
      appBar: AppBar(title: Text(name)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: ColoredBox(
                color: Colors.black,
                child: FutureBuilder<Uri>(
                  future: _url,
                  builder: (context, snap) => snap.hasData
                      ? player(snap.data!)
                      : Center(
                          child: snap.hasError
                              ? Text(
                                  l.clipUnavailable,
                                  style: const TextStyle(
                                    color: AppColors.textSecondary,
                                  ),
                                )
                              : const CircularProgressIndicator(),
                        ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          // Shown exactly as the athlete typed it, as plain text.
          _Field(label: l.communityCreditName, value: s.creditName),
          if (s.creditUrl != null)
            _Field(label: l.communityCreditUrl, value: s.creditUrl!, ltr: true),
          if (s.note.isNotEmpty) _Field(label: l.communityNote, value: s.note),
          const SizedBox(height: 8),
          Text(
            l.reviewChecklist,
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  key: const Key('review-reject'),
                  onPressed: _busy ? null : () => _decide(approve: false),
                  icon: const Icon(Icons.block, color: AppColors.error),
                  label: Text(l.reviewReject),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  key: const Key('review-approve'),
                  onPressed: _busy ? null : () => _decide(approve: true),
                  icon: const Icon(Icons.check),
                  label: Text(l.reviewApprove),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Field extends StatelessWidget {
  const _Field({required this.label, required this.value, this.ltr = false});
  final String label;
  final String value;
  final bool ltr;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(color: AppColors.textSecondary, fontSize: 13),
        ),
        Text(value, textDirection: ltr ? TextDirection.ltr : null),
      ],
    ),
  );
}

class _ReasonDialog extends StatefulWidget {
  const _ReasonDialog();

  @override
  State<_ReasonDialog> createState() => _ReasonDialogState();
}

class _ReasonDialogState extends State<_ReasonDialog> {
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final ok = _reason.text.trim().isNotEmpty;
    return AlertDialog(
      title: Text(l.reviewReject),
      content: TextField(
        key: const Key('review-reason'),
        controller: _reason,
        autofocus: true,
        maxLength: 300,
        minLines: 2,
        maxLines: 4,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(labelText: l.reviewReason),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.cancel),
        ),
        TextButton(
          key: const Key('review-reason-ok'),
          onPressed: ok
              ? () => Navigator.pop(context, _reason.text.trim())
              : null,
          child: Text(l.reviewReject),
        ),
      ],
    );
  }
}
