import 'package:flutter/material.dart';

import '../l10n.dart';
import '../models.dart';

/// The "Video / Audio only" quality list, used by the main screen and the share popup.
/// [preferred] (from the Default quality setting) is highlighted and listed first.
class OptionsList extends StatelessWidget {
  const OptionsList({super.key, required this.options, required this.onPick, this.preferred});
  final List<QualityOption> options;
  final QualityOption? preferred;
  final void Function(QualityOption) onPick;

  @override
  Widget build(BuildContext context) {
    final video = options.where((o) => !o.isAudio).toList();
    final audio = options.where((o) => o.isAudio).toList();
    final scheme = Theme.of(context).colorScheme;

    Widget tile(QualityOption o) {
      final isPref = identical(o, preferred);
      return Card(
        margin: const EdgeInsets.only(bottom: 8),
        color: isPref ? scheme.primaryContainer : null,
        child: ListTile(
          leading: Icon(o.isAudio ? Icons.music_note : Icons.movie),
          title: Row(children: [
            Text(o.labelKey != null ? t(o.labelKey!) : o.label,
                style: const TextStyle(fontWeight: FontWeight.w600)),
            if (isPref) ...[
              const SizedBox(width: 8),
              Icon(Icons.star, size: 16, color: scheme.primary),
              const SizedBox(width: 2),
              Text(t('your_default'), style: TextStyle(fontSize: 12, color: scheme.primary)),
            ],
          ]),
          subtitle: !o.h264 ? Text(t('vp9_warning')) : null,
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            if (o.sizeBytes != null)
              Text('~${formatBytes(o.sizeBytes!)}${o.sizePlus ? '+' : ''}', style: TextStyle(color: scheme.onSurfaceVariant)),
            const SizedBox(width: 8),
            Icon(Icons.download, color: scheme.primary),
          ]),
          onTap: () => onPick(o),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (video.isNotEmpty) ...[
          QualityHeader(t('video')),
          ...video.map(tile),
        ],
        if (audio.isNotEmpty) ...[
          QualityHeader(t('audio_only')),
          ...audio.map(tile),
        ],
      ],
    );
  }
}

class QualityHeader extends StatelessWidget {
  const QualityHeader(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
        child: Text(text, style: Theme.of(context).textTheme.titleSmall),
      );
}

/// "Download N selected" → quality choices in a bottom sheet (for playlists).
class PlaylistDownloadButton extends StatelessWidget {
  const PlaylistDownloadButton({
    super.key,
    required this.count,
    required this.options,
    required this.onPick,
    required this.refresh,
  });
  final int count;

  /// Called again whenever [refresh] fires, so totals fill in while the sheet is open.
  final List<QualityOption> Function() options;
  final Listenable refresh;
  final void Function(QualityOption) onPick;

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
      icon: const Icon(Icons.download),
      label: Text(t('download_n_selected').replaceFirst('{n}', '$count')),
      onPressed: count == 0
          ? null
          : () async {
              final picked = await showModalBottomSheet<QualityOption>(
                context: context,
                showDragHandle: true,
                isScrollControlled: true,
                builder: (ctx) => SafeArea(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    child: ListenableBuilder(
                      listenable: refresh,
                      builder: (_, _) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        Text(t('sizes_for_selected').replaceFirst('{n}', '$count'),
                            style: TextStyle(color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
                        OptionsList(options: options(), onPick: (o) => Navigator.pop(ctx, o)),
                      ]),
                    ),
                  ),
                ),
              );
              if (picked != null) onPick(picked);
            },
    );
  }
}

/// Ticks for the videos of a playlist / channel.
class PlaylistPicker extends StatelessWidget {
  const PlaylistPicker({
    super.key,
    required this.entries,
    required this.selected,
    required this.onToggle,
    required this.onSelectAll,
    this.detail,
    this.loading,
  });

  /// Extra text under a row (duration · size range) and whether it is still being measured.
  final String? Function(int)? detail;
  final bool Function(int)? loading;
  final List<PlaylistEntry> entries;
  final Set<int> selected;
  final void Function(int) onToggle;
  final void Function(bool) onSelectAll;

  @override
  Widget build(BuildContext context) {
    final all = selected.length == entries.length;
    final scheme = Theme.of(context).colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(children: [
        CheckboxListTile(
          value: all ? true : (selected.isEmpty ? false : null),
          tristate: true,
          onChanged: (_) => onSelectAll(!all),
          title: Text(t('n_of_m_selected')
              .replaceFirst('{n}', '${selected.length}')
              .replaceFirst('{m}', '${entries.length}')),
          controlAffinity: ListTileControlAffinity.leading,
        ),
        const Divider(height: 1),
        // Rows are part of the page's own scroll (no nested scroll area to get stuck in).
        for (var i = 0; i < entries.length; i++)
          CheckboxListTile(
            dense: true,
            value: selected.contains(i),
            onChanged: (_) => onToggle(i),
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(entries[i].title,
                maxLines: 2, overflow: TextOverflow.ellipsis, textDirection: dirOf(entries[i].title)),
            subtitle: () {
              final text = detail?.call(i) ??
                  (entries[i].durationSeconds == null ? null : formatDuration(entries[i].durationSeconds!));
              final busy = loading?.call(i) ?? false;
              if (text == null && !busy) return null;
              return Row(children: [
                if (text != null) Text(text, style: TextStyle(color: scheme.onSurfaceVariant)),
                if (busy) ...[
                  if (text != null) const SizedBox(width: 6),
                  const SizedBox.square(dimension: 10, child: CircularProgressIndicator(strokeWidth: 1.5)),
                ],
              ]);
            }(),
          ),
      ]),
    );
  }
}
