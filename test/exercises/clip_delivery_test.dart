import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:solo_calisthenics/features/exercises/data/exercise_repository.dart';
import 'package:solo_calisthenics/features/exercises/media/clip_cache.dart';
import 'package:solo_calisthenics/features/exercises/media/clip_manifest.dart';
import 'package:solo_calisthenics/features/exercises/media/clip_sync.dart';
import 'package:solo_calisthenics/features/exercises/media/media_resolver.dart';

import '../helpers.dart';

final manifestUrl = Uri.parse(
  'https://proj.supabase.co/storage/v1/object/public/exercise-clips/manifest.json',
);

String sha(List<int> b) => sha256.convert(b).toString();

/// The bundled library, optionally with some exercises given a bundled clip.
ExerciseLibrary library({Map<String, int> bundled = const {}}) {
  final json = jsonDecode(
    File('assets/data/exercises.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  for (final e in (json['exercises'] as List).cast<Map<String, dynamic>>()) {
    final v = bundled[e['id']];
    if (v != null) {
      e.addAll({
        'media': '${e['id']}.webp',
        'poster': '${e['id']}.webp',
        'mediaVersion': v,
      });
    }
  }
  return ExerciseLibrary.fromJsonString(jsonEncode(json));
}

/// A tiny clip server: serves files and the manifest describing them.
class FakeClipServer {
  final files = <String, List<int>>{};
  final entries = <Map<String, Object?>>[];
  final requests = <String>[];
  bool offline = false;

  /// Overrides what is actually served for a path (to simulate tampering).
  final served = <String, List<int>>{};

  void publish(
    String id,
    int version, {
    String? creditName,
    String? creditUrl,
    int clipSize = 2000,
  }) {
    final clip = List<int>.generate(
      clipSize,
      (i) => (i * version + id.length) % 256,
    );
    final poster = List<int>.generate(300, (i) => (i + version) % 256);
    final clipName = '${id}_v$version.webp',
        posterName = '${id}_v${version}_poster.webp';
    files[clipName] = clip;
    files[posterName] = poster;
    entries.removeWhere((e) => e['exerciseId'] == id);
    entries.add({
      'exerciseId': id,
      'version': version,
      'clip': {'url': clipName, 'sha256': sha(clip), 'bytes': clip.length},
      'poster': {
        'url': posterName,
        'sha256': sha(poster),
        'bytes': poster.length,
      },
      'creditName': creditName,
      'creditUrl': creditUrl,
    });
  }

  void withdraw(String id) => entries.removeWhere((e) => e['exerciseId'] == id);

  late final client = MockClient((request) async {
    requests.add(request.url.pathSegments.last);
    if (offline) throw const SocketException('offline');
    final name = request.url.pathSegments.last;
    if (request.url == manifestUrl) {
      return http.Response(jsonEncode({'version': 1, 'clips': entries}), 200);
    }
    final body = served[name] ?? files[name];
    return body == null
        ? http.Response('not found', 404)
        : http.Response.bytes(body, 200);
  });
}

void main() {
  toolManifestTest();
  group('manifest parser', () {
    ClipManifest parse(Object json) => ClipManifestParser.parse(
      jsonEncode(json),
      manifestUrl: manifestUrl,
      isKnownExercise: (id) => id == 'push_up' || id == 'pull_up',
    );

    Map<String, Object?> entry({
      String id = 'push_up',
      Object version = 2,
      String clipUrl = 'push_up_v2.webp',
      Object clipBytes = 1000,
      String clipSha = 'a',
      Object? creditName,
      Object? creditUrl,
    }) => {
      'exerciseId': id,
      'version': version,
      'clip': {
        'url': clipUrl,
        'sha256': clipSha == 'a' ? 'a' * 64 : clipSha,
        'bytes': clipBytes,
      },
      'poster': {
        'url': 'push_up_v2_poster.webp',
        'sha256': 'b' * 64,
        'bytes': 100,
      },
      'creditName': creditName,
      'creditUrl': creditUrl,
    };

    test('reads a valid entry and resolves relative file names against the manifest', () {
      final m = parse({
        'version': 1,
        'clips': [entry(creditName: 'Samer', creditUrl: 'https://x.com/samer')],
      });
      final c = m.clips.single;
      expect(c.exerciseId, 'push_up');
      expect(c.version, 2);
      expect(
        c.clip.url.toString(),
        'https://proj.supabase.co/storage/v1/object/public/exercise-clips/push_up_v2.webp',
      );
      expect(c.creditName, 'Samer');
      expect(c.creditUrl, 'https://x.com/samer');
      expect(m.rejected, isEmpty);
    });

    test(
      'skips entries that are unknown, malformed, oversized or point elsewhere',
      () {
        final m = parse({
          'version': 1,
          'clips': [
            entry(id: 'not_an_exercise'),
            entry(id: '../../etc'),
            entry(version: 0),
            entry(version: '2'),
            entry(clipBytes: ClipManifestParser.maxClipBytes + 1),
            entry(clipSha: 'xyz'),
            entry(clipUrl: 'https://evil.example/push_up.webp'),
            entry(clipUrl: 'http://proj.supabase.co/push_up.webp'),
            entry(clipUrl: 'https://user@proj.supabase.co/push_up.webp'),
            entry(clipUrl: 'push_up_v2.exe'),
            'not even an object',
          ],
        });
        expect(m.clips, isEmpty);
        expect(m.rejected.length, 11);
      },
    );

    test(
      'a bad credit is dropped but the clip is kept; a link needs a valid name',
      () {
        final m = parse({
          'version': 1,
          'clips': [
            entry(creditName: '<script>', creditUrl: 'https://x.com/a'),
            entry(
              id: 'pull_up',
              clipUrl: 'pull_up_v2.webp',
              creditName: 'Ok',
              creditUrl: 'javascript:alert(1)',
            ),
          ],
        });
        final byId = {for (final c in m.clips) c.exerciseId: c};
        expect(byId['push_up']!.creditName, isNull);
        expect(byId['push_up']!.creditUrl, isNull);
        expect(byId['pull_up']!.creditName, 'Ok');
        expect(byId['pull_up']!.creditUrl, isNull);
      },
    );

    test('duplicate exercises keep the highest version', () {
      final m = parse({
        'version': 1,
        'clips': [entry(version: 3), entry(version: 5), entry(version: 4)],
      });
      expect(m.clips.single.version, 5);
    });

    test('rejects documents that are not manifests', () {
      for (final bad in [
        '[]',
        '{}',
        '{"version":2,"clips":[]}',
        'not json',
        '{"version":1}',
      ]) {
        expect(
          () => ClipManifestParser.parse(
            bad,
            manifestUrl: manifestUrl,
            isKnownExercise: (_) => true,
          ),
          throwsFormatException,
          reason: bad,
        );
      }
      expect(
        () => ClipManifestParser.parse(
          ' ' * (ClipManifestParser.maxManifestBytes + 1),
          manifestUrl: manifestUrl,
          isKnownExercise: (_) => true,
        ),
        throwsFormatException,
      );
    });
  });

  group('sync and cache', () {
    late Directory dir;
    late ClipCache cache;
    late FakeClipServer server;
    late FakeClock clock;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('clips');
      cache = ClipCache(Directory('${dir.path}/clips'));
      server = FakeClipServer();
      clock = FakeClock();
    });
    tearDown(() => dir.deleteSync(recursive: true));

    ClipSync sync({ExerciseLibrary? lib}) => ClipSync(
      client: server.client,
      cache: cache,
      library: lib ?? library(),
      manifestUrl: manifestUrl,
      clock: clock.call,
    );

    test('downloads new clips, verifies them and survives a restart', () async {
      server.publish(
        'push_up',
        1,
        creditName: 'Samer',
        creditUrl: 'https://www.instagram.com/samer',
      );
      server.publish('plank', 1);
      final (index, result) = await sync().run(ClipIndex.empty);
      expect(result.outcome, SyncOutcome.updated);
      expect(result.downloaded, 2);
      expect(index.clips.keys.toSet(), {'push_up', 'plank'});
      expect(index.lastCheck, clock.now);
      expect(
        cache.file('push_up_v1.webp')!.readAsBytesSync(),
        server.files['push_up_v1.webp'],
      );

      // A fresh start reads the same index from disk.
      final reloaded = await ClipCache(cache.directory).load();
      expect(reloaded.clips['push_up']!.creditName, 'Samer');
      expect(reloaded.lastCheck, clock.now.toUtc());
    });

    test('checks at most once a day unless forced, and then only fetches the manifest', () async {
      server.publish('push_up', 1);
      final (index, _) = await sync().run(ClipIndex.empty);
      server.requests.clear();

      clock.advance(const Duration(hours: 23));
      final (_, early) = await sync().run(index);
      expect(early.outcome, SyncOutcome.notDue);
      expect(server.requests, isEmpty);

      final (_, forced) = await sync().run(index, force: true);
      expect(forced.outcome, SyncOutcome.upToDate);
      expect(server.requests, [
        'manifest.json',
      ], reason: 'unchanged clips are not downloaded again');

      clock.advance(const Duration(hours: 2));
      expect(sync().isDue(index), isTrue);
    });

    test(
      'a new version replaces the old one and the old files are deleted',
      () async {
        server.publish('push_up', 1);
        var (index, _) = await sync().run(ClipIndex.empty);
        server.publish('push_up', 2);
        (index, _) = await sync().run(index, force: true);
        expect(index.clips['push_up']!.version, 2);
        final names = cache.directory
            .listSync()
            .map((f) => f.uri.pathSegments.last)
            .toSet();
        expect(names, {
          'index.json',
          'push_up_v2.webp',
          'push_up_v2_poster.webp',
        });
      },
    );

    test(
      'a tampered or truncated file is refused and the previous clip stays',
      () async {
        server.publish('push_up', 1);
        var (index, _) = await sync().run(ClipIndex.empty);
        server.publish('push_up', 2);
        server.served['push_up_v2.webp'] = List.filled(
          2000,
          7,
        ); // wrong bytes, right size
        final (after, result) = await sync().run(index, force: true);
        expect(result.failedFiles, 1);
        expect(after.clips['push_up']!.version, 1);
        expect(cache.file('push_up_v2.webp')!.existsSync(), isFalse);
        expect(cache.file('push_up_v1.webp')!.existsSync(), isTrue);

        server.served['push_up_v2.webp'] = List.filled(
          5000,
          7,
        ); // more than the manifest said
        final (_, again) = await sync().run(after, force: true);
        expect(again.failedFiles, 1);
      },
    );

    test(
      'a clip withdrawn from the manifest is removed from the phone',
      () async {
        server.publish('push_up', 1);
        server.publish('plank', 1);
        var (index, _) = await sync().run(ClipIndex.empty);
        server.withdraw('plank');
        final (after, result) = await sync().run(index, force: true);
        expect(result.removed, 1);
        expect(after.clips.keys, ['push_up']);
        expect(cache.file('plank_v1.webp')!.existsSync(), isFalse);
      },
    );

    test('bundled clips win until the server has a newer version', () async {
      final lib = library(bundled: {'push_up': 2});
      server.publish('push_up', 2);
      final (index, result) = await sync(lib: lib).run(ClipIndex.empty);
      expect(index.clips, isEmpty, reason: 'same version as the bundled clip');
      expect(server.requests.where((r) => r.endsWith('.webp')), isEmpty);
      expect(result.outcome, SyncOutcome.upToDate);

      server.publish('push_up', 3);
      final (newer, _) = await sync(lib: lib).run(index, force: true);
      expect(newer.clips['push_up']!.version, 3);
    });

    test('offline: nothing changes and the next start tries again', () async {
      server.publish('push_up', 1);
      final (index, _) = await sync().run(ClipIndex.empty);
      server.offline = true;
      clock.advance(const Duration(days: 2));
      final (after, result) = await sync().run(index);
      expect(result.outcome, SyncOutcome.failed);
      expect(after, same(index));
      expect(sync().isDue(after), isTrue);
      expect(cache.file('push_up_v1.webp')!.existsSync(), isTrue);
    });

    test(
      'a damaged index or missing files only mean fewer cached clips',
      () async {
        server.publish('push_up', 1);
        server.publish('plank', 1);
        await sync().run(ClipIndex.empty);
        cache.file('plank_v1.webp')!.deleteSync();
        expect((await cache.load()).clips.keys, ['push_up']);
        File('${cache.directory.path}/index.json').writeAsStringSync('{broken');
        expect((await cache.load()).clips, isEmpty);
      },
    );

    test('the cache only touches file names it created itself', () async {
      expect(cache.file('../index.json'), isNull);
      expect(cache.file('/etc/passwd'), isNull);
      expect(cache.file('push_up_v1.webp'), isNotNull);
      await expectLater(
        cache.store('../x.webp', [1], sha([1])),
        throwsArgumentError,
      );
      await expectLater(
        cache.store('push_up_v1.webp', [1, 2], sha([1])),
        throwsFormatException,
      );
      expect(cache.file('push_up_v1.webp')!.existsSync(), isFalse);
    });
  });

  group('which clip is shown', () {
    final cache = ClipCache(Directory('/does/not/matter'));
    CachedClip cached(int v) => CachedClip(
      exerciseId: 'push_up',
      version: v,
      clipFile: 'push_up_v$v.webp',
      posterFile: 'push_up_v${v}_poster.webp',
      creditName: 'Remote',
    );

    test('downloaded (newer) > bundled > placeholder', () {
      final withBundle = library(bundled: {'push_up': 2}).byId('push_up')!;
      final noBundle = library().byId('push_up')!;

      final r1 = resolveMedia(withBundle, cached: cached(3), cache: cache);
      expect(r1.source, MediaSource.downloaded);
      expect(r1.clipFile!.path, endsWith('push_up_v3.webp'));
      expect(r1.creditName, 'Remote');

      final r2 = resolveMedia(withBundle, cached: cached(2), cache: cache);
      expect(r2.source, MediaSource.bundled);
      expect(r2.clipAsset, 'assets/media/exercises/push_up.webp');

      expect(resolveMedia(withBundle).source, MediaSource.bundled);
      expect(
        resolveMedia(noBundle, cached: cached(1), cache: cache).source,
        MediaSource.downloaded,
      );
      expect(resolveMedia(noBundle).source, MediaSource.none);
    });
  });
}

// Appended: the manifest written by tool/build_manifest.py is one the app accepts.
void toolManifestTest() {
  test('the app accepts the manifest written by tool/build_manifest.py', () {
    final m = ClipManifestParser.parse(
      File('test/fixtures/manifest_from_tool.json').readAsStringSync(),
      manifestUrl: manifestUrl,
      isKnownExercise: (id) => library().byId(id) != null,
    );
    expect(m.rejected, isEmpty);
    final c = m.clips.single;
    expect(c.exerciseId, 'push_up');
    expect(c.version, 1);
    expect(c.creditName, 'سامر منذر');
    expect(
      c.clip.url.toString(),
      manifestUrl.resolve('push_up_v1.webp').toString(),
    );
  });
}
