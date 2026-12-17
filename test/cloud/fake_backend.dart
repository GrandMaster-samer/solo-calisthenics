import 'dart:async';
import 'dart:io';

import 'package:solo_calisthenics/features/cloud/data/clip_source.dart';
import 'package:solo_calisthenics/features/cloud/domain/cloud_backend.dart';
import 'package:solo_calisthenics/features/community/domain/community_clip.dart';

/// In-memory server that follows the [CloudBackend] contract, including the
/// access rules the real SQL policies enforce.
class FakeCloudBackend implements CloudBackend {
  FakeCloudBackend({required this.clock});
  final DateTime Function() clock;

  /// Who "Sign in with Google" signs in as.
  CloudUser nextUser = const CloudUser(
    id: 'athlete-1',
    email: 'athlete@example.com',
  );
  bool failNextCall = false;

  final backups = <String, List<int>>{}; // user id -> stored bytes
  final backupTimes = <String, DateTime>{};
  final clips = <String, List<int>>{}; // storage path -> bytes
  final _rows = <Submission>[];
  final _users = StreamController<CloudUser?>.broadcast();
  CloudUser? _user;
  var _nextId = 1;

  void _maybeFail() {
    if (failNextCall) {
      failNextCall = false;
      throw const SocketException('offline');
    }
  }

  CloudUser get _me => _user ?? (throw const NotSignedInException());

  @override
  CloudUser? get currentUser => _user;

  @override
  Stream<CloudUser?> get userChanges async* {
    yield _user;
    yield* _users.stream;
  }

  @override
  Future<void> signInWithGoogle() async {
    _maybeFail();
    _user = nextUser;
    _users.add(_user);
  }

  @override
  Future<void> signOut() async {
    _user = null;
    _users.add(null);
  }

  @override
  Future<void> deleteMyCloudData() async {
    final id = _me.id;
    backups.remove(id);
    backupTimes.remove(id);
    clips.removeWhere((path, _) => path.startsWith('$id/'));
    _rows.removeWhere((s) => s.userId == id);
  }

  @override
  Future<void> uploadBackup(File encryptedBackup) async {
    _maybeFail();
    final bytes = encryptedBackup.readAsBytesSync();
    if (bytes.length > CloudLimits.maxBackupBytes) {
      throw CloudFileTooLargeException(
        bytes.length,
        CloudLimits.maxBackupBytes,
      );
    }
    backups[_me.id] = bytes;
    backupTimes[_me.id] = clock();
  }

  @override
  Future<CloudBackupInfo?> backupInfo() async {
    final bytes = backups[_me.id];
    return bytes == null
        ? null
        : CloudBackupInfo(
            updatedAt: backupTimes[_me.id]!,
            sizeBytes: bytes.length,
          );
  }

  @override
  Future<void> downloadBackup(File into) async {
    _maybeFail();
    final bytes = backups[_me.id];
    if (bytes == null) throw StateError('no backup');
    into.writeAsBytesSync(bytes);
  }

  @override
  Future<Submission> submitClip({
    required File clip,
    required String exerciseId,
    required String note,
  }) async {
    _maybeFail();
    final bytes = clip.readAsBytesSync();
    if (bytes.length > CloudLimits.maxClipBytes) {
      throw CloudFileTooLargeException(bytes.length, CloudLimits.maxClipBytes);
    }
    final id = 's${_nextId++}';
    final path = '${_me.id}/$id.mp4';
    clips[path] = bytes;
    final s = Submission(
      id: id,
      userId: _me.id,
      exerciseId: exerciseId,
      note: note,
      status: SubmissionStatus.pending,
      createdAt: clock(),
      videoPath: path,
    );
    _rows.add(s);
    return s;
  }

  @override
  Future<List<Submission>> mySubmissions() async =>
      _rows.where((s) => s.userId == _me.id).toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  @override
  Future<List<Submission>> reviewQueue() async {
    if (!_me.isCoach) {
      return const []; // row-level security: athletes see only their own
    }
    return _rows.where((s) => s.status == SubmissionStatus.pending).toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
  }

  @override
  Future<Uri> clipUrl(Submission submission) async {
    final path = submission.videoPath;
    if (path == null || !clips.containsKey(path)) {
      throw StateError('clip already deleted');
    }
    if (!_me.isCoach && submission.userId != _me.id) {
      throw StateError('forbidden');
    }
    return Uri.parse('https://fake.invalid/$path?token=short-lived');
  }

  Submission _copy(
    Submission s, {
    SubmissionStatus? status,
    String? feedback,
    DateTime? reviewedAt,
    bool dropClip = false,
  }) => Submission(
    id: s.id,
    userId: s.userId,
    exerciseId: s.exerciseId,
    note: s.note,
    status: status ?? s.status,
    createdAt: s.createdAt,
    videoPath: dropClip ? null : s.videoPath,
    feedback: feedback ?? s.feedback,
    reviewedAt: reviewedAt ?? s.reviewedAt,
  );

  @override
  Future<void> sendFeedback(String submissionId, String feedback) async {
    _maybeFail();
    if (!_me.isCoach) throw StateError('forbidden');
    final i = _rows.indexWhere((s) => s.id == submissionId);
    clips.remove(_rows[i].videoPath);
    _rows[i] = _copy(
      _rows[i],
      status: SubmissionStatus.reviewed,
      feedback: feedback,
      reviewedAt: clock(),
      dropClip: true,
    );
  }

  @override
  Future<int> purgeExpiredClips({required DateTime now}) async {
    final me = _me;
    var removed = 0;
    for (var i = 0; i < _rows.length; i++) {
      final s = _rows[i];
      if (s.videoPath == null || !s.isExpired(now)) continue;
      if (!me.isCoach && s.userId != me.id) continue;
      clips.remove(s.videoPath);
      _rows[i] = _copy(s, dropClip: true);
      removed++;
    }
    return removed;
  }

  // ---- Community clips: same rules as supabase/migrations/003 ----
  final community = <CommunitySubmission>[];
  final communityFiles = <String, List<int>>{};
  final events = <String>[];

  CommunitySubmission _copyCommunity(
    CommunitySubmission c, {
    CommunityClipStatus? status,
    String? reason,
    bool dropVideo = false,
  }) => CommunitySubmission(
    id: c.id,
    userId: c.userId,
    exerciseId: c.exerciseId,
    creditName: c.creditName,
    creditUrl: c.creditUrl,
    note: c.note,
    status: status ?? c.status,
    createdAt: c.createdAt,
    videoPath: dropVideo ? null : c.videoPath,
    reviewReason: reason ?? c.reviewReason,
  );

  @override
  Future<CommunitySubmission> submitCommunityClip(CommunityClipUpload u) async {
    _maybeFail();
    final me = _user;
    if (me == null) {
      throw const CommunityClipException(CommunityClipError.notSignedIn);
    }
    final mine = community.where((c) => c.userId == me.id);
    final today = mine
        .where(
          (c) => clock().difference(c.createdAt) < const Duration(hours: 24),
        )
        .length;
    final waiting = mine
        .where((c) => c.status == CommunityClipStatus.pending)
        .length;
    if (today >= 3 || waiting >= 5) {
      events.add('refused:rate_limited');
      throw const CommunityClipException(CommunityClipError.rateLimited);
    }
    final valid =
        CommunityClipRules.checkForm(
          exerciseId: u.exerciseId,
          creditName: u.creditName,
          creditUrl: u.creditUrl ?? '',
          note: u.note,
          ageConfirmed: u.ageConfirmed,
          consentAccepted: u.consentVersion == consentVersion,
        ).isEmpty &&
        CommunityClipRules.checkUpload(
          durationMs: u.durationMs,
          sizeBytes: u.file.lengthSync(),
          width: u.width,
          height: u.height,
        ).isEmpty;
    if (!valid) {
      events.add('refused:invalid');
      throw const CommunityClipException(CommunityClipError.invalid);
    }
    final path =
        '${me.id}/${clock().millisecondsSinceEpoch}${community.length}.mp4';
    communityFiles[path] = u.file.readAsBytesSync();
    final c = CommunitySubmission(
      id: 'c${_nextId++}',
      userId: me.id,
      exerciseId: u.exerciseId,
      creditName: u.creditName,
      creditUrl: u.creditUrl,
      note: u.note,
      status: CommunityClipStatus.pending,
      createdAt: clock(),
      videoPath: path,
    );
    community.add(c);
    events.add('submitted');
    return c;
  }

  @override
  Future<List<CommunitySubmission>> myCommunityClips() async =>
      community.where((c) => c.userId == _me.id).toList().reversed.toList();

  @override
  Future<void> withdrawCommunityClip(CommunitySubmission s) async {
    community.removeWhere(
      (c) =>
          c.id == s.id &&
          c.userId == _me.id &&
          c.status == CommunityClipStatus.pending,
    );
    communityFiles.remove(s.videoPath);
  }

  @override
  Future<List<CommunitySubmission>> pendingCommunityClips() async => _me.isAdmin
      ? community.where((c) => c.status == CommunityClipStatus.pending).toList()
      : const [];

  @override
  Future<Uri> communityClipUrl(CommunitySubmission s) async {
    if (!_me.isAdmin && s.userId != _me.id) throw StateError('forbidden');
    return Uri.parse(
      'https://fake.invalid/community/${s.videoPath}?token=short',
    );
  }

  @override
  Future<void> reviewCommunityClip(
    String id, {
    required bool approve,
    String? reason,
  }) async {
    _maybeFail();
    if (!_me.isAdmin) {
      throw const CommunityClipException(CommunityClipError.notAllowed);
    }
    final r = reason?.trim() ?? '';
    final i = community.indexWhere(
      (c) => c.id == id && c.status == CommunityClipStatus.pending,
    );
    if (i < 0 || (!approve && (r.isEmpty || r.length > 300))) {
      throw const CommunityClipException(CommunityClipError.invalid);
    }
    community[i] = _copyCommunity(
      community[i],
      status: approve
          ? CommunityClipStatus.approved
          : CommunityClipStatus.rejected,
      reason: approve ? null : r,
    );
    events.add(approve ? 'approved' : 'rejected');
  }
}

/// Stands in for the camera and the video encoder.
class FakeClipSource implements ClipSource {
  FakeClipSource(this.directory);
  final Directory directory;
  bool tooLong = false;
  var _n = 0;

  @override
  Future<File?> pick({required bool camera}) async {
    if (tooLong) throw const ClipTooLongException();
    return File('${directory.path}/clip${_n++}.mp4')
      ..writeAsBytesSync(List.filled(2048, 1));
  }
}
