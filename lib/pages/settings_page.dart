import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../l10n.dart';
import '../models.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.controller});
  final AppController controller;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  AppController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    c.refreshStorage();
  }

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m)));
  }

  /// Radio list in a dialog; returns the chosen value.
  Future<T?> _choose<T>(String title, List<(T, String)> choices, T current) => showDialog<T>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: Text(title),
          children: [
            RadioGroup<T>(
              groupValue: current,
              onChanged: (v) => Navigator.pop(ctx, v),
              child: Column(children: [
                for (final (value, label) in choices)
                  RadioListTile<T>(value: value, title: Text(label)),
              ]),
            ),
          ],
        ),
      );

  Future<bool> _confirm(String title, String body) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t('cancel'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(t('delete'))),
          ],
        ),
      ) ??
      false;

  static List<(String, String)> get _qualityChoices => [
        ('ask', t('q_ask')),
        ('best', t('q_best')),
        ('1080', '1080p'),
        ('720', '720p'),
        ('480', '480p'),
        ('360', '360p'),
        ('mp3', t('q_mp3')),
        ('m4a', t('q_m4a')),
      ];

  String _labelOf<T>(List<(T, String)> list, T v) =>
      list.firstWhere((e) => e.$1 == v, orElse: () => list.first).$2;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(t('settings'))),
      body: ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          final s = c.settings;
          return ListView(children: [
            // ---------------------------------------------------- downloads
            _Section(t('sec_downloads')),
            ListTile(
              leading: const Icon(Icons.high_quality_outlined),
              title: Text(t('default_quality')),
              subtitle: Text(_labelOf(_qualityChoices, s.defaultQuality)),
              onTap: () async {
                final v = await _choose(t('default_quality'), _qualityChoices, s.defaultQuality);
                if (v != null) await c.updateSettings((s) => s.defaultQuality = v);
              },
            ),
            SwitchListTile(
              secondary: const Icon(Icons.wifi),
              title: Text(t('wifi_only')),
              subtitle: Text(t('wifi_only_sub')),
              value: s.wifiOnly,
              onChanged: (v) => c.updateSettings((s) => s.wifiOnly = v, reschedule: true),
            ),
            ListTile(
              leading: const Icon(Icons.layers_outlined),
              title: Text(t('parallel')),
              trailing: SegmentedButton<int>(
                style: const ButtonStyle(visualDensity: VisualDensity.compact),
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: 1, label: Text('1')),
                  ButtonSegment(value: 2, label: Text('2')),
                  ButtonSegment(value: 3, label: Text('3')),
                ],
                selected: {s.parallel},
                onSelectionChanged: (v) => c.updateSettings((s) => s.parallel = v.first, reschedule: true),
              ),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.album_outlined),
              title: Text(t('audio_tags')),
              subtitle: Text(t('audio_tags_sub')),
              value: s.audioTags,
              onChanged: (v) => c.updateSettings((s) => s.audioTags = v),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.content_paste_search),
              title: Text(t('detect_clipboard')),
              subtitle: Text(t('detect_clipboard_sub')),
              value: s.detectClipboard,
              onChanged: (v) => c.updateSettings((s) => s.detectClipboard = v),
            ),
            const Divider(),

            // ---------------------------------------------------- save location
            _Section(t('sec_save_location')),
            _folderTile(audio: false),
            _folderTile(audio: true),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(t('folder_hint'), style: const TextStyle(fontSize: 13)),
            ),
            const Divider(),

            // ---------------------------------------------------- storage
            _Section(t('sec_storage')),
            _storageCard(),
            ListTile(
              leading: const Icon(Icons.music_off_outlined),
              title: Text(t('delete_all_audio')),
              subtitle: Text(formatBytes(c.audioBytes)),
              enabled: c.audioBytes > 0 || c.library.any((e) => e.isAudio),
              onTap: () async {
                if (!await _confirm(t('delete_all_audio'), t('delete_all_audio_q'))) return;
                final n = await c.deleteAllAudio();
                _snack(t('n_deleted').replaceFirst('{n}', '$n'));
              },
            ),
            ListTile(
              leading: const Icon(Icons.auto_delete_outlined),
              title: Text(t('delete_old')),
              subtitle: Text(t('delete_old_sub')),
              onTap: () async {
                if (!await _confirm(t('delete_old'), t('delete_old_q'))) return;
                final n = await c.deleteOlderThan(30);
                _snack(t('n_deleted').replaceFirst('{n}', '$n'));
              },
            ),
            ListTile(
              leading: const Icon(Icons.manage_search),
              title: Text(t('find_existing')),
              subtitle: Text(t('find_existing_sub')),
              onTap: () async {
                try {
                  final n = await c.findExisting();
                  _snack(t('n_found').replaceFirst('{n}', '$n'));
                } catch (e) {
                  _snack('$e');
                }
              },
            ),
            const Divider(),

            // ---------------------------------------------------- appearance
            _Section(t('sec_appearance')),
            ListTile(
              leading: const Icon(Icons.brightness_6_outlined),
              title: Text(t('theme')),
              trailing: SegmentedButton<String>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(value: 'system', icon: const Icon(Icons.brightness_auto), tooltip: t('theme_system')),
                  ButtonSegment(value: 'light', icon: const Icon(Icons.light_mode), tooltip: t('theme_light')),
                  ButtonSegment(value: 'dark', icon: const Icon(Icons.dark_mode), tooltip: t('theme_dark')),
                ],
                selected: {s.themeMode},
                onSelectionChanged: (v) => c.updateSettings((s) => s.themeMode = v.first),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.translate),
              title: Text(t('language')),
              trailing: SegmentedButton<String>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: 'en', label: Text('English')),
                  ButtonSegment(value: 'ar', label: Text('العربية')),
                ],
                selected: {s.language},
                onSelectionChanged: (v) => c.updateSettings((s) => s.language = v.first),
              ),
            ),
            const Divider(),

            // ---------------------------------------------------- engine
            _Section(t('sec_engine')),
            SwitchListTile(
              secondary: const Icon(Icons.autorenew),
              title: Text(t('auto_update')),
              subtitle: Text(t('auto_update_sub')),
              value: s.autoUpdate,
              onChanged: (v) => c.updateSettings((s) => s.autoUpdate = v),
            ),
            ListTile(
              leading: c.updating
                  ? const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 2.5))
                  : const Icon(Icons.system_update_alt),
              title: Text(t('update_now')),
              subtitle: Text('${t('version')}: ${c.ytDlpVersion ?? '…'}'),
              enabled: !c.updating,
              onTap: () async => _snack(await c.updateYtDlp()),
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: Text(t('about')),
              subtitle: Text('Vidora ${c.appVersion ?? ''}'),
            ),
            const SizedBox(height: 24),
          ]);
        },
      ),
    );
  }

  Widget _folderTile({required bool audio}) {
    final s = c.settings;
    final custom = audio ? s.audioFolder : s.videoFolder;
    final label = audio ? s.audioLabel : s.videoLabel;
    return ListTile(
      leading: Icon(audio ? Icons.music_note : Icons.movie),
      title: Text(audio ? t('audio_folder') : t('video_folder')),
      subtitle: Text(custom == null ? '$label (${t('default_word')})' : label),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (custom != null)
          IconButton(
            tooltip: t('back_to_default'),
            icon: const Icon(Icons.restart_alt),
            onPressed: () => c.resetFolder(audio: audio),
          ),
        const Icon(Icons.chevron_right),
      ]),
      onTap: () async {
        final err = await c.pickFolder(audio: audio);
        if (err != null) _snack(err);
      },
    );
  }

  Widget _storageCard() {
    final scheme = Theme.of(context).colorScheme;
    final st = c.storage;
    final total = st?.$2 ?? 0;
    final free = st?.$1 ?? 0;
    final used = total - free;
    double frac(int b) => total <= 0 ? 0 : (b / total).clamp(0.0, 1.0);
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${t('app_downloads')}: ${formatBytes(c.libraryBytes)}',
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          Text('${t('videos_filter')} ${formatBytes(c.videoBytes)} · ${t('audio_filter')} ${formatBytes(c.audioBytes)}',
              style: TextStyle(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 12),
          if (st != null) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: SizedBox(
                height: 10,
                child: Stack(children: [
                  Positioned.fill(child: ColoredBox(color: scheme.surfaceContainerHighest)),
                  // used by everything on the phone
                  FractionallySizedBox(
                    alignment: AlignmentDirectional.centerStart,
                    widthFactor: frac(used),
                    heightFactor: 1,
                    child: ColoredBox(color: scheme.outline),
                  ),
                  // this app's downloads (always at least a sliver so it's visible)
                  FractionallySizedBox(
                    alignment: AlignmentDirectional.centerStart,
                    widthFactor: c.libraryBytes == 0 ? 0 : frac(c.libraryBytes).clamp(0.01, 1.0),
                    heightFactor: 1,
                    child: ColoredBox(color: scheme.primary),
                  ),
                ]),
              ),
            ),
            const SizedBox(height: 8),
            Text('${t('phone_free')}: ${formatBytes(free)} / ${formatBytes(total)}',
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13)),
          ],
        ]),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Text(text,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(color: Theme.of(context).colorScheme.primary)),
      );
}
