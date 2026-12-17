import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// A downloaded clip kept on the device.
class CachedClip {
  const CachedClip({
    required this.exerciseId,
    required this.version,
    required this.clipFile,
    required this.posterFile,
    this.creditName,
    this.creditUrl,
  });

  factory CachedClip.fromJson(Map<String, dynamic> j) => CachedClip(
    exerciseId: j['exerciseId'] as String,
    version: j['version'] as int,
    clipFile: j['clipFile'] as String,
    posterFile: j['posterFile'] as String,
    creditName: j['creditName'] as String?,
    creditUrl: j['creditUrl'] as String?,
  );

  final String exerciseId;
  final int version;

  /// File names inside the cache directory.
  final String clipFile;
  final String posterFile;
  final String? creditName;
  final String? creditUrl;

  Map<String, Object?> toJson() => {
    'exerciseId': exerciseId,
    'version': version,
    'clipFile': clipFile,
    'posterFile': posterFile,
    'creditName': creditName,
    'creditUrl': creditUrl,
  };
}

/// What is in the cache, plus when the manifest was last checked.
class ClipIndex {
  const ClipIndex({this.clips = const {}, this.lastCheck});

  static const empty = ClipIndex();

  final Map<String, CachedClip> clips;
  final DateTime? lastCheck;

  ClipIndex copyWith({Map<String, CachedClip>? clips, DateTime? lastCheck}) =>
      ClipIndex(
        clips: clips ?? this.clips,
        lastCheck: lastCheck ?? this.lastCheck,
      );
}

/// Downloaded clips live in the app's private storage, outside the install, so
/// they never count toward the app size. Public content only: not encrypted and
/// not part of backups. Every write is atomic (temporary file, then rename).
class ClipCache {
  ClipCache(this.directory);
  final Directory directory;

  static final _fileName = RegExp(r'^[a-z0-9_]+_v[0-9]+(_poster)?\.webp$');

  File get _indexFile => File(p.join(directory.path, 'index.json'));

  /// The file for a cache entry name, or null if the name is not one the cache
  /// itself would have created.
  File? file(String name) =>
      _fileName.hasMatch(name) ? File(p.join(directory.path, name)) : null;

  static String clipName(String exerciseId, int version) =>
      '${exerciseId}_v$version.webp';
  static String posterName(String exerciseId, int version) =>
      '${exerciseId}_v${version}_poster.webp';

  /// Reads the index; a missing or damaged index, or missing files, just mean
  /// fewer cached clips.
  Future<ClipIndex> load() async {
    try {
      if (!_indexFile.existsSync()) return ClipIndex.empty;
      final j =
          jsonDecode(await _indexFile.readAsString()) as Map<String, dynamic>;
      final clips = <String, CachedClip>{};
      for (final raw
          in (j['clips'] as List? ?? const []).cast<Map<String, dynamic>>()) {
        try {
          final c = CachedClip.fromJson(raw);
          if ((file(c.clipFile)?.existsSync() ?? false) &&
              (file(c.posterFile)?.existsSync() ?? false)) {
            clips[c.exerciseId] = c;
          }
        } on Object {
          // Skip a damaged entry.
        }
      }
      return ClipIndex(
        clips: clips,
        lastCheck: DateTime.tryParse(j['lastCheck'] as String? ?? ''),
      );
    } on Object {
      return ClipIndex.empty;
    }
  }

  Future<void> save(ClipIndex index) async {
    await directory.create(recursive: true);
    final body = jsonEncode({
      'lastCheck': index.lastCheck?.toUtc().toIso8601String(),
      'clips': [for (final c in index.clips.values) c.toJson()],
    });
    final tmp = File('${_indexFile.path}.tmp');
    await tmp.writeAsString(body, flush: true);
    await tmp.rename(_indexFile.path);
  }

  /// Stores [bytes] under [name] only if they hash to [sha256].
  Future<void> store(String name, List<int> bytes, String sha256Hex) async {
    final target = file(name);
    if (target == null) throw ArgumentError.value(name, 'name');
    if (sha256.convert(bytes).toString() != sha256Hex) {
      throw const FormatException('checksum mismatch');
    }
    await directory.create(recursive: true);
    final tmp = File('${target.path}.part');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(target.path);
  }

  /// Deletes clip files the index no longer refers to, and leftovers of
  /// interrupted downloads.
  Future<void> prune(ClipIndex index) async {
    if (!directory.existsSync()) return;
    final keep = {
      for (final c in index.clips.values) ...[c.clipFile, c.posterFile],
    };
    for (final f in directory.listSync().whereType<File>()) {
      final name = p.basename(f.path);
      if (name == 'index.json') continue;
      if (!keep.contains(name)) {
        try {
          f.deleteSync();
        } on Object {
          // Retried on the next prune.
        }
      }
    }
  }

  Future<int> sizeBytes() async {
    if (!directory.existsSync()) return 0;
    var total = 0;
    for (final f in directory.listSync().whereType<File>()) {
      total += f.lengthSync();
    }
    return total;
  }

  /// Removes every downloaded clip (bundled clips take over again).
  Future<void> clear() async {
    if (directory.existsSync()) await directory.delete(recursive: true);
  }
}
