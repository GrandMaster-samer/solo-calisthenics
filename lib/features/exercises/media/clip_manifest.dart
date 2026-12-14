import 'dart:convert';

import '../domain/credit.dart';

/// A file listed in the clip manifest, with what it must look like on arrival.
class ClipFile {
  const ClipFile({
    required this.url,
    required this.sha256,
    required this.bytes,
  });
  final Uri url;

  /// Lowercase hex SHA-256 of the file.
  final String sha256;
  final int bytes;
}

/// One exercise's clip as published on the server.
class RemoteClip {
  const RemoteClip({
    required this.exerciseId,
    required this.version,
    required this.clip,
    required this.poster,
    this.creditName,
    this.creditUrl,
  });

  final String exerciseId;

  /// Compared with the bundled `mediaVersion`: only a higher version replaces it.
  final int version;
  final ClipFile clip;
  final ClipFile poster;
  final String? creditName;
  final String? creditUrl;
}

class ClipManifest {
  const ClipManifest({required this.clips, this.rejected = const []});
  final List<RemoteClip> clips;

  /// Why entries were skipped (for logs and tests; never shown to users).
  final List<String> rejected;
}

/// Reads the manifest the app downloads. It comes from the network, so every
/// field is checked and anything unexpected is skipped rather than trusted:
/// files must be https on the manifest's own host, sizes are capped, hashes must
/// be well formed, credits must pass [CreditRules].
abstract final class ClipManifestParser {
  static const formatVersion = 1;
  static const maxManifestBytes = 256 * 1024;
  static const maxEntries = 300;
  static const maxClipBytes = 300 * 1024;
  static const maxPosterBytes = 60 * 1024;
  static final _sha = RegExp(r'^[0-9a-f]{64}$');
  static final _id = RegExp(r'^[a-z0-9_]{1,64}$');

  /// Throws [FormatException] when the document as a whole is unusable.
  static ClipManifest parse(
    String body, {
    required Uri manifestUrl,
    required bool Function(String exerciseId) isKnownExercise,
  }) {
    if (body.length > maxManifestBytes) {
      throw const FormatException('manifest too large');
    }
    final Object? json = jsonDecode(body);
    if (json is! Map<String, dynamic>) {
      throw const FormatException('manifest is not an object');
    }
    if (json['version'] != formatVersion) {
      throw const FormatException('unsupported manifest version');
    }
    final entries = json['clips'];
    if (entries is! List) throw const FormatException('clips missing');

    final rejected = <String>[];
    final byId = <String, RemoteClip>{};
    for (final (i, raw) in entries.take(maxEntries).indexed) {
      final clip = _entry(
        raw,
        manifestUrl,
        isKnownExercise,
        (why) => rejected.add('#$i: $why'),
      );
      if (clip == null) continue;
      final existing = byId[clip.exerciseId];
      if (existing == null || clip.version > existing.version) {
        byId[clip.exerciseId] = clip;
      }
    }
    if (entries.length > maxEntries) {
      rejected.add('${entries.length - maxEntries} entries over the limit');
    }
    return ClipManifest(clips: byId.values.toList(), rejected: rejected);
  }

  static RemoteClip? _entry(
    Object? raw,
    Uri base,
    bool Function(String) isKnownExercise,
    void Function(String) reject,
  ) {
    if (raw is! Map<String, dynamic>) return _no(reject, 'not an object');
    final id = raw['exerciseId'];
    if (id is! String || !_id.hasMatch(id)) {
      return _no(reject, 'bad exercise id');
    }
    if (!isKnownExercise(id)) return _no(reject, '$id: unknown exercise');
    final version = raw['version'];
    if (version is! int || version < 1) return _no(reject, '$id: bad version');
    final clip = _file(raw['clip'], base, maxClipBytes);
    if (clip == null) return _no(reject, '$id: bad clip file');
    final poster = _file(raw['poster'], base, maxPosterBytes);
    if (poster == null) return _no(reject, '$id: bad poster file');

    // A bad credit drops the credit, not the clip.
    final name = raw['creditName'];
    final url = raw['creditUrl'];
    final creditName = name is String && CreditRules.isValidName(name)
        ? name
        : null;
    final creditUrl =
        creditName != null &&
            url is String &&
            CreditRules.safeProfileUrl(url) != null
        ? url
        : null;
    if (name != null && creditName == null) reject('$id: credit name dropped');

    return RemoteClip(
      exerciseId: id,
      version: version,
      clip: clip,
      poster: poster,
      creditName: creditName,
      creditUrl: creditUrl,
    );
  }

  static ClipFile? _file(Object? raw, Uri base, int maxBytes) {
    if (raw is! Map<String, dynamic>) return null;
    final url = raw['url'];
    final sha = raw['sha256'];
    final bytes = raw['bytes'];
    if (url is! String || url.length > 500) return null;
    if (sha is! String || !_sha.hasMatch(sha)) return null;
    if (bytes is! int || bytes <= 0 || bytes > maxBytes) return null;
    final resolved = resolve(url, base);
    if (resolved == null || !resolved.path.toLowerCase().endsWith('.webp')) {
      return null;
    }
    return ClipFile(url: resolved, sha256: sha, bytes: bytes);
  }

  /// [raw] resolved against the manifest's URL; null unless it stays on https
  /// and on the manifest's own host.
  static Uri? resolve(String raw, Uri base) {
    final parsed = Uri.tryParse(raw);
    if (parsed == null) return null;
    final uri = base.resolveUri(parsed);
    if (uri.scheme != 'https' || uri.userInfo.isNotEmpty) return null;
    if (uri.host.toLowerCase() != base.host.toLowerCase() ||
        uri.port != base.port) {
      return null;
    }
    return uri;
  }

  static Null _no(void Function(String) reject, String why) {
    reject(why);
    return null;
  }
}
