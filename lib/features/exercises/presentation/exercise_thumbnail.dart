import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/providers.dart';
import '../../../core/theme/app_colors.dart';
import '../domain/exercise.dart';
import 'exercise_media.dart';

/// Small still image of an exercise for lists: the clip's poster frame, or the
/// movement-pattern icon while the exercise has no clip yet.
class ExerciseThumbnail extends ConsumerWidget {
  const ExerciseThumbnail({
    super.key,
    required this.exerciseId,
    this.width = 64,
    this.height = 44,
  });
  final String exerciseId;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final exercise = ref.watch(exerciseLibraryProvider).byId(exerciseId);
    final poster = exercise?.poster;
    final icon = Center(
      child: Icon(
        exercise == null ? Icons.fitness_center : patternIcon(exercise.pattern),
        size: height * 0.5,
        color: AppColors.textSecondary,
      ),
    );
    return Container(
      width: width,
      height: height,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(10),
      ),
      child: poster == null
          ? icon
          : Image.asset(
              '${ExerciseMedia.posterDirectory}$poster',
              fit: BoxFit.cover,
              excludeFromSemantics: true,
              errorBuilder: (_, _, _) => icon,
            ),
    );
  }
}

/// Convenience for places that already hold the [Exercise].
extension ExerciseThumbnailX on Exercise {
  Widget thumbnail({double width = 64, double height = 44}) =>
      ExerciseThumbnail(exerciseId: id, width: width, height: height);
}
