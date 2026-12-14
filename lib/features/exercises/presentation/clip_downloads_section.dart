import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/units.dart';
import '../../../l10n/app_l10n.dart';
import '../../settings/application/settings_controller.dart';
import '../media/clip_sync.dart';
import '../media/media_providers.dart';

/// Settings rows for downloading new exercise clips. Hidden in builds without a
/// clip server.
class ClipDownloadsSection extends ConsumerWidget {
  const ClipDownloadsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(clipManifestUrlProvider) == null ||
        ref.watch(clipCacheProvider) == null) {
      return const SizedBox.shrink();
    }
    final l = AppL10n.of(context);
    final enabled = ref.watch(settingsProvider.select((s) => s.downloadClips));
    final state = ref.watch(clipStateProvider);
    final size = ref.watch(clipCacheSizeProvider).value ?? 0;
    final count = state.index.clips.length;
    final last = state.index.lastCheck;
    final status = switch (state.last?.outcome) {
      _ when state.syncing => l.clipsChecking,
      SyncOutcome.failed => l.clipsCheckFailed,
      SyncOutcome.updated => l.clipsUpdated(state.last!.downloaded),
      _ when last != null => l.clipsLastChecked(
        westernDigits(
          MaterialLocalizations.of(context).formatMediumDate(last.toLocal()),
        ),
      ),
      _ => l.clipsNeverChecked,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
          child: Text(
            l.clipsTitle,
            style: const TextStyle(
              color: AppColors.secondary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        SwitchListTile(
          key: const Key('clips-download-switch'),
          title: Text(l.clipsDownload),
          subtitle: Text(l.clipsDownloadHint),
          value: enabled,
          onChanged: (v) => ref
              .read(settingsProvider.notifier)
              .change((s) => s.copyWith(downloadClips: v)),
        ),
        ListTile(
          key: const Key('clips-check-now'),
          leading: state.syncing
              ? const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                )
              : const Icon(Icons.sync),
          title: Text(l.clipsCheckNow),
          subtitle: Text(status),
          enabled: !state.syncing,
          onTap: () => ref.read(clipStateProvider.notifier).sync(force: true),
        ),
        ListTile(
          key: const Key('clips-stored'),
          leading: const Icon(Icons.sd_storage_outlined),
          title: Text(l.clipsStored(count)),
          subtitle: Text(
            l.clipsStoredSize((size / (1024 * 1024)).toStringAsFixed(1)),
          ),
          trailing: count == 0
              ? null
              : IconButton(
                  key: const Key('clips-delete'),
                  tooltip: l.clipsDelete,
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () async {
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (context) => AlertDialog(
                        title: Text(l.clipsDelete),
                        content: Text(l.clipsDeleteBody),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(context, false),
                            child: Text(l.cancel),
                          ),
                          TextButton(
                            key: const Key('clips-delete-confirm'),
                            onPressed: () => Navigator.pop(context, true),
                            child: Text(l.delete),
                          ),
                        ],
                      ),
                    );
                    if (ok == true) {
                      await ref.read(clipStateProvider.notifier).clear();
                    }
                  },
                ),
        ),
      ],
    );
  }
}
