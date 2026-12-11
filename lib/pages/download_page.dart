import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_controller.dart';
import '../l10n.dart';
import '../models.dart';
import '../native_bridge.dart';
import '../widgets/options_list.dart';
import '../widgets/photo_chooser.dart';

class DownloadPage extends StatelessWidget {
  const DownloadPage({
    super.key,
    required this.controller,
    required this.linkController,
    required this.onMessage,
    required this.onQueued,
  });

  final AppController controller;
  final TextEditingController linkController;
  final void Function(String) onMessage;

  /// Called after a download was added: the shell switches to My downloads.
  final VoidCallback onQueued;

  AppController get c => controller;

  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim();
    if (text == null || text.isEmpty) {
      onMessage(t('clipboard_empty'));
      return;
    }
    final url = NativeBridge.extractUrl(text) ?? text;
    linkController.text = url;
    await c.markClipboardSeen(url);
    await _fetch();
  }

  Future<void> _fetch() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final err = await c.fetch(linkController.text);
    if (err != null) onMessage(err);
  }

  Future<void> _download(QualityOption option) async {
    if (c.info?.isPlaylist == true) {
      final n = await c.downloadPlaylist(option);
      if (n == 0) {
        onMessage(t('nothing_selected'));
        return;
      }
      onMessage(t('n_added').replaceFirst('{n}', '$n'));
    } else {
      final err = await c.download(option);
      if (err != null) {
        onMessage(err);
        return;
      }
      onMessage('${t('added_to_downloads')}: ${c.optionLabel(option)}');
    }
    linkController.clear();
    onQueued();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final info = c.info;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        TextField(
          controller: linkController,
          enabled: !c.busy,
          keyboardType: TextInputType.url,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => _fetch(),
          decoration: InputDecoration(
            labelText: t('video_link'),
            hintText: t('link_hint'),
            border: const OutlineInputBorder(),
            prefixIcon: const Icon(Icons.link),
            suffixIcon: IconButton(
              tooltip: t('paste'),
              icon: const Icon(Icons.content_paste),
              onPressed: c.busy ? null : _paste,
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (c.phase == Phase.idle)
          FilledButton.icon(
            onPressed: _fetch,
            icon: const Icon(Icons.search),
            label: Text(t('get_video')),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          ),
        if (c.phase == Phase.fetching)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: Column(children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 12),
              Text(c.detail),
            ]),
          ),
        // Don't make the user wait for the lookup: these work straight away.
        if (c.canQuickDownload) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Text(_t('download_now'), style: Theme.of(context).textTheme.titleSmall),
          ),
          OptionsList(
            options: quickOptions(),
            preferred: quickPreferred(c.settings.defaultQuality),
            onPick: (o) async {
              final err = await c.downloadQuick(o);
              if (err != null) {
                onMessage(err);
              } else {
                onQueued();
              }
            },
          ),
        ],
        if (info != null && c.phase == Phase.choosing) ...[
          _InfoCard(info: info, onClose: c.clear),
          const SizedBox(height: 12),
          if (info.photos.isNotEmpty)
            PhotoChooser(
              photos: info.photos,
              selected: c.selected,
              onToggle: c.togglePhoto,
              onDownload: () async {
                final err = await c.downloadPhotos();
                if (err != null) {
                  onMessage(err);
                } else {
                  onQueued();
                }
              },
            )
          else if (info.isPlaylist) ...[
            PlaylistDownloadButton(
              count: c.selected.length,
              options: c.playlistOptionsWithSizes,
              refresh: c,
              onPick: _download,
            ),
            const SizedBox(height: 12),
            PlaylistPicker(
              entries: info.entries,
              selected: c.selected,
              onToggle: c.toggleEntry,
              onSelectAll: c.selectAll,
              detail: (i) => entryDetail(c, info.entries[i]),
              loading: (i) => c.isResolving(info.entries[i]),
            ),
          ] else ...[
            if (c.loadingMore) _LoadingMoreRow(hasSome: info.options.isNotEmpty),
            if (info.canTrim) _TrimCard(controller: c, duration: info.durationSeconds!),
            if (info.subtitles.isNotEmpty) _SubtitleCard(controller: c, tracks: info.subtitles),
            OptionsList(
              options: c.shownOptions,
              preferred: preferredOption(c.shownOptions, c.settings.defaultQuality),
              onPick: (o) => _download(info.options.firstWhere((x) => x.label == o.label && x.kind == o.kind, orElse: () => o)),
            ),
          ],
        ],
        if (c.phase == Phase.idle && info == null)
          Padding(
            padding: const EdgeInsets.only(top: 40),
            child: Column(children: [
              Icon(Icons.ondemand_video, size: 56, color: scheme.outline),
              const SizedBox(height: 12),
              Text(t('empty_hint'), textAlign: TextAlign.center, style: TextStyle(color: scheme.onSurfaceVariant)),
            ]),
          ),
      ],
    );
  }
}

class _InfoCard extends StatelessWidget {
  const _InfoCard({required this.info, this.onClose});
  final MediaInfo info;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (info.thumbnail != null)
            AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(fit: StackFit.expand, children: [
                Image.network(info.thumbnail!, fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => Container(color: scheme.surfaceContainerHighest)),
                if (info.durationSeconds != null)
                  PositionedDirectional(
                    end: 8,
                    bottom: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(4)),
                      child: Text(formatDuration(info.durationSeconds!),
                          style: const TextStyle(color: Colors.white, fontSize: 12)),
                    ),
                  ),
              ]),
            ),
          ListTile(
            title: Text(info.title,
                maxLines: 2, overflow: TextOverflow.ellipsis, textDirection: dirOf(info.title), style: text.titleMedium),
            subtitle: Text([
              if (info.uploader != null) info.uploader!,
              if (info.site != null) info.site!,
              if (info.isPlaylist) '${info.entries.length} ${t('videos')}',
              if (info.direct) t('direct_file'),
              if (info.viaBrowser) t('found_via_browser'),
            ].join(' · ')),
            trailing: onClose == null
                ? null
                : IconButton(icon: const Icon(Icons.close), tooltip: t('clear'), onPressed: onClose),
          ),
        ],
      ),
    );
  }
}

/// Shown while YouTube's full quality list is still coming.
class _LoadingMoreRow extends StatelessWidget {
  const _LoadingMoreRow({required this.hasSome});
  final bool hasSome;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
      child: Row(children: [
        const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)),
        const SizedBox(width: 10),
        Expanded(
          child: Text(hasSome ? t('loading_more_qualities') : t('getting_qualities'),
              style: TextStyle(color: scheme.onSurfaceVariant)),
        ),
      ]),
    );
  }
}

/// Playlist row text: "0:58 · 2.1–9.8 MB" once the video's details are in.
String? entryDetail(AppController c, PlaylistEntry e) {
  final range = c.entrySizeRange(e);
  final d = c.entryDuration(e);
  final parts = [
    if (d != null) formatDuration(d),
    if (range != null) '~${formatBytes(range.$1)}–${formatBytes(range.$2)}',
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// Subtitles for this download: only shown when the video has some.
/// [t] is shadowed by track variables below.
String _t(String key) => t(key);

class _SubtitleCard extends StatelessWidget {
  const _SubtitleCard({required this.controller, required this.tracks});
  final AppController controller;
  final List<SubtitleTrack> tracks;

  @override
  Widget build(BuildContext context) {
    final current = controller.subtitle;
    final on = current != null && tracks.contains(current);
    String label(SubtitleTrack t) => t.auto ? '${t.name} (${_t('auto_generated')})' : t.name;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Column(children: [
        SwitchListTile(
          secondary: const Icon(Icons.subtitles_outlined),
          title: Text(_t('subtitles')),
          subtitle: Text(on
              ? label(current)
              : _t('n_languages_available').replaceFirst('{n}', '${tracks.length}')),
          value: on,
          onChanged: (v) => controller.setSubtitle(v ? controller.defaultSubtitle(tracks) : null),
        ),
        if (on && tracks.length > 1)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 12),
            child: DropdownButtonFormField<SubtitleTrack>(
              initialValue: current,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: _t('subtitle_lang'),
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              items: [
                for (final tr in tracks)
                  DropdownMenuItem(value: tr, child: Text(label(tr), overflow: TextOverflow.ellipsis)),
              ],
              onChanged: controller.setSubtitle,
            ),
          ),
      ]),
    );
  }
}

/// Dialog to type a time like 1:23 (min:sec) or 1:02:03.
Future<int?> _askTime(BuildContext context, String title, int current) {
  final field = TextEditingController(text: formatDuration(current).replaceAll(RegExp('[\u2066\u2069]'), ''));
  field.selection = TextSelection(baseOffset: 0, extentOffset: field.text.length);
  String? error;
  return showDialog<int>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        void submit() {
          final v = parseTime(field.text);
          if (v == null) {
            setState(() => error = _t('time_invalid'));
          } else {
            Navigator.pop(ctx, v);
          }
        }

        return AlertDialog(
          title: Text(title),
          content: TextField(
            controller: field,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textDirection: TextDirection.ltr,
            decoration: InputDecoration(hintText: '1:23', helperText: _t('time_hint'), errorText: error),
            onSubmitted: (_) => submit(),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(_t('cancel'))),
            FilledButton(onPressed: submit, child: Text(_t('ok'))),
          ],
        );
      },
    ),
  );
}

/// "Start  −10 −1  0:20  +1 +10" row for exact trim times.
class _TimeStepper extends StatelessWidget {
  const _TimeStepper({required this.label, required this.value, required this.onChanged});
  final String label;
  final int value;
  final void Function(int) onChanged;

  @override
  Widget build(BuildContext context) {
    Widget step(int by) => SizedBox(
          width: 52,
          child: TextButton(
            style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
            onPressed: () => onChanged(value + by),
            child: Text(ltr(by > 0 ? '+$by' : '$by')),
          ),
        );
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(20, 0, 12, 0),
      child: Row(children: [
        Expanded(child: Text(label)),
        step(-10),
        step(-1),
        // Tap the time to type it exactly.
        SizedBox(
          width: 72,
          child: OutlinedButton(
            style: OutlinedButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
            onPressed: () async {
              final v = await _askTime(context, label, value);
              if (v != null) onChanged(v);
            },
            child: Text(formatDuration(value), style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
        ),
        step(1),
        step(10),
      ]),
    );
  }
}

/// "Download only part" switch with a start–end slider.
class _TrimCard extends StatelessWidget {
  const _TrimCard({required this.controller, required this.duration});
  final AppController controller;
  final int duration;

  @override
  Widget build(BuildContext context) {
    final trim = controller.trim;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Column(children: [
        SwitchListTile(
          secondary: const Icon(Icons.content_cut),
          title: Text(t('trim')),
          subtitle: Text(trim == null ? t('trim_off') : '${trim.label}  (${formatDuration(trim.end - trim.start)})'),
          value: trim != null,
          onChanged: (on) => controller.setTrim(on ? TrimRange(0, duration) : null),
        ),
        if (trim != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: RangeSlider(
              min: 0,
              max: duration.toDouble(),
              divisions: duration > 1 ? duration : null,
              values: RangeValues(trim.start.toDouble(), trim.end.toDouble()),
              labels: RangeLabels(formatDuration(trim.start), formatDuration(trim.end)),
              onChanged: (v) {
                final s = v.start.round(), e = v.end.round();
                if (e - s >= 1) controller.setTrim(TrimRange(s, e));
              },
            ),
          ),
        if (trim != null) ...[
          // Exact times: the slider is too coarse on long videos.
          _TimeStepper(
            label: _t('trim_start'),
            value: trim.start,
            onChanged: (v) => controller.setTrim(TrimRange(v.clamp(0, trim.end - 1), trim.end)),
          ),
          _TimeStepper(
            label: _t('trim_end'),
            value: trim.end,
            onChanged: (v) => controller.setTrim(TrimRange(trim.start, v.clamp(trim.start + 1, duration))),
          ),
          const SizedBox(height: 8),
        ],
      ]),
    );
  }
}
