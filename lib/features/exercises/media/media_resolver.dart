import 'dart:io';

import '../domain/exercise.dart';
import '../presentation/exercise_media.dart' show ExerciseMedia;
import 'clip_cache.dart';

enum MediaSource { downloaded, bundled, none }

/// Which clip to show for an exercise, and its credit.
class ResolvedMedia {
  const ResolvedMedia._({
    required this.source,
    this.clipAsset,
    this.posterAsset,
    this.clipFile,
    this.posterFile,
    this.creditName,
    this.creditUrl,
    this.version = 0,
  });

  static const none = ResolvedMedia._(source: MediaSource.none);

  final MediaSource source;
  final String? clipAsset;
  final String? posterAsset;
  final File? clipFile;
  final File? posterFile;
  final String? creditName;
  final String? creditUrl;
  final int version;

  bool get hasClip => source != MediaSource.none;
}

/// Downloaded clip if it is newer than the bundled one, else the bundled clip,
/// else nothing (the placeholder). All three work without internet.
ResolvedMedia resolveMedia(Exercise e, {CachedClip? cached, ClipCache? cache}) {
  if (cached != null && cache != null && cached.version > e.mediaVersion) {
    final clip = cache.file(cached.clipFile);
    final poster = cache.file(cached.posterFile);
    if (clip != null && poster != null) {
      return ResolvedMedia._(
        source: MediaSource.downloaded,
        clipFile: clip,
        posterFile: poster,
        creditName: cached.creditName,
        creditUrl: cached.creditUrl,
        version: cached.version,
      );
    }
  }
  if (e.media != null) {
    return ResolvedMedia._(
      source: MediaSource.bundled,
      clipAsset: '${ExerciseMedia.directory}${e.media}',
      posterAsset: e.poster == null
          ? null
          : '${ExerciseMedia.posterDirectory}${e.poster}',
      creditName: e.creditName,
      creditUrl: e.creditUrl,
      version: e.mediaVersion,
    );
  }
  return ResolvedMedia.none;
}
