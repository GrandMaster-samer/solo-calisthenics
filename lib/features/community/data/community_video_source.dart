import 'dart:io';

import 'package:image_picker/image_picker.dart';
import 'package:video_compress/video_compress.dart';

import '../domain/community_clip.dart';

/// The 5-second, 720p, silent clip that is uploaded.
class PreparedClip {
  const PreparedClip({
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

/// Camera / gallery and on-device processing, behind an interface so tests and
/// another video package can stand in.
abstract interface class CommunityVideoSource {
  /// Records or picks a video; null if the user cancelled.
  Future<PickedVideo?> pick({required bool camera});

  /// First bytes of the file, to check it really is MP4 or MOV.
  Future<List<int>> head(File file);

  /// Keeps 5 seconds from [startSeconds] (whole seconds), scales to 720p and
  /// removes sound and metadata.
  Future<PreparedClip> prepare(PickedVideo video, {required int startSeconds});
}

class DeviceCommunityVideoSource implements CommunityVideoSource {
  @override
  Future<PickedVideo?> pick({required bool camera}) async {
    final x = await ImagePicker().pickVideo(
      source: camera ? ImageSource.camera : ImageSource.gallery,
      maxDuration: const Duration(minutes: 1),
    );
    if (x == null) return null;
    final info = await VideoCompress.getMediaInfo(x.path);
    final file = File(x.path);
    return PickedVideo(
      file: file,
      durationMs: (info.duration ?? 0).round(),
      width: info.width ?? 0,
      height: info.height ?? 0,
      sizeBytes: info.filesize ?? file.lengthSync(),
    );
  }

  @override
  Future<List<int>> head(File file) async {
    final raf = await file.open();
    try {
      return await raf.read(12);
    } finally {
      await raf.close();
    }
  }

  @override
  Future<PreparedClip> prepare(
    PickedVideo video, {
    required int startSeconds,
  }) async {
    final longer = video.durationMs > CommunityClipRules.maxSeconds * 1000;
    final info = await VideoCompress.compressVideo(
      video.file.path,
      quality: VideoQuality.Res1280x720Quality,
      includeAudio: false,
      startTime: longer ? startSeconds : null,
      duration: longer ? CommunityClipRules.maxSeconds : null,
    );
    final path = info?.path;
    if (info == null || path == null) {
      throw const FileSystemException('compression failed');
    }
    final out = File(path);
    return PreparedClip(
      file: out,
      durationMs: (info.duration ?? 0).round(),
      width: info.width ?? 0,
      height: info.height ?? 0,
      sizeBytes: out.lengthSync(),
    );
  }
}
