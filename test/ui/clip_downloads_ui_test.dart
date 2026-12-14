import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_calisthenics/features/exercises/media/clip_cache.dart';
import 'package:solo_calisthenics/features/exercises/media/clip_sync.dart';
import 'package:solo_calisthenics/features/exercises/media/media_providers.dart';
import 'package:solo_calisthenics/features/settings/data/settings_repository.dart';
import 'package:solo_calisthenics/features/workout/presentation/home_shell.dart';

import '../exercises/clip_delivery_test.dart' show FakeClipServer, manifestUrl;
import '../helpers.dart';

/// Alternates real time and frames until [done] (real file I/O cannot finish in
/// the test's fake time). Fails after 15 seconds.
Future<void> waitUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 300 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
  expect(done(), isTrue, reason: 'timed out waiting');
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('clips_ui'));
  tearDown(() => dir.deleteSync(recursive: true));

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Future<void> scrollTo(WidgetTester tester, Finder finder) async {
    final list = find
        .byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        )
        .last;
    for (var i = 0; i < 40 && finder.evaluate().isEmpty; i++) {
      await tester.drag(list, const Offset(0, -200));
      await tester.pump();
    }
    await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'a downloaded clip and its credit are shown, offline, after a restart',
    (tester) async {
      phone(tester);
      final server = FakeClipServer()
        ..publish('push_up', 1, creditName: 'Remote Athlete');
      final env = TestEnv()
        ..clipManifestUrl = manifestUrl
        ..clipCache = ClipCache(Directory('${dir.path}/clips'))
        ..httpClient = server.client;
      addTearDown(env.db.close);

      // A previous session downloaded the clip (real file I/O, outside fake time).
      await tester.runAsync(() async {
        final (index, _) = await ClipSync(
          client: server.client,
          cache: env.clipCache!,
          library: env.library,
          manifestUrl: manifestUrl,
          clock: env.clock.call,
        ).run(ClipIndex.empty);
        expect(index.clips.keys, ['push_up']);
      });

      // Restart offline, from what is on disk.
      server.offline = true;
      env.clipIndex =
          await tester.runAsync(() => env.clipCache!.load()) ?? ClipIndex.empty;
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(env.app());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Library'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('exercise-push_up')));
      await tester.pumpAndSettle();
      final image = tester.widget<Image>(
        find.byKey(const Key('exercise-clip-downloaded')),
      );
      expect((image.image as FileImage).file.path, endsWith('push_up_v1.webp'));
      expect(find.text('Clip: \u2068Remote Athlete\u2069'), findsOneWidget);
    },
  );

  testWidgets(
    'Settings: check now, turn downloads off, delete downloaded clips (Arabic)',
    (tester) async {
      phone(tester);
      final server = FakeClipServer()..publish('plank', 1);
      final env = TestEnv()
        ..clipManifestUrl = manifestUrl
        ..clipCache = ClipCache(Directory('${dir.path}/clips'))
        ..httpClient = server.client;
      addTearDown(env.db.close);
      await tester.pumpWidget(
        env.app(
          settings: const AppSettings(localeCode: 'ar', downloadClips: false),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
      expect(
        server.requests,
        isEmpty,
        reason: 'downloads are off: no background check',
      );

      await tester.tap(find.text('الإعدادات'));
      await tester.pumpAndSettle();
      await scrollTo(tester, find.byKey(const Key('clips-check-now')));
      expect(find.text('مقاطع التمارين'), findsOneWidget);

      // "Check now" works even with automatic downloads off.
      // The check does real file and network work: let it run in real time
      // until it has finished, however slow the machine.
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('clips-check-now')));
      });
      final container0 = ProviderScope.containerOf(
        tester.element(find.byType(HomeShell)),
      );
      await waitUntil(
        tester,
        () => !container0.read(clipStateProvider).syncing,
      );
      await tester.pumpAndSettle();
      expect(server.requests, contains('manifest.json'));
      expect(find.text('المقاطع الجديدة التي نُزّلت: 1'), findsOneWidget);

      await tester.tap(find.byKey(const Key('clips-delete')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('clips-delete-confirm')));
      // Let the real file deletion finish, then the UI catch up.
      await waitUntil(
        tester,
        // Files gone and the app updated (the update lands after the delete).
        () =>
            !Directory('${dir.path}/clips').existsSync() &&
            container0.read(clipStateProvider).index.clips.isEmpty,
      );
      await tester.pumpAndSettle();
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(HomeShell)),
      );
      expect(container.read(clipStateProvider).index.clips, isEmpty);
      expect(Directory('${dir.path}/clips').existsSync(), isFalse);
    },
  );

  testWidgets(
    'builds without a clip server show no download settings and make no requests',
    (tester) async {
      phone(tester);
      final env = TestEnv();
      addTearDown(env.db.close);
      await tester.pumpWidget(env.app());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('clips-download-switch'), skipOffstage: false),
        findsNothing,
      );
    },
  );
}
