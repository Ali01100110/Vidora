import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../app_controller.dart';
import '../l10n.dart';
import '../models.dart';
import '../native_bridge.dart';
import '../video_downloader.dart' show DownloadException;
import '../widgets/selection_bar.dart';

enum _Filter { all, photos, videos }

/// WhatsApp status saver: shows the statuses WhatsApp keeps for 24 hours
/// (the ones you've watched) and copies the chosen ones into the Gallery.
class StatusPage extends StatefulWidget {
  const StatusPage({super.key, required this.controller, required this.active, required this.onMessage});

  final AppController controller;

  /// True while this tab is on screen: the list refreshes each time it is opened.
  final bool active;
  final void Function(String) onMessage;

  @override
  State<StatusPage> createState() => _StatusPageState();
}

class _StatusPageState extends State<StatusPage> {
  final _bridge = NativeBridge.instance;
  late final AppLifecycleListener _lifecycle;

  List<StatusSource> _sources = const [];
  List<StatusFile> _files = const [];
  bool _loading = true;
  _Filter _filter = _Filter.all;
  final _selected = <String>{};
  final _scroll = ScrollController();

  AppController get c => widget.controller;
  bool get _granted => _sources.any((s) => s.granted);
  Set<String> get _saved => c.settings.savedStatuses.toSet();

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        if (widget.active) _load();
      },
    );
    if (widget.active) _load();
  }

  @override
  void didUpdateWidget(StatusPage old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) _load();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final sources = await _bridge.statusSources();
      final files = sources.any((s) => s.granted) ? await _bridge.statusList() : const <StatusFile>[];
      if (!mounted) return;
      setState(() {
        _sources = sources;
        _files = files;
        _loading = false;
        _selected.removeWhere((u) => !files.any((f) => f.uri == u));
      });
    } catch (e) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _grant(StatusSource s) async {
    final res = await _bridge.grantStatusFolder(s.key);
    if (res == 'wrong_folder') widget.onMessage(t('status_wrong_folder'));
    await _load();
  }

  List<StatusFile> get _shown => switch (_filter) {
    _Filter.all => _files,
    _Filter.photos => _files.where((f) => !f.isVideo).toList(),
    _Filter.videos => _files.where((f) => f.isVideo).toList(),
  };

  Future<void> _save(List<StatusFile> files) async {
    var n = 0;
    for (final f in files) {
      try {
        await _bridge.saveStatus(f);
        n++;
      } on DownloadException catch (e) {
        widget.onMessage(e.message);
      }
    }
    if (n > 0) {
      final names = {...c.settings.savedStatuses, ...files.map((f) => f.name)}.toList();
      // Keep the list small: statuses are gone after a day anyway.
      await c.updateSettings((s) => s.savedStatuses = names.skip((names.length - 300).clamp(0, names.length)).toList());
      widget.onMessage(n == 1 ? t('saved_to_gallery') : t('saved_n').replaceFirst('{n}', '$n'));
    }
    if (mounted) setState(_selected.clear);
  }

  void _open(StatusFile f) {
    final list = _shown;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _StatusViewer(
          files: list,
          start: list.indexOf(f),
          isSaved: (f) => _saved.contains(f.name),
          onSave: (f) => _save([f]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (!_granted) return _intro(scheme);

    final shown = _shown;
    final missing = _sources.where((s) => s.installed && !s.granted).toList();
    return PopScope(
      canPop: _selected.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(_selected.clear);
      },
      child: Column(
        children: [
          if (_selected.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 4, 0),
              child: Row(
                children: [
                  for (final (f, key) in [
                    (_Filter.all, 'all'),
                    (_Filter.photos, 'photos_filter'),
                    (_Filter.videos, 'videos_filter'),
                  ])
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 6),
                      child: ChoiceChip(
                        label: Text(t(key)),
                        selected: _filter == f,
                        onSelected: (_) {
                      setState(() => _filter = f);
                      if (_scroll.hasClients) _scroll.jumpTo(0);
                    },
                      ),
                    ),
                  const Spacer(),
                  if (missing.isNotEmpty)
                    PopupMenuButton<StatusSource>(
                      icon: const Icon(Icons.add_circle_outline),
                      onSelected: _grant,
                      itemBuilder: (_) => [
                        for (final s in missing)
                          PopupMenuItem(value: s, child: Text(t('status_allow').replaceFirst('{app}', s.label))),
                      ],
                    ),
                  IconButton(tooltip: t('refresh'), icon: const Icon(Icons.refresh), onPressed: _load),
                ],
              ),
            )
          else
            SelectionBar(
              count: _selected.length,
              onClose: () => setState(_selected.clear),
              onSelectAll: () => setState(() => _selected.addAll(shown.map((f) => f.uri))),
              actions: [
                FilledButton.icon(
                  onPressed: () => _save(shown.where((f) => _selected.contains(f.uri)).toList()),
                  icon: const Icon(Icons.download),
                  label: Text(t('save_n').replaceFirst('{n}', '${_selected.length}')),
                ),
              ],
            ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _load,
              child: shown.isEmpty
                  ? ListView(
                      children: [
                        const SizedBox(height: 120),
                        Icon(Icons.hourglass_empty, size: 56, color: scheme.outline),
                        const SizedBox(height: 12),
                        Text(
                          t('status_empty'),
                          textAlign: TextAlign.center,
                          style: TextStyle(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    )
                  : GridView.builder(
                    controller: _scroll,
                      padding: const EdgeInsets.all(8),
                      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 3,
                        mainAxisSpacing: 6,
                        crossAxisSpacing: 6,
                        childAspectRatio: 0.62,
                      ),
                      itemCount: shown.length,
                      itemBuilder: (context, i) {
                        final f = shown[i];
                        final selecting = _selected.isNotEmpty;
                        return _StatusTile(
                          file: f,
                          saved: _saved.contains(f.name),
                          selected: _selected.contains(f.uri),
                          selecting: selecting,
                          onTap: () => selecting ? setState(() => _toggle(f)) : _open(f),
                          onLongPress: () => setState(() => _toggle(f)),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }

  void _toggle(StatusFile f) => _selected.contains(f.uri) ? _selected.remove(f.uri) : _selected.add(f.uri);

  Widget _intro(ColorScheme scheme) {
    final installed = _sources.where((s) => s.installed).toList();
    Widget step(int n, String text) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 13,
            backgroundColor: scheme.primaryContainer,
            child: Text('$n', style: TextStyle(fontSize: 13, color: scheme.onPrimaryContainer)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(padding: const EdgeInsets.only(top: 3), child: Text(text)),
          ),
        ],
      ),
    );
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const SizedBox(height: 12),
        Center(
          child: Container(
            width: 88,
            height: 88,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: const LinearGradient(colors: [Color(0xFF25D366), Color(0xFF128C7E)]),
              boxShadow: [BoxShadow(color: const Color(0xFF25D366).withValues(alpha: 0.35), blurRadius: 24)],
            ),
            child: const Icon(Icons.donut_large, size: 44, color: Colors.white),
          ),
        ),
        const SizedBox(height: 20),
        Text(t('status_title'), textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 8),
        Text(
          t('status_intro'),
          textAlign: TextAlign.center,
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 24),
        if (installed.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(t('status_no_whatsapp'), textAlign: TextAlign.center),
            ),
          )
        else ...[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(children: [step(1, t('status_step1')), step(2, t('status_step2'))]),
            ),
          ),
          const SizedBox(height: 16),
          for (final s in installed)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: FilledButton.icon(
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                onPressed: () => _grant(s),
                icon: const Icon(Icons.folder_open),
                label: Text(t('status_allow').replaceFirst('{app}', s.label)),
              ),
            ),
        ],
        const SizedBox(height: 8),
        Text(
          t('status_note'),
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

/// Thumbnails are made once per file (on the phone, from the status itself).
final _thumbCache = <String, Future<(Uint8List, int)?>>{};

Future<(Uint8List, int)?> _thumbOf(StatusFile f) =>
    _thumbCache.putIfAbsent(f.uri, () => NativeBridge.instance.statusThumb(f));

class _StatusTile extends StatelessWidget {
  const _StatusTile({
    required this.file,
    required this.saved,
    required this.selected,
    required this.selecting,
    required this.onTap,
    required this.onLongPress,
  });
  final StatusFile file;
  final bool saved;
  final bool selected;
  final bool selecting;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: scheme.surfaceContainerHighest),
            FutureBuilder(
              future: _thumbOf(file),
              builder: (context, snap) {
                final data = snap.data;
                if (data == null) {
                  return Icon(file.isVideo ? Icons.movie : Icons.image, color: scheme.outline);
                }
                return Image.memory(data.$1, fit: BoxFit.cover, gaplessPlayback: true);
              },
            ),
            if (file.isVideo)
              PositionedDirectional(
                start: 6,
                bottom: 6,
                child: FutureBuilder(
                  future: _thumbOf(file),
                  builder: (context, snap) => _Pill(
                    icon: Icons.play_arrow,
                    text: (snap.data?.$2 ?? 0) > 0 ? formatDuration((snap.data!.$2 / 1000).round()) : null,
                  ),
                ),
              ),
            if (saved && !selecting) const PositionedDirectional(top: 6, end: 6, child: _Pill(icon: Icons.check)),
            if (selecting)
              AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                decoration: BoxDecoration(
                  color: selected ? scheme.primary.withValues(alpha: 0.25) : Colors.transparent,
                  border: selected ? Border.all(color: scheme.primary, width: 3) : null,
                  borderRadius: BorderRadius.circular(12),
                ),
                alignment: AlignmentDirectional.topEnd,
                padding: const EdgeInsets.all(6),
                child: Icon(
                  selected ? Icons.check_circle : Icons.radio_button_unchecked,
                  color: selected ? scheme.primary : Colors.white,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.icon, this.text});
  final IconData icon;
  final String? text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: text == null ? 3 : 6, vertical: 2),
      decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(10)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: Colors.white),
          if (text != null) ...[
            const SizedBox(width: 2),
            Text(text!, style: const TextStyle(color: Colors.white, fontSize: 11)),
          ],
        ],
      ),
    );
  }
}

/// Full-screen status viewer: swipe between statuses, save or share each one.
class _StatusViewer extends StatefulWidget {
  const _StatusViewer({required this.files, required this.start, required this.isSaved, required this.onSave});
  final List<StatusFile> files;
  final int start;
  final bool Function(StatusFile) isSaved;
  final Future<void> Function(StatusFile) onSave;

  @override
  State<_StatusViewer> createState() => _StatusViewerState();
}

class _StatusViewerState extends State<_StatusViewer> {
  late final PageController _pages = PageController(initialPage: widget.start);
  late int _index = widget.start;
  bool _saving = false;

  StatusFile get _current => widget.files[_index];

  Future<void> _save() async {
    setState(() => _saving = true);
    await widget.onSave(_current);
    if (mounted) setState(() => _saving = false);
  }

  Future<void> _share() async {
    try {
      await NativeBridge.instance.share(_current.uri, _current.mime);
    } on DownloadException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final saved = widget.isSaved(_current);
    return Scaffold(
      backgroundColor: Colors.black,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.black38,
        foregroundColor: Colors.white,
        title: Text('${_index + 1} / ${widget.files.length}'),
        actions: [IconButton(tooltip: t('share'), icon: const Icon(Icons.share), onPressed: _share)],
      ),
      body: PageView.builder(
        controller: _pages,
        itemCount: widget.files.length,
        onPageChanged: (i) => setState(() => _index = i),
        itemBuilder: (context, i) {
          final f = widget.files[i];
          return f.isVideo ? _VideoStatus(file: f, playing: i == _index) : _PhotoStatus(file: f);
        },
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _saving ? null : _save,
        icon: _saving
            ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2.5))
            : Icon(saved ? Icons.check : Icons.download),
        label: Text(saved ? t('saved') : t('save')),
      ),
    );
  }
}

class _PhotoStatus extends StatelessWidget {
  const _PhotoStatus({required this.file});
  final StatusFile file;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: NativeBridge.instance.statusThumb(file, size: 1600),
      builder: (context, snap) {
        final data = snap.data;
        if (data == null) return const Center(child: CircularProgressIndicator());
        return InteractiveViewer(maxScale: 5, child: Center(child: Image.memory(data.$1)));
      },
    );
  }
}

class _VideoStatus extends StatefulWidget {
  const _VideoStatus({required this.file, required this.playing});
  final StatusFile file;
  final bool playing;

  @override
  State<_VideoStatus> createState() => _VideoStatusState();
}

class _VideoStatusState extends State<_VideoStatus> {
  late final VideoPlayerController _video = VideoPlayerController.contentUri(Uri.parse(widget.file.uri));

  @override
  void initState() {
    super.initState();
    _video.setLooping(true);
    _video.initialize().then((_) {
      if (!mounted) return;
      setState(() {});
      if (widget.playing) _video.play();
    });
    _video.addListener(_tick);
  }

  void _tick() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(_VideoStatus old) {
    super.didUpdateWidget(old);
    if (!_video.value.isInitialized) return;
    if (widget.playing && !old.playing) _video.play();
    if (!widget.playing && old.playing) _video.pause();
  }

  @override
  void dispose() {
    _video.removeListener(_tick);
    _video.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final v = _video.value;
    if (!v.isInitialized) return const Center(child: CircularProgressIndicator());
    return GestureDetector(
      onTap: () => v.isPlaying ? _video.pause() : _video.play(),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Center(
            child: AspectRatio(aspectRatio: v.aspectRatio, child: VideoPlayer(_video)),
          ),
          if (!v.isPlaying)
            const CircleAvatar(
              radius: 32,
              backgroundColor: Colors.black45,
              child: Icon(Icons.play_arrow, size: 40, color: Colors.white),
            ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 96,
            child: VideoProgressIndicator(
              _video,
              allowScrubbing: true,
              padding: const EdgeInsets.symmetric(horizontal: 16),
            ),
          ),
        ],
      ),
    );
  }
}
