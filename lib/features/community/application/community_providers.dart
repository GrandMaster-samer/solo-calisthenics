import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../../cloud/application/cloud_providers.dart';
import '../data/community_video_source.dart';
import '../domain/community_clip.dart';

final communityVideoSourceProvider = Provider<CommunityVideoSource>(
  (ref) => DeviceCommunityVideoSource(),
);

/// Builds the looping preview used while trimming. Overridden in tests (no video
/// engine there).
final trimPreviewBuilderProvider =
    Provider<Widget Function(File file, int startSeconds)>(
      (ref) =>
          (file, start) => TrimPreview(file: file, startSeconds: start),
    );

final myCommunityClipsProvider = FutureProvider<List<CommunitySubmission>>((
  ref,
) async {
  final user = ref.watch(cloudUserProvider).value;
  final backend = ref.watch(cloudBackendProvider);
  return user == null || backend == null
      ? const []
      : backend.myCommunityClips();
});

final pendingCommunityClipsProvider = FutureProvider<List<CommunitySubmission>>(
  (ref) async {
    final user = ref.watch(cloudUserProvider).value;
    final backend = ref.watch(cloudBackendProvider);
    return user == null || !user.isAdmin || backend == null
        ? const []
        : backend.pendingCommunityClips();
  },
);

/// Plays the chosen 5-second window of a local video in a loop.
class TrimPreview extends StatefulWidget {
  const TrimPreview({
    super.key,
    required this.file,
    required this.startSeconds,
  });
  final File file;
  final int startSeconds;

  @override
  State<TrimPreview> createState() => _TrimPreviewState();
}

class _TrimPreviewState extends State<TrimPreview> {
  late final VideoPlayerController _c = VideoPlayerController.file(widget.file);
  bool _ready = false;

  Duration get _start => Duration(seconds: widget.startSeconds);

  @override
  void initState() {
    super.initState();
    _c.setVolume(0);
    _c.addListener(_loopWindow);
    _c
        .initialize()
        .then((_) async {
          await _c.seekTo(_start);
          await _c.play();
          if (mounted) setState(() => _ready = true);
        })
        .catchError((Object _) {});
  }

  void _loopWindow() {
    if (_c.value.position >=
        _start + const Duration(seconds: CommunityClipRules.maxSeconds)) {
      _c.seekTo(_start);
    }
  }

  @override
  void didUpdateWidget(TrimPreview old) {
    super.didUpdateWidget(old);
    if (old.startSeconds != widget.startSeconds && _ready) _c.seekTo(_start);
  }

  @override
  void dispose() {
    _c.removeListener(_loopWindow);
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => !_ready
      ? const Center(child: CircularProgressIndicator())
      : FittedBox(
          fit: BoxFit.contain,
          child: SizedBox(
            width: _c.value.size.width,
            height: _c.value.size.height,
            child: VideoPlayer(_c),
          ),
        );
}
