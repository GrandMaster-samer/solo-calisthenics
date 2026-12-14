import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_calisthenics/features/exercises/data/exercise_repository.dart';

import '../helpers.dart';

/// The bundled library with test credits on two exercises.
ExerciseLibrary libraryWith(Map<String, Map<String, Object>> changes) {
  final json = jsonDecode(
    File('assets/data/exercises.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  for (final e in (json['exercises'] as List).cast<Map<String, dynamic>>()) {
    e.addAll(changes[e['id']] ?? const {});
  }
  return ExerciseLibrary.fromJsonString(jsonEncode(json));
}

Future<void> openExercise(WidgetTester tester, String id) async {
  await tester.tap(find.text('Library'));
  await tester.pumpAndSettle();
  final tile = find.byKey(Key('exercise-$id'));
  await tester.ensureVisible(tile);
  await tester.pumpAndSettle();
  await tester.tap(tile);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'a clip credit is shown and its profile link opens outside the app',
    (tester) async {
      tester.view.physicalSize = const Size(360, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final env = TestEnv(
        library: libraryWith({
          'push_up': {
            'media': 'push_up.webp', // not bundled in tests: the placeholder stands in
            'poster': 'push_up.webp',
            'mediaVersion': 1,
            'creditName': 'Samer Monzer',
            'creditUrl': 'https://www.instagram.com/samer',
          },
        }),
      );
      addTearDown(env.db.close);
      await tester.pumpWidget(env.app());
      await tester.pumpAndSettle();
      await openExercise(tester, 'push_up');

      expect(find.text('Clip: \u2068Samer Monzer\u2069'), findsOneWidget);
      await tester.tap(find.byKey(const Key('clip-credit-link')));
      await tester.pumpAndSettle();
      expect(env.openedUrls, [Uri.parse('https://www.instagram.com/samer')]);
    },
  );

  testWidgets(
    'an unsafe credit is never shown, and a bad link is not offered (Arabic)',
    (tester) async {
      tester.view.physicalSize = const Size(360, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final env = TestEnv(
        library: libraryWith({
          'push_up': {
            'media': 'push_up.webp',
            'poster': 'push_up.webp',
            'mediaVersion': 1,
            'creditName': 'سامر منذر',
            'creditUrl': 'https://evil.com/instagram.com',
          },
          'pull_up': {
            'media': 'pull_up.webp',
            'poster': 'pull_up.webp',
            'mediaVersion': 1,
            'creditName': '<script>x</script>',
          },
        }),
      );
      addTearDown(env.db.close);
      await tester.pumpWidget(env.app(locale: 'ar'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('المكتبة'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('exercise-push_up')));
      await tester.pumpAndSettle();
      expect(find.text('المقطع: \u2068سامر منذر\u2069'), findsOneWidget);
      expect(find.byKey(const Key('clip-credit-link')), findsNothing);
      await tester.tap(find.byType(BackButton).last);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('pattern-pull')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('exercise-pull_up')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('exercise-pull_up')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('clip-placeholder')), findsOneWidget);
      expect(find.byKey(const Key('clip-credit')), findsNothing);
      expect(find.textContaining('script'), findsNothing);
    },
  );
}
