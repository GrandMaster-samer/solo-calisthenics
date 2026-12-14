import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/theme/app_colors.dart';
import '../../../l10n/app_l10n.dart';
import '../domain/credit.dart';
import '../domain/exercise.dart';
import '../media/media_providers.dart';

IconData patternIcon(MovementPattern p) => switch (p) {
  MovementPattern.push => Icons.keyboard_double_arrow_up,
  MovementPattern.pull => Icons.keyboard_double_arrow_down,
  MovementPattern.legs => Icons.directions_run,
  MovementPattern.core => Icons.adjust,
  MovementPattern.statics => Icons.balance,
};

/// Opens a link outside the app. Overridden in tests.
final openExternalUrlProvider = Provider<Future<bool> Function(Uri)>(
  (ref) =>
      (uri) => launchUrl(uri, mode: LaunchMode.externalApplication),
);

/// Looping clip of an exercise (animated WebP named in the exercise's `media`
/// field, see assets/media/README.md) with its credit, or a labeled placeholder
/// while the exercise has no clip yet.
class ExerciseMedia extends ConsumerWidget {
  const ExerciseMedia({super.key, required this.exercise});
  final Exercise exercise;

  static const directory = 'assets/media/exercises/';
  static const posterDirectory = 'assets/media/posters/';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final media = ref.watch(resolvedMediaProvider(exercise.id));
    final lang = Localizations.localeOf(context).languageCode;
    final placeholder = _Placeholder(exercise: exercise);
    final label = AppL10n.of(context).clipOf(exercise.name.of(lang));
    Widget? clip;
    if (media.clipFile != null) {
      clip = Image.file(
        media.clipFile!,
        key: const Key('exercise-clip-downloaded'),
        fit: BoxFit.contain,
        gaplessPlayback: true,
        semanticLabel: label,
        errorBuilder: (_, _, _) => placeholder,
      );
    } else if (media.clipAsset != null) {
      clip = Image.asset(
        media.clipAsset!,
        key: const Key('exercise-clip'),
        fit: BoxFit.contain,
        gaplessPlayback: true,
        semanticLabel: label,
        errorBuilder: (_, _, _) => placeholder,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AspectRatio(
          aspectRatio: 16 / 9,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: clip == null
                ? placeholder
                : ColoredBox(color: AppColors.surfaceElevated, child: clip),
          ),
        ),
        if (clip != null && CreditRules.isValidName(media.creditName))
          _CreditRow(
            name: media.creditName!,
            url: CreditRules.safeProfileUrl(media.creditUrl),
          ),
      ],
    );
  }
}

class _CreditRow extends ConsumerWidget {
  const _CreditRow({required this.name, required this.url});
  final String name;
  final Uri? url;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppL10n.of(context);
    // The name is isolated so an Arabic name in English text (or the reverse)
    // cannot reorder the surrounding words.
    final label = l.clipCredit('\u2068$name\u2069');
    final link = url;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          const Icon(
            Icons.videocam_outlined,
            size: 18,
            color: AppColors.textSecondary,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              label,
              key: const Key('clip-credit'),
              style: const TextStyle(color: AppColors.textSecondary),
            ),
          ),
          if (link != null)
            TextButton.icon(
              key: const Key('clip-credit-link'),
              onPressed: () async {
                final messenger = ScaffoldMessenger.of(context);
                final ok = await ref
                    .read(openExternalUrlProvider)(link)
                    .catchError((Object _) => false);
                if (!ok) {
                  messenger.showSnackBar(
                    SnackBar(content: Text(l.linkOpenFailed)),
                  );
                }
              },
              icon: const Icon(Icons.open_in_new, size: 18),
              label: Text(l.openProfile),
            ),
        ],
      ),
    );
  }
}

class _Placeholder extends StatelessWidget {
  const _Placeholder({required this.exercise});
  final Exercise exercise;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      key: const Key('clip-placeholder'),
      color: AppColors.surfaceElevated,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            patternIcon(exercise.pattern),
            size: 48,
            color: AppColors.textSecondary,
          ),
          const SizedBox(height: 8),
          Text(
            AppL10n.of(context).mediaPlaceholder,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 12,
              letterSpacing: 0.5,
            ),
          ),
        ],
      ),
    );
  }
}
