import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../../../core/providers.dart';
import '../../settings/application/settings_controller.dart';
import 'clip_cache.dart';
import 'clip_sync.dart';
import 'media_resolver.dart';

/// Where the clip manifest is published; null disables downloads (the default
/// build has none). Overridden in main().
final clipManifestUrlProvider = Provider<Uri?>((ref) => null);

/// The on-device clip store; null when downloads are disabled.
final clipCacheProvider = Provider<ClipCache?>((ref) => null);

/// Cache contents read at startup. Overridden in main().
final initialClipIndexProvider = Provider<ClipIndex>((ref) => ClipIndex.empty);

final httpClientProvider = Provider<http.Client>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return client;
});

class ClipState {
  const ClipState({required this.index, this.syncing = false, this.last});
  final ClipIndex index;
  final bool syncing;
  final SyncResult? last;
}

final clipStateProvider = NotifierProvider<ClipController, ClipState>(
  ClipController.new,
);

class ClipController extends Notifier<ClipState> {
  @override
  ClipState build() => ClipState(index: ref.read(initialClipIndexProvider));

  bool get available =>
      ref.read(clipManifestUrlProvider) != null &&
      ref.read(clipCacheProvider) != null;

  /// Checks the manifest if downloads are on and a check is due ([force]: now).
  /// Never throws; offline simply leaves the cache as it is.
  Future<SyncResult?> sync({bool force = false}) async {
    final url = ref.read(clipManifestUrlProvider);
    final cache = ref.read(clipCacheProvider);
    if (url == null || cache == null || state.syncing) return null;
    if (!force && !ref.read(settingsProvider).downloadClips) return null;
    state = ClipState(index: state.index, syncing: true, last: state.last);
    try {
      final (index, result) = await ClipSync(
        client: ref.read(httpClientProvider),
        cache: cache,
        library: ref.read(exerciseLibraryProvider),
        manifestUrl: url,
        clock: ref.read(clockProvider),
      ).run(state.index, force: force);
      state = ClipState(
        index: index,
        last: result.outcome == SyncOutcome.notDue ? state.last : result,
      );
      return result;
    } on Object {
      state = ClipState(
        index: state.index,
        last: const SyncResult(SyncOutcome.failed),
      );
      return const SyncResult(SyncOutcome.failed);
    }
  }

  /// Deletes every downloaded clip; bundled clips and placeholders take over.
  Future<void> clear() async {
    final cache = ref.read(clipCacheProvider);
    if (cache == null) return;
    await cache.clear();
    state = ClipState(index: ClipIndex(lastCheck: state.index.lastCheck));
  }
}

/// The clip to show for one exercise (downloaded, bundled or none).
final resolvedMediaProvider = Provider.family<ResolvedMedia, String>((
  ref,
  exerciseId,
) {
  final exercise = ref.watch(exerciseLibraryProvider).byId(exerciseId);
  if (exercise == null) return ResolvedMedia.none;
  final cached = ref.watch(
    clipStateProvider.select((s) => s.index.clips[exerciseId]),
  );
  return resolveMedia(
    exercise,
    cached: cached,
    cache: ref.watch(clipCacheProvider),
  );
});

/// Total size of downloaded clips, for Settings.
final clipCacheSizeProvider = FutureProvider<int>((ref) async {
  ref.watch(clipStateProvider.select((s) => s.index));
  return await ref.watch(clipCacheProvider)?.sizeBytes() ?? 0;
});

/// The manifest URL from build defines: CLIP_MANIFEST_URL if given, else the
/// public `exercise-clips` bucket of the configured Supabase project.
Uri? clipManifestUrlFromEnvironment({String? supabaseUrl}) {
  const explicit = String.fromEnvironment('CLIP_MANIFEST_URL');
  final raw = explicit.isNotEmpty
      ? explicit
      : (supabaseUrl == null || supabaseUrl.isEmpty
            ? null
            : '${supabaseUrl.replaceAll(RegExp(r'/+$'), '')}/storage/v1/object/public/exercise-clips/manifest.json');
  final uri = raw == null ? null : Uri.tryParse(raw);
  return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty
      ? uri
      : null;
}

/// Starts a background check without waiting for it.
void syncClipsInBackground(WidgetRef ref) =>
    unawaited(ref.read(clipStateProvider.notifier).sync());
