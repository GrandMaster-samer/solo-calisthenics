import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:solo_calisthenics/features/community/domain/community_clip.dart';

const ftyp = [
  0,
  0,
  0,
  0x18,
  0x66,
  0x74,
  0x79,
  0x70,
  0x69,
  0x73,
  0x6F,
  0x6D,
]; // ....ftypisom

PickedVideo video({
  String path = 'clip.mp4',
  int ms = 4000,
  int w = 1920,
  int h = 1080,
  int bytes = 8000000,
}) => PickedVideo(
  file: File(path),
  durationMs: ms,
  width: w,
  height: h,
  sizeBytes: bytes,
);

void main() {
  group('picked video', () {
    test('a 4-second 1080p MP4 or MOV from the camera passes', () {
      expect(CommunityClipRules.checkPicked(video(), head: ftyp), isEmpty);
      expect(
        CommunityClipRules.checkPicked(video(path: 'IMG_0001.MOV'), head: ftyp),
        isEmpty,
      );
      expect(
        CommunityClipRules.checkPicked(video(w: 1080, h: 1920), head: ftyp),
        isEmpty,
        reason: 'vertical',
      );
      expect(
        CommunityClipRules.checkPicked(video(w: 1280, h: 720), head: ftyp),
        isEmpty,
        reason: 'exactly 720p',
      );
    });

    test('file type is checked by name and by content', () {
      expect(
        CommunityClipRules.checkPicked(video(path: 'clip.gif'), head: ftyp),
        [ClipProblem.notAVideo],
      );
      expect(
        CommunityClipRules.checkPicked(video(path: 'clip.exe'), head: ftyp),
        [ClipProblem.notAVideo],
      );
      expect(
        CommunityClipRules.checkPicked(
          video(),
          head: [0x4D, 0x5A, 0, 0, 0, 0, 0, 0],
        ),
        [ClipProblem.notAVideo],
        reason: 'renamed executable',
      );
      expect(CommunityClipRules.checkPicked(video(), head: const []), [
        ClipProblem.notAVideo,
      ]);
    });

    test(
      'below 720p, too short, too long (needs trimming) or absurdly large',
      () {
        expect(
          CommunityClipRules.checkPicked(video(w: 1280, h: 719), head: ftyp),
          [ClipProblem.tooLowResolution],
        );
        expect(
          CommunityClipRules.checkPicked(video(w: 640, h: 1136), head: ftyp),
          [ClipProblem.tooLowResolution],
        );
        expect(CommunityClipRules.checkPicked(video(ms: 900), head: ftyp), [
          ClipProblem.tooShort,
        ]);
        expect(
          CommunityClipRules.checkPicked(video(ms: 5250), head: ftyp),
          isEmpty,
          reason: 'rounding margin',
        );
        expect(CommunityClipRules.checkPicked(video(ms: 5300), head: ftyp), [
          ClipProblem.tooLong,
        ]);
        expect(
          CommunityClipRules.checkPicked(
            video(bytes: 2 * 1024 * 1024 * 1024),
            head: ftyp,
          ),
          [ClipProblem.tooLarge],
        );
      },
    );

    test('trim window positions in whole seconds', () {
      expect(CommunityClipRules.maxTrimStartSeconds(4000), 0);
      expect(CommunityClipRules.maxTrimStartSeconds(5000), 0);
      expect(CommunityClipRules.maxTrimStartSeconds(12800), 7);
    });
  });

  group('upload', () {
    test(
      'the processed clip must be 720p, at most 5.5 s and at most 20 MB',
      () {
        expect(
          CommunityClipRules.checkUpload(
            durationMs: 5000,
            sizeBytes: 3000000,
            width: 1280,
            height: 720,
          ),
          isEmpty,
        );
        expect(
          CommunityClipRules.checkUpload(
            durationMs: 6000,
            sizeBytes: 21 * 1024 * 1024,
            width: 640,
            height: 360,
          ),
          [
            ClipProblem.tooLowResolution,
            ClipProblem.tooLong,
            ClipProblem.tooLarge,
          ],
        );
        expect(
          CommunityClipRules.checkUpload(
            durationMs: 5000,
            sizeBytes: 0,
            width: 1280,
            height: 720,
          ),
          [ClipProblem.tooLarge],
        );
      },
    );
  });

  group('form', () {
    List<ClipProblem> form({
      String? exercise = 'push_up',
      String name = 'Samer',
      String url = '',
      String note = '',
      bool age = true,
      bool consent = true,
    }) => CommunityClipRules.checkForm(
      exerciseId: exercise,
      creditName: name,
      creditUrl: url,
      note: note,
      ageConfirmed: age,
      consentAccepted: consent,
    );

    test('a complete form passes; the profile link is optional', () {
      expect(form(), isEmpty);
      expect(
        form(url: 'https://www.instagram.com/samer', name: 'سامر'),
        isEmpty,
      );
      expect(
        form(note: 'First rep is the cleanest.\nFilmed outside.'),
        isEmpty,
      );
    });

    test('age and consent are both required', () {
      expect(form(age: false), [ClipProblem.ageNotConfirmed]);
      expect(form(consent: false), [ClipProblem.consentMissing]);
      expect(form(age: false, consent: false), [
        ClipProblem.ageNotConfirmed,
        ClipProblem.consentMissing,
      ]);
    });

    test('exercise, credit and note are checked', () {
      expect(form(exercise: null), [ClipProblem.noExercise]);
      expect(form(name: ''), [ClipProblem.badCreditName]);
      expect(form(name: '<img src=x>'), [ClipProblem.badCreditName]);
      expect(form(url: 'http://instagram.com/x'), [ClipProblem.badCreditUrl]);
      expect(form(url: 'https://evil.example/x'), [ClipProblem.badCreditUrl]);
      expect(form(note: 'x' * (CommunityClipRules.maxNoteLength + 1)), [
        ClipProblem.noteTooLong,
      ]);
      expect(form(note: 'hidden \u202E text'), [ClipProblem.noteTooLong]);
      expect(form(note: 'null\u0000byte'), [ClipProblem.noteTooLong]);
    });
  });

  test(
    'status values from the server; unknown ones are treated as pending',
    () {
      expect(
        CommunityClipStatus.parse('published'),
        CommunityClipStatus.published,
      );
      expect(CommunityClipStatus.parse('weird'), CommunityClipStatus.pending);
      expect(CommunityClipStatus.parse(null), CommunityClipStatus.pending);
    },
  );
}
