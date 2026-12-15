import 'dart:io';

import '../../exercises/domain/credit.dart';

/// Version of the consent text the user agreed to. Stored with every submission;
/// change it (and the server check) whenever the wording changes.
const consentVersion = '2026-12-v1';

enum CommunityClipStatus {
  /// Waiting for review.
  pending,

  /// Approved; becomes the example clip at the next publishing run.
  approved,

  /// Live in the app.
  published,

  /// Not used; see the reason.
  rejected;

  static CommunityClipStatus parse(String? s) =>
      values.where((v) => v.name == s).firstOrNull ?? pending;
}

/// A clip a user sent in to become an exercise's example clip.
class CommunitySubmission {
  const CommunitySubmission({
    required this.id,
    required this.userId,
    required this.exerciseId,
    required this.creditName,
    required this.status,
    required this.createdAt,
    this.creditUrl,
    this.note = '',
    this.videoPath,
    this.reviewReason,
    this.publishedVersion,
  });

  final String id;
  final String userId;
  final String exerciseId;
  final String creditName;
  final String? creditUrl;
  final String note;
  final CommunityClipStatus status;
  final DateTime createdAt;

  /// Storage path of the original upload (until it is published or rejected).
  final String? videoPath;
  final String? reviewReason;
  final int? publishedVersion;
}

/// A video picked on the phone, before any processing.
class PickedVideo {
  const PickedVideo({
    required this.file,
    required this.durationMs,
    required this.width,
    required this.height,
    required this.sizeBytes,
  });
  final File file;
  final int durationMs;
  final int width;
  final int height;
  final int sizeBytes;
}

/// Why a clip cannot be sent. Each maps to a message in both languages.
enum ClipProblem {
  notAVideo,
  tooLowResolution,
  tooShort,
  tooLong,
  tooLarge,
  noExercise,
  badCreditName,
  badCreditUrl,
  noteTooLong,
  ageNotConfirmed,
  consentMissing,
}

/// The rules a community clip must meet, checked on the phone before upload.
/// The server checks the same limits again (supabase/migrations/003) and the
/// publishing step re-checks the video itself with ffprobe.
abstract final class CommunityClipRules {
  static const maxSeconds = 5;

  /// Picks shorter than this are refused; longer ones are trimmed in the app.
  static const minDurationMs = 1000;

  /// The upload may run slightly over because of frame boundaries.
  static const maxUploadDurationMs = 5500;

  /// 720p or better: the shorter side of the frame.
  static const minShortSide = 720;

  /// Raw phone videos can be large; this is only a sanity limit before trimming.
  static const maxPickedBytes = 1024 * 1024 * 1024;

  /// The compressed 5-second 720p upload.
  static const maxUploadBytes = 20 * 1024 * 1024;
  static const maxNoteLength = 300;

  /// MP4 and MOV share the ISO base media format: bytes 4-8 read "ftyp".
  static bool looksLikeMp4OrMov(List<int> head, String path) {
    final ext = path.toLowerCase();
    if (!(ext.endsWith('.mp4') ||
        ext.endsWith('.mov') ||
        ext.endsWith('.m4v'))) {
      return false;
    }
    return head.length >= 8 &&
        String.fromCharCodes(head.sublist(4, 8)) == 'ftyp';
  }

  /// Problems with a picked video ([ClipProblem.tooLong] means: trim it first).
  static List<ClipProblem> checkPicked(
    PickedVideo v, {
    required List<int> head,
  }) => [
    if (!looksLikeMp4OrMov(head, v.file.path)) ClipProblem.notAVideo,
    if (v.width <= 0 ||
        v.height <= 0 ||
        (v.width < v.height ? v.width : v.height) < minShortSide)
      ClipProblem.tooLowResolution,
    if (v.durationMs < minDurationMs) ClipProblem.tooShort,
    if (v.durationMs > maxSeconds * 1000 + 250) ClipProblem.tooLong,
    if (v.sizeBytes > maxPickedBytes) ClipProblem.tooLarge,
  ];

  /// Problems with the processed clip that would be uploaded.
  static List<ClipProblem> checkUpload({
    required int durationMs,
    required int sizeBytes,
    required int width,
    required int height,
  }) => [
    if ((width < height ? width : height) < minShortSide)
      ClipProblem.tooLowResolution,
    if (durationMs < minDurationMs) ClipProblem.tooShort,
    if (durationMs > maxUploadDurationMs) ClipProblem.tooLong,
    if (sizeBytes <= 0 || sizeBytes > maxUploadBytes) ClipProblem.tooLarge,
  ];

  /// Problems with the form: exercise, credit, note, age and consent.
  static List<ClipProblem> checkForm({
    required String? exerciseId,
    required String creditName,
    required String creditUrl,
    required String note,
    required bool ageConfirmed,
    required bool consentAccepted,
  }) => [
    if (exerciseId == null) ClipProblem.noExercise,
    if (!CreditRules.isValidName(creditName)) ClipProblem.badCreditName,
    if (creditUrl.isNotEmpty && CreditRules.safeProfileUrl(creditUrl) == null)
      ClipProblem.badCreditUrl,
    if (note.length > maxNoteLength || !isPlainText(note))
      ClipProblem.noteTooLong,
    if (!ageConfirmed) ClipProblem.ageNotConfirmed,
    if (!consentAccepted) ClipProblem.consentMissing,
  ];

  /// Free text without control or direction-override characters (line breaks allowed).
  static bool isPlainText(String s) =>
      !RegExp(r'[\u0000-\u0009\u000B-\u001F\u007F\u202A-\u202E\u2066-\u2069]')
          .hasMatch(s);

  /// Start positions (whole seconds) for the 5-second window of a longer video.
  static int maxTrimStartSeconds(int durationMs) {
    final s = (durationMs - maxSeconds * 1000) ~/ 1000;
    return s < 0 ? 0 : s;
  }
}
