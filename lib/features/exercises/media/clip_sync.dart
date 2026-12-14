import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../data/exercise_repository.dart';
import 'clip_cache.dart';
import 'clip_manifest.dart';

enum SyncOutcome {
  /// Checked recently; nothing was requested.
  notDue,

  /// Manifest read; nothing needed downloading or removing.
  upToDate,

  /// Clips were downloaded or removed.
  updated,

  /// The manifest could not be read (offline, server paused, bad data). The
  /// cache is left exactly as it was.
  failed,
}

class SyncResult {
  const SyncResult(
    this.outcome, {
    this.downloaded = 0,
    this.removed = 0,
    this.failedFiles = 0,
  });
  final SyncOutcome outcome;
  final int downloaded;
  final int removed;

  /// Clips that could not be downloaded this time (kept for the next check).
  final int failedFiles;
}

/// Brings the clip cache in line with the published manifest: downloads clips
/// that are new or changed, removes clips the manifest no longer lists (for
/// example when someone withdraws consent), and never replaces a bundled clip
/// with an older or equal version.
class ClipSync {
  ClipSync({
    required this.client,
    required this.cache,
    required this.library,
    required this.manifestUrl,
    required this.clock,
  });

  final http.Client client;
  final ClipCache cache;
  final ExerciseLibrary library;
  final Uri manifestUrl;
  final DateTime Function() clock;

  static const interval = Duration(hours: 24);

  /// Cap on what one check downloads; the rest follows on the next check.
  static const budgetBytes = 30 * 1024 * 1024;
  static const manifestTimeout = Duration(seconds: 15);
  static const fileTimeout = Duration(seconds: 30);

  bool isDue(ClipIndex index) {
    final last = index.lastCheck;
    return last == null ||
        clock().difference(last) >= interval ||
        clock().isBefore(last);
  }

  Future<(ClipIndex, SyncResult)> run(
    ClipIndex current, {
    bool force = false,
  }) async {
    if (!force && !isDue(current)) {
      return (current, const SyncResult(SyncOutcome.notDue));
    }

    final ClipManifest manifest;
    try {
      final body = await _download(
        manifestUrl,
        ClipManifestParser.maxManifestBytes,
        manifestTimeout,
      );
      manifest = ClipManifestParser.parse(
        String.fromCharCodes(body),
        manifestUrl: manifestUrl,
        isKnownExercise: (id) => library.byId(id) != null,
      );
    } on Object {
      return (current, const SyncResult(SyncOutcome.failed));
    }

    final next = Map.of(current.clips);
    final listed = {for (final c in manifest.clips) c.exerciseId: c};
    var removed = 0, downloaded = 0, failed = 0, spent = 0;

    // Gone from the manifest: stop showing it.
    for (final id in current.clips.keys) {
      if (!listed.containsKey(id)) {
        next.remove(id);
        removed++;
      }
    }

    for (final remote in manifest.clips) {
      final bundledVersion = library.byId(remote.exerciseId)!.mediaVersion;
      final cached = next[remote.exerciseId];
      if (remote.version <= bundledVersion) {
        // The app already ships this clip (or a newer one).
        if (next.remove(remote.exerciseId) != null) removed++;
        continue;
      }
      if (cached != null && cached.version >= remote.version) {
        // Same clip; the credit may still have been corrected.
        next[remote.exerciseId] = CachedClip(
          exerciseId: cached.exerciseId,
          version: cached.version,
          clipFile: cached.clipFile,
          posterFile: cached.posterFile,
          creditName: remote.creditName,
          creditUrl: remote.creditUrl,
        );
        continue;
      }
      final cost = remote.clip.bytes + remote.poster.bytes;
      if (spent + cost > budgetBytes) continue;
      try {
        final clipBytes = await _download(
          remote.clip.url,
          remote.clip.bytes,
          fileTimeout,
        );
        final posterBytes = await _download(
          remote.poster.url,
          remote.poster.bytes,
          fileTimeout,
        );
        final clipName = ClipCache.clipName(remote.exerciseId, remote.version);
        final posterName = ClipCache.posterName(
          remote.exerciseId,
          remote.version,
        );
        await cache.store(posterName, posterBytes, remote.poster.sha256);
        await cache.store(clipName, clipBytes, remote.clip.sha256);
        next[remote.exerciseId] = CachedClip(
          exerciseId: remote.exerciseId,
          version: remote.version,
          clipFile: clipName,
          posterFile: posterName,
          creditName: remote.creditName,
          creditUrl: remote.creditUrl,
        );
        spent += cost;
        downloaded++;
      } on Object {
        failed++; // keep whatever was cached before
      }
    }

    final index = ClipIndex(clips: next, lastCheck: clock());
    await cache.save(index);
    await cache.prune(index);
    final changed = downloaded > 0 || removed > 0;
    return (
      index,
      SyncResult(
        changed ? SyncOutcome.updated : SyncOutcome.upToDate,
        downloaded: downloaded,
        removed: removed,
        failedFiles: failed,
      ),
    );
  }

  /// GET with a timeout and a hard size limit (a larger body is refused).
  Future<List<int>> _download(Uri url, int maxBytes, Duration timeout) async {
    final response = await client
        .send(http.Request('GET', url))
        .timeout(timeout);
    if (response.statusCode != 200) {
      throw HttpException('status ${response.statusCode}', uri: url);
    }
    final declared = response.contentLength;
    if (declared != null && declared > maxBytes) {
      throw const HttpException('too large');
    }
    final bytes = <int>[];
    await for (final chunk in response.stream.timeout(timeout)) {
      bytes.addAll(chunk);
      if (bytes.length > maxBytes) throw const HttpException('too large');
    }
    return bytes;
  }
}
