import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/app_info.dart';
import '../../../core/providers.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/units.dart';
import '../../../l10n/app_l10n.dart';
import '../../cloud/application/cloud_providers.dart';
import '../../cloud/domain/cloud_backend.dart';
import '../../exercises/domain/credit.dart';
import '../../exercises/presentation/library_screen.dart';
import '../application/community_providers.dart';
import '../data/community_video_source.dart';
import '../domain/community_clip.dart';
import 'community_review_screen.dart';

String clipProblemText(AppL10n l, ClipProblem p) => switch (p) {
  ClipProblem.notAVideo => l.clipProblemNotVideo,
  ClipProblem.tooLowResolution => l.clipProblemResolution,
  ClipProblem.tooShort => l.clipProblemTooShort,
  ClipProblem.tooLong => l.clipProblemTooLong,
  ClipProblem.tooLarge => l.clipProblemTooLarge,
  ClipProblem.noExercise => l.clipProblemNoExercise,
  ClipProblem.badCreditName => l.clipProblemCreditName,
  ClipProblem.badCreditUrl => l.clipProblemCreditUrl,
  ClipProblem.noteTooLong => l.clipProblemNote,
  ClipProblem.ageNotConfirmed => l.clipProblemAge,
  ClipProblem.consentMissing => l.clipProblemConsent,
};

String clipErrorText(AppL10n l, CommunityClipError e) => switch (e) {
  CommunityClipError.notSignedIn => l.clipErrorSignIn,
  CommunityClipError.rateLimited => l.clipErrorRateLimited,
  CommunityClipError.invalid => l.clipErrorInvalid,
  CommunityClipError.notAllowed => l.clipErrorNotAllowed,
  CommunityClipError.failed => l.clipErrorFailed,
};

/// Send a clip of yourself doing an exercise. If the app owner approves it, it
/// becomes that exercise's example clip, with your name as the credit.
class CommunityClipScreen extends ConsumerStatefulWidget {
  const CommunityClipScreen({super.key, this.exerciseId});
  final String? exerciseId;

  @override
  ConsumerState<CommunityClipScreen> createState() =>
      _CommunityClipScreenState();
}

class _CommunityClipScreenState extends ConsumerState<CommunityClipScreen> {
  late String? _exerciseId = widget.exerciseId;
  PickedVideo? _video;
  List<ClipProblem> _videoProblems = const [];
  List<ClipProblem> _formProblems = const [];
  int _trimStart = 0;
  final _name = TextEditingController();
  final _url = TextEditingController();
  final _note = TextEditingController();
  bool _age = false;
  bool _consent = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _note.dispose();
    super.dispose();
  }

  bool get _needsTrim => _videoProblems.contains(ClipProblem.tooLong);
  bool get _videoOk =>
      _video != null && _videoProblems.every((p) => p == ClipProblem.tooLong);

  Future<void> _pickExercise() async {
    final ids = await Navigator.of(context).push<List<String>>(
      MaterialPageRoute(builder: (_) => const LibraryScreen(pickMode: true)),
    );
    if (ids != null && ids.isNotEmpty) setState(() => _exerciseId = ids.last);
  }

  Future<void> _pick({required bool camera}) async {
    final source = ref.read(communityVideoSourceProvider);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final v = await source.pick(camera: camera);
      if (v == null) return;
      final head = await source.head(v.file);
      setState(() {
        _video = v;
        _videoProblems = CommunityClipRules.checkPicked(v, head: head);
        _trimStart = 0;
      });
    } on Object {
      if (mounted) setState(() => _error = AppL10n.of(context).clipErrorPick);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _send() async {
    final l = AppL10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final backend = ref.read(cloudBackendProvider);
    final form = CommunityClipRules.checkForm(
      exerciseId: _exerciseId,
      creditName: _name.text.trim(),
      creditUrl: _url.text.trim(),
      note: _note.text.trim(),
      ageConfirmed: _age,
      consentAccepted: _consent,
    );
    setState(() {
      _formProblems = form;
      _error = _video == null ? l.clipChooseVideoFirst : null;
    });
    if (form.isNotEmpty || !_videoOk || backend == null) return;

    setState(() => _busy = true);
    PreparedClip? clip;
    try {
      clip = await ref
          .read(communityVideoSourceProvider)
          .prepare(_video!, startSeconds: _trimStart);
      final problems = CommunityClipRules.checkUpload(
        durationMs: clip.durationMs,
        sizeBytes: clip.sizeBytes,
        width: clip.width,
        height: clip.height,
      );
      if (problems.isNotEmpty) {
        setState(() => _videoProblems = problems);
        return;
      }
      await backend.submitCommunityClip(
        CommunityClipUpload(
          file: clip.file,
          exerciseId: _exerciseId!,
          creditName: _name.text.trim(),
          creditUrl: _url.text.trim().isEmpty ? null : _url.text.trim(),
          note: _note.text.trim(),
          durationMs: clip.durationMs,
          width: clip.width,
          height: clip.height,
          ageConfirmed: _age,
          consentVersion: consentVersion,
        ),
      );
      ref.invalidate(myCommunityClipsProvider);
      ref.invalidate(pendingCommunityClipsProvider);
      setState(() {
        _video = null;
        _videoProblems = const [];
        _note.clear();
        _consent = false;
      });
      messenger.showSnackBar(SnackBar(content: Text(l.clipSentForReview)));
    } on CommunityClipException catch (e) {
      setState(() => _error = clipErrorText(l, e.error));
    } on Object {
      setState(
        () => _error = clip == null ? l.clipErrorPrepare : l.clipErrorFailed,
      );
    } finally {
      final file = clip?.file;
      if (file != null && file.existsSync()) {
        file.deleteSync(); // no copy is kept on the phone
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final backend = ref.watch(cloudBackendProvider);
    final user = ref.watch(cloudUserProvider).value;
    final text = Theme.of(context).textTheme;
    Widget body;
    if (backend == null || user == null) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.volunteer_activism_outlined,
                size: 56,
                color: AppColors.secondary,
              ),
              const SizedBox(height: 12),
              Text(l.communitySignInNeeded, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              if (backend != null)
                FilledButton.icon(
                  key: const Key('community-sign-in'),
                  onPressed: () async {
                    final messenger = ScaffoldMessenger.of(context);
                    try {
                      await backend.signInWithGoogle();
                    } on Object {
                      messenger.showSnackBar(
                        SnackBar(content: Text(l.cloudFailed)),
                      );
                    }
                  },
                  icon: const Icon(Icons.login),
                  label: Text(l.signInGoogle),
                ),
            ],
          ),
        ),
      );
    } else {
      body = ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (user.isAdmin) ...[_AdminCard(), const SizedBox(height: 16)],
          Text(
            l.communityIntro,
            style: const TextStyle(color: AppColors.textSecondary),
          ),
          const SizedBox(height: 4),
          Text(
            l.communityFilmingTips,
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 16),
          _ExerciseButton(
            exerciseId: _exerciseId,
            onTap: _busy ? null : _pickExercise,
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  key: const Key('community-record'),
                  onPressed: _busy ? null : () => _pick(camera: true),
                  icon: const Icon(Icons.videocam_outlined),
                  label: Text(l.clipRecord),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  key: const Key('community-choose'),
                  onPressed: _busy ? null : () => _pick(camera: false),
                  icon: const Icon(Icons.video_library_outlined),
                  label: Text(l.clipChoose),
                ),
              ),
            ],
          ),
          if (_video != null) ...[
            const SizedBox(height: 12),
            for (final p in _videoProblems.where(
              (p) => p != ClipProblem.tooLong,
            ))
              _ProblemLine(
                key: Key('video-problem-${p.name}'),
                text: clipProblemText(l, p),
              ),
            if (_videoOk && !_needsTrim)
              _OkLine(
                text: l.communityVideoReady(
                  (_video!.durationMs / 1000).toStringAsFixed(1),
                ),
              ),
            if (_videoOk && _needsTrim) _trimmer(l),
          ],
          const SizedBox(height: 16),
          TextField(
            key: const Key('community-name'),
            controller: _name,
            maxLength: CreditRules.maxNameLength,
            decoration: InputDecoration(
              labelText: l.communityCreditName,
              helperText: l.communityCreditNameHint,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const Key('community-url'),
            controller: _url,
            keyboardType: TextInputType.url,
            textDirection: TextDirection.ltr,
            maxLength: CreditRules.maxUrlLength,
            decoration: InputDecoration(
              labelText: l.communityCreditUrl,
              helperText: l.optional,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const Key('community-note'),
            controller: _note,
            maxLength: CommunityClipRules.maxNoteLength,
            minLines: 1,
            maxLines: 3,
            decoration: InputDecoration(
              labelText: l.communityNote,
              helperText: l.optional,
            ),
          ),
          const SizedBox(height: 8),
          CheckboxListTile(
            key: const Key('community-age'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _age,
            onChanged: (v) => setState(() => _age = v ?? false),
            title: Text(l.communityAge),
          ),
          Container(
            key: const Key('community-terms'),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.surfaceElevated,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              l.communityTerms(AppInfo.developer),
              style: const TextStyle(fontSize: 13),
            ),
          ),
          CheckboxListTile(
            key: const Key('community-consent'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _consent,
            onChanged: (v) => setState(() => _consent = v ?? false),
            title: Text(l.communityConsent),
          ),
          for (final p in _formProblems)
            _ProblemLine(
              key: Key('form-problem-${p.name}'),
              text: clipProblemText(l, p),
            ),
          if (_error != null)
            _ProblemLine(key: const Key('community-error'), text: _error!),
          const SizedBox(height: 8),
          if (_busy)
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: LinearProgressIndicator(),
            ),
          FilledButton.icon(
            key: const Key('community-send'),
            onPressed: _busy ? null : _send,
            icon: const Icon(Icons.send),
            label: Text(l.communitySend),
          ),
          const SizedBox(height: 28),
          Text(
            l.communityMine,
            style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          const _MySubmissions(),
        ],
      );
    }
    return Scaffold(
      appBar: AppBar(title: Text(l.communityTitle)),
      body: body,
    );
  }

  Widget _trimmer(AppL10n l) {
    final v = _video!;
    final maxStart = CommunityClipRules.maxTrimStartSeconds(v.durationMs);
    final preview = ref.watch(trimPreviewBuilderProvider);
    return Column(
      key: const Key('community-trim'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l.communityTrimHint((v.durationMs / 1000).toStringAsFixed(1))),
        const SizedBox(height: 8),
        AspectRatio(
          aspectRatio: 16 / 9,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: ColoredBox(
              color: Colors.black,
              child: preview(v.file, _trimStart),
            ),
          ),
        ),
        Slider(
          key: const Key('community-trim-slider'),
          value: _trimStart.toDouble(),
          max: maxStart.toDouble(),
          divisions: maxStart == 0 ? null : maxStart,
          onChanged: maxStart == 0
              ? null
              : (x) => setState(() => _trimStart = x.round()),
        ),
        Text(
          l.communityTrimWindow(
            _trimStart,
            _trimStart + CommunityClipRules.maxSeconds,
          ),
          textAlign: TextAlign.center,
          style: const TextStyle(color: AppColors.textSecondary),
        ),
      ],
    );
  }
}

class _ExerciseButton extends ConsumerWidget {
  const _ExerciseButton({required this.exerciseId, required this.onTap});
  final String? exerciseId;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppL10n.of(context);
    final lang = Localizations.localeOf(context).languageCode;
    final name = exerciseId == null
        ? null
        : ref.watch(exerciseLibraryProvider).byId(exerciseId!)?.name.of(lang);
    return OutlinedButton.icon(
      key: const Key('community-exercise'),
      onPressed: onTap,
      icon: const Icon(Icons.fitness_center),
      label: Text(name ?? l.clipChooseExercise),
    );
  }
}

class _ProblemLine extends StatelessWidget {
  const _ProblemLine({super.key, required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.error_outline, size: 18, color: AppColors.error),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text, style: const TextStyle(color: AppColors.error)),
        ),
      ],
    ),
  );
}

class _OkLine extends StatelessWidget {
  const _OkLine({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      const Icon(Icons.check_circle, size: 18, color: AppColors.success),
      const SizedBox(width: 8),
      Expanded(child: Text(text)),
    ],
  );
}

class _AdminCard extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppL10n.of(context);
    final waiting = ref.watch(pendingCommunityClipsProvider).value?.length ?? 0;
    return Card(
      color: AppColors.surfaceElevated,
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        key: const Key('open-community-review'),
        leading: const Icon(
          Icons.fact_check_outlined,
          color: AppColors.primary,
        ),
        title: Text(l.reviewTitle),
        subtitle: Text(l.reviewWaiting(waiting)),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const CommunityReviewScreen(),
          ),
        ),
      ),
    );
  }
}

/// The user's own submissions and what happened to them.
class _MySubmissions extends ConsumerWidget {
  const _MySubmissions();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppL10n.of(context);
    final lang = Localizations.localeOf(context).languageCode;
    final library = ref.watch(exerciseLibraryProvider);
    final mine = ref.watch(myCommunityClipsProvider).value ?? const [];
    final dates = MaterialLocalizations.of(context);
    if (mine.isEmpty) {
      return Text(
        l.communityMineEmpty,
        style: const TextStyle(color: AppColors.textSecondary),
      );
    }
    return Column(
      children: [
        for (final s in mine)
          Card(
            key: Key('community-mine-${s.id}'),
            margin: const EdgeInsets.only(bottom: 10),
            child: ListTile(
              title: Text(
                library.byId(s.exerciseId)?.name.of(lang) ?? s.exerciseId,
              ),
              subtitle: Text(
                [
                  westernDigits(dates.formatMediumDate(s.createdAt)),
                  switch (s.status) {
                    CommunityClipStatus.pending => l.communityStatusPending,
                    CommunityClipStatus.approved => l.communityStatusApproved,
                    CommunityClipStatus.published => l.communityStatusPublished,
                    CommunityClipStatus.rejected => l.communityStatusRejected(
                      s.reviewReason ?? '',
                    ),
                  },
                ].join('\n'),
              ),
              isThreeLine: true,
              leading: Icon(
                switch (s.status) {
                  CommunityClipStatus.pending => Icons.schedule,
                  CommunityClipStatus.approved => Icons.thumb_up_alt_outlined,
                  CommunityClipStatus.published => Icons.check_circle,
                  CommunityClipStatus.rejected => Icons.block,
                },
                color: switch (s.status) {
                  CommunityClipStatus.pending => AppColors.warning,
                  CommunityClipStatus.rejected => AppColors.error,
                  _ => AppColors.success,
                },
              ),
              trailing: s.status == CommunityClipStatus.pending
                  ? IconButton(
                      key: Key('community-withdraw-${s.id}'),
                      tooltip: l.communityWithdraw,
                      icon: const Icon(Icons.undo),
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        try {
                          await ref
                              .read(cloudBackendProvider)!
                              .withdrawCommunityClip(s);
                          ref.invalidate(myCommunityClipsProvider);
                        } on Object {
                          messenger.showSnackBar(
                            SnackBar(content: Text(l.clipErrorFailed)),
                          );
                        }
                      },
                    )
                  : null,
            ),
          ),
      ],
    );
  }
}
