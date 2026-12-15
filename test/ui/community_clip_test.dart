import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_calisthenics/features/cloud/domain/cloud_backend.dart';
import 'package:solo_calisthenics/features/community/data/community_video_source.dart';
import 'package:solo_calisthenics/features/community/domain/community_clip.dart';
import 'package:solo_calisthenics/features/community/presentation/community_clip_screen.dart';

import '../cloud/fake_backend.dart';
import '../helpers.dart';

/// Stands in for the camera, gallery and video encoder.
class FakeVideoSource implements CommunityVideoSource {
  FakeVideoSource(this.dir);
  final Directory dir;
  int durationMs = 4000, width = 1920, height = 1080;
  bool realVideo = true;
  int? preparedFrom;
  var _n = 0;

  @override
  Future<PickedVideo?> pick({required bool camera}) async {
    final f = File('${dir.path}/pick${_n++}.mov')
      ..writeAsBytesSync(
        realVideo
            ? [0, 0, 0, 0x18, ...'ftypqt  '.codeUnits, ...List.filled(500, 1)]
            : [0x4D, 0x5A],
      );
    return PickedVideo(
      file: f,
      durationMs: durationMs,
      width: width,
      height: height,
      sizeBytes: f.lengthSync(),
    );
  }

  @override
  Future<List<int>> head(File file) async =>
      file.readAsBytesSync().take(12).toList();

  @override
  Future<PreparedClip> prepare(
    PickedVideo video, {
    required int startSeconds,
  }) async {
    preparedFrom = startSeconds;
    final out = File('${dir.path}/prepared${_n++}.mp4')
      ..writeAsBytesSync(List.filled(4000, 2));
    final ms = video.durationMs > 5000 ? 5000 : video.durationMs;
    return PreparedClip(
      file: out,
      durationMs: ms,
      width: 1280,
      height: 720,
      sizeBytes: out.lengthSync(),
    );
  }
}

/// Scrolls the page down until [f] has been built. Drags the page's own list:
/// multi-line text fields are scrollables too and would swallow the drag.
Future<void> seek(WidgetTester tester, Finder f) async {
  final list = find.byType(ListView).last;
  // Down first, then back up: the target may be above the current position.
  for (final dy in const [-200.0, 200.0]) {
    for (var i = 0; i < 30 && f.evaluate().isEmpty; i++) {
      await tester.drag(list, Offset(0, dy));
      await tester.pump();
    }
  }
}

/// Ticks a checkbox row if it is not ticked yet.
Future<void> tick(WidgetTester tester, Key key) async {
  await seek(tester, find.byKey(key));
  if (tester.widget<CheckboxListTile>(find.byKey(key)).value != true) {
    await Scrollable.ensureVisible(
      tester.element(find.byKey(key)),
      alignment: 0.5,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(key));
    await tester.pumpAndSettle();
  }
}

void main() {
  late Directory dir;
  late TestEnv env;
  late FakeCloudBackend backend;
  late FakeVideoSource source;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('community');
    env = TestEnv();
    backend = FakeCloudBackend(clock: env.clock.call);
    source = FakeVideoSource(dir);
    env
      ..cloud = backend
      ..communityVideoSource = source;
    await backend.signInWithGoogle();
  });
  tearDown(() async {
    await env.db.close();
    dir.deleteSync(recursive: true);
  });

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Future<void> tapOn(WidgetTester tester, Finder f) async {
    await seek(tester, f);
    await Scrollable.ensureVisible(tester.element(f), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  Future<void> openFromExercise(
    WidgetTester tester, {
    String locale = 'en',
  }) async {
    phone(tester);
    await tester.pumpWidget(env.app(locale: locale));
    await tester.pumpAndSettle();
    await tester.tap(find.text(locale == 'en' ? 'Library' : 'المكتبة'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const Key('exercise-push_up')).hitTestable().first,
    );
    await tester.pumpAndSettle();
    await tapOn(tester, find.byKey(const Key('share-clip')));
    expect(find.byType(CommunityClipScreen), findsOneWidget);
  }

  Future<void> fillAndSend(
    WidgetTester tester, {
    String name = 'Samer Monzer',
  }) async {
    await tapOn(tester, find.byKey(const Key('community-name')));
    await tester.enterText(find.byKey(const Key('community-name')), name);
    await tapOn(tester, find.byKey(const Key('community-url')));
    await tester.enterText(
      find.byKey(const Key('community-url')),
      'https://www.instagram.com/samer',
    );
    await tick(tester, const Key('community-age'));
    await tick(tester, const Key('community-consent'));
    await tapOn(tester, find.byKey(const Key('community-send')));
  }

  testWidgets(
    'a long video is trimmed to the chosen 5 seconds and sent for review',
    (tester) async {
      source.durationMs = 12800;
      await openFromExercise(tester);
      await tapOn(tester, find.byKey(const Key('community-record')));
      expect(find.byKey(const Key('community-trim')), findsOneWidget);
      expect(find.text('Seconds 0 to 5'), findsOneWidget);

      final slider = find.byKey(const Key('community-trim-slider'));
      final box = tester.getRect(slider);
      await tester.tapAt(
        Offset(box.left + 24 + (box.width - 48) * 3 / 7, box.center.dy),
      );
      await tester.pumpAndSettle();
      expect(find.text('Seconds 3 to 8'), findsOneWidget);
      expect(find.text('PREVIEW from 3'), findsOneWidget);

      await fillAndSend(tester);
      expect(source.preparedFrom, 3);
      final sent = backend.community.single;
      expect(sent.exerciseId, 'push_up');
      expect(sent.creditName, 'Samer Monzer');
      expect(sent.creditUrl, 'https://www.instagram.com/samer');
      expect(sent.status, CommunityClipStatus.pending);
      await seek(tester, find.text('Sent. You will see the decision below.'));
      expect(
        find.text('Sent. You will see the decision below.'),
        findsOneWidget,
      );
      expect(
        dir.listSync().whereType<File>().where(
          (f) => f.path.contains('prepared'),
        ),
        isEmpty,
        reason: 'the processed copy is deleted after upload',
      );
      await tapOn(tester, find.byKey(Key('community-mine-${sent.id}')));
      expect(find.textContaining('Waiting for review'), findsOneWidget);
    },
  );

  testWidgets(
    'nothing is sent until every rule is met, and each problem is explained',
    (tester) async {
      await openFromExercise(tester);
      await tapOn(tester, find.byKey(const Key('community-send')));
      await seek(tester, find.text('Record or choose a video first.'));
      expect(find.text('Record or choose a video first.'), findsOneWidget);
      expect(
        find.byKey(const Key('form-problem-badCreditName')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('form-problem-ageNotConfirmed')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('form-problem-consentMissing')),
        findsOneWidget,
      );

      source.width = 1280;
      source.height = 600;
      await tapOn(tester, find.byKey(const Key('community-choose')));
      await seek(
        tester,
        find.text('The video must be at least 720p. Film in HD or higher.'),
      );
      expect(
        find.text('The video must be at least 720p. Film in HD or higher.'),
        findsOneWidget,
      );

      source
        ..width = 1920
        ..height = 1080
        ..realVideo = false;
      await tapOn(tester, find.byKey(const Key('community-choose')));
      await seek(tester, find.text('This file is not an MP4 or MOV video.'));
      expect(
        find.text('This file is not an MP4 or MOV video.'),
        findsOneWidget,
      );

      source.realVideo = true;
      await tapOn(tester, find.byKey(const Key('community-choose')));
      await tapOn(tester, find.byKey(const Key('community-url')));
      await tester.enterText(
        find.byKey(const Key('community-url')),
        'http://evil.example/x',
      );
      await fillAndSend(tester, name: '<b>me</b>');
      expect(
        find.byKey(const Key('form-problem-badCreditName')),
        findsOneWidget,
      );
      expect(backend.community, isEmpty);
    },
  );

  testWidgets('the daily limit is explained; a pending clip can be withdrawn', (
    tester,
  ) async {
    await openFromExercise(tester);
    for (var i = 0; i < 3; i++) {
      await tapOn(tester, find.byKey(const Key('community-choose')));
      await fillAndSend(tester);
    }
    expect(backend.community.length, 3);
    await tapOn(tester, find.byKey(const Key('community-choose')));
    await fillAndSend(tester);
    await seek(
      tester,
      find.textContaining('You have reached the limit for now'),
    );
    expect(
      find.textContaining('You have reached the limit for now'),
      findsOneWidget,
    );
    expect(backend.community.length, 3);

    final first = backend.community.first;
    await tapOn(tester, find.byKey(Key('community-withdraw-${first.id}')));
    expect(backend.community.length, 2);
  });

  testWidgets(
    'admin review: reject needs a reason the athlete then sees; approve (Arabic)',
    (tester) async {
      // The athlete sends two clips.
      for (var i = 0; i < 2; i++) {
        final f = File('${dir.path}/c$i.mp4')
          ..writeAsBytesSync(List.filled(1000, 1));
        await backend.submitCommunityClip(
          CommunityClipUpload(
            file: f,
            exerciseId: i == 0 ? 'push_up' : 'pull_up',
            creditName: 'Athlete',
            durationMs: 4000,
            width: 1280,
            height: 720,
            ageConfirmed: true,
            consentVersion: consentVersion,
          ),
        );
      }
      await backend.signOut();
      backend.nextUser = const CloudUser(
        id: 'owner',
        email: 'owner@example.com',
        isAdmin: true,
      );
      await backend.signInWithGoogle();

      phone(tester);
      await tester.pumpWidget(env.app(locale: 'ar'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('التقدّم'));
      await tester.pumpAndSettle();
      await tapOn(tester, find.byKey(const Key('open-community')));
      expect(find.text('مقاطع بالانتظار: 2'), findsOneWidget);
      await tapOn(tester, find.byKey(const Key('open-community-review')));

      await tapOn(tester, find.byKey(Key('review-${backend.community[0].id}')));
      expect(
        find.textContaining('PLAYER https://fake.invalid/community/'),
        findsOneWidget,
      );
      await tapOn(tester, find.byKey(const Key('review-reject')));
      final ok = find.byKey(const Key('review-reason-ok'));
      expect(
        tester.widget<TextButton>(ok).onPressed,
        isNull,
        reason: 'a reason is required',
      );
      await tester.enterText(
        find.byKey(const Key('review-reason')),
        'Feet leave the frame',
      );
      await tester.pump();
      await tester.tap(ok);
      await tester.pumpAndSettle();
      expect(backend.community[0].status, CommunityClipStatus.rejected);
      expect(backend.community[0].reviewReason, 'Feet leave the frame');

      await tapOn(tester, find.byKey(Key('review-${backend.community[1].id}')));
      await tapOn(tester, find.byKey(const Key('review-approve')));
      expect(backend.community[1].status, CommunityClipStatus.approved);
      expect(find.text('لا توجد مقاطع بانتظار المراجعة.'), findsOneWidget);
      expect(backend.events, containsAll(['rejected', 'approved']));
    },
  );

  testWidgets('non-admins never see the review screen', (tester) async {
    await openFromExercise(tester);
    expect(find.byKey(const Key('open-community-review')), findsNothing);
  });

  testWidgets('builds without a backend show no way to share clips', (
    tester,
  ) async {
    phone(tester);
    env.cloud = null; // same app, no backend configured
    await tester.pumpWidget(env.app());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Library'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const Key('exercise-push_up')).hitTestable().first,
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('share-clip'), skipOffstage: false),
      findsNothing,
    );
  });
}
