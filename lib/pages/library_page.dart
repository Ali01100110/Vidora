import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../l10n.dart';
import '../models.dart';
import '../native_bridge.dart';
import '../widgets/selection_bar.dart';
import 'player_page.dart';

/// My downloads: the queue (in progress / waiting / failed) on top, then the
/// saved files with search, type filter and sort.
class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key, required this.controller, required this.onMessage});

  final AppController controller;
  final void Function(String) onMessage;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  final _search = TextEditingController();
  LibraryType _type = LibraryType.all;
  LibrarySort _sort = LibrarySort.newest;
  bool _searching = false;

  /// URIs of the items picked with a long press (empty = not selecting).
  final _selected = <String>{};
  bool get _selecting => _selected.isNotEmpty;

  void _toggle(SavedItem item) =>
      setState(() => _selected.contains(item.uri) ? _selected.remove(item.uri) : _selected.add(item.uri));

  AppController get c => widget.controller;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _play(SavedItem item) async {
    if (item.isImage) {
      final err = await c.open(item); // the phone's gallery shows pictures
      if (err != null) widget.onMessage(err);
      return;
    }
    if (!await c.fileExists(item)) {
      widget.onMessage(t('file_missing'));
      return;
    }
    if (!mounted) return;
    final items = filterLibrary(c.library, query: _search.text, type: _type, sort: _sort)
        .where((i) => !i.isImage)
        .toList();
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PlayerPage(controller: c, items: items, start: items.indexOf(item).clamp(0, items.length)),
      ),
    );
  }

  Future<void> _confirmDelete(SavedItem item) async {
    final fromPhone = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(t('delete_q')),
        content: Text(item.title, maxLines: 3, overflow: TextOverflow.ellipsis),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(t('cancel'))),
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t('only_from_list'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(t('delete_file'))),
        ],
      ),
    );
    if (fromPhone == null) return;
    final n = await c.deleteItems([item], fromPhone: fromPhone);
    widget.onMessage(n > 0 ? (fromPhone ? t('deleted') : t('removed_from_list')) : t('not_deleted'));
  }

  Future<void> _deleteSelected() async {
    final picked = c.library.where((e) => _selected.contains(e.uri)).toList();
    if (picked.isEmpty) return;
    final fromPhone = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(picked.length == 1 ? t('delete_q') : t('delete_n_q').replaceFirst('{n}', '${picked.length}')),
        content: Text(
          picked.take(4).map((e) => '• ${e.title}').join('\n') + (picked.length > 4 ? '\n…' : ''),
          maxLines: 6,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(t('cancel'))),
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t('only_from_list'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(t('delete_file'))),
        ],
      ),
    );
    if (fromPhone == null) return;
    final n = await c.deleteItems(picked, fromPhone: fromPhone);
    if (!mounted) return;
    setState(_selected.clear);
    widget.onMessage(
      n == 0 ? t('not_deleted') : (fromPhone ? t('deleted_n') : t('removed_n')).replaceFirst('{n}', '$n'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final jobs = c.jobs.where((j) => j.state != 'done').toList();
    final items = filterLibrary(c.library, query: _search.text, type: _type, sort: _sort);
    // Items that were deleted meanwhile can't stay selected.
    _selected.removeWhere((u) => !c.library.any((e) => e.uri == u));

    return PopScope(
      canPop: !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(_selected.clear);
      },
      child: CustomScrollView(
        slivers: [
          if (jobs.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 8, 0),
                child: Row(
                  children: [
                    Text(t('in_progress'), style: Theme.of(context).textTheme.titleSmall),
                    const Spacer(),
                    if (jobs.any((j) => !j.isActive && j.state != 'paused'))
                      TextButton(onPressed: c.clearFinishedJobs, child: Text(t('clear_finished'))),
                  ],
                ),
              ),
            ),
            SliverList.builder(
              itemCount: jobs.length,
              itemBuilder: (context, i) => _JobTile(job: jobs[i], controller: c),
            ),
            const SliverToBoxAdapter(child: Divider()),
          ],
          if (_selecting)
            SliverToBoxAdapter(
              child: SelectionBar(
                count: _selected.length,
                onClose: () => setState(_selected.clear),
                onSelectAll: () => setState(() => _selected.addAll(items.map((e) => e.uri))),
                actions: [
                  IconButton.filled(
                    tooltip: t('delete'),
                    style: IconButton.styleFrom(backgroundColor: scheme.error, foregroundColor: scheme.onError),
                    onPressed: _deleteSelected,
                    icon: const Icon(Icons.delete_outline),
                  ),
                ],
              ),
            )
          else
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: Column(
                  children: [
                    if (_searching)
                      TextField(
                        controller: _search,
                        autofocus: true,
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                          hintText: t('search_downloads'),
                          prefixIcon: const Icon(Icons.search),
                          isDense: true,
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                            icon: const Icon(Icons.close),
                            onPressed: () => setState(() {
                              _search.clear();
                              _searching = false;
                            }),
                          ),
                        ),
                      ),
                    Row(
                      children: [
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                for (final (type, key) in [
                                  (LibraryType.all, 'all'),
                                  (LibraryType.video, 'videos_filter'),
                                  (LibraryType.audio, 'audio_filter'),
                                  (LibraryType.photo, 'photos_filter'),
                                ])
                                  Padding(
                                    padding: const EdgeInsetsDirectional.only(end: 6),
                                    child: ChoiceChip(
                                      label: Text(t(key)),
                                      selected: _type == type,
                                      onSelected: (_) => setState(() => _type = type),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        if (!_searching)
                          IconButton(
                            tooltip: t('search'),
                            icon: const Icon(Icons.search),
                            onPressed: () => setState(() => _searching = true),
                          ),
                        PopupMenuButton<LibrarySort>(
                          tooltip: t('sort'),
                          icon: const Icon(Icons.sort),
                          initialValue: _sort,
                          onSelected: (s) => setState(() => _sort = s),
                          itemBuilder: (_) => [
                            for (final (s, key) in [
                              (LibrarySort.newest, 'sort_newest'),
                              (LibrarySort.oldest, 'sort_oldest'),
                              (LibrarySort.largest, 'sort_largest'),
                              (LibrarySort.name, 'sort_name'),
                            ])
                              CheckedPopupMenuItem(value: s, checked: _sort == s, child: Text(t(key))),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          if (items.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.video_library_outlined, size: 56, color: scheme.outline),
                    const SizedBox(height: 12),
                    Text(
                      c.library.isEmpty ? t('library_empty') : t('no_matches'),
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            )
          else
            SliverList.separated(
              itemCount: items.length,
              separatorBuilder: (_, _) => const Divider(height: 1, indent: 140),
              itemBuilder: (context, i) => _itemTile(items[i], scheme),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 16)),
        ],
      ),
    );
  }

  Widget _itemTile(SavedItem item, ColorScheme scheme) {
    final selected = _selected.contains(item.uri);
    return InkWell(
      onTap: () => _selecting ? _toggle(item) : _play(item),
      onLongPress: () => _toggle(item),
      child: Container(
        color: selected ? scheme.primaryContainer.withValues(alpha: 0.5) : null,
        padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 4, 8),
        child: Row(
          children: [
            _Thumb(thumbnail: item.thumbnail, audio: item.isAudio, photo: item.isImage, selected: _selecting ? selected : null),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: double.infinity,
                    child: Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textDirection: dirOf(item.title),
                      textAlign: TextAlign.start,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    [
                      if (item.quality.isNotEmpty) item.quality,
                      formatBytes(item.sizeBytes),
                      if (item.site.isNotEmpty) item.site,
                    ].join(' · '),
                    style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
                  ),
                ],
              ),
            ),
            if (_selecting)
              Checkbox(value: selected, onChanged: (_) => _toggle(item))
            else
              PopupMenuButton<String>(
                onSelected: (v) async {
                  switch (v) {
                    case 'play':
                      await _play(item);
                    case 'open':
                      final err = await c.open(item);
                      if (err != null) widget.onMessage(err);
                    case 'share':
                      final err = await c.share(item);
                      if (err != null) widget.onMessage(err);
                    case 'delete':
                      await _confirmDelete(item);
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'play',
                    child: ListTile(leading: const Icon(Icons.play_arrow), title: Text(t('play'))),
                  ),
                  PopupMenuItem(
                    value: 'open',
                    child: ListTile(leading: const Icon(Icons.open_in_new), title: Text(t('open_with'))),
                  ),
                  PopupMenuItem(
                    value: 'share',
                    child: ListTile(leading: const Icon(Icons.share), title: Text(t('share'))),
                  ),
                  PopupMenuItem(
                    value: 'delete',
                    child: ListTile(leading: const Icon(Icons.delete_outline), title: Text(t('delete'))),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// One download in the queue, with pause / resume / cancel.
class _JobTile extends StatelessWidget {
  const _JobTile({required this.job, required this.controller});
  final JobInfo job;
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final pct = job.progress.clamp(0, 100).toDouble();
    final status = switch (job.state) {
      'queued' => t('job_queued'),
      'waiting_wifi' => t('job_waiting_wifi'),
      'running' =>
        pct > 0
            ? '${pct.toStringAsFixed(0)}%${job.eta > 0 ? ' · ${formatDuration(job.eta)} ${t('left')}' : ''}'
            : t('job_starting'),
      'saving' => t('job_saving'),
      'paused' => '${t('job_paused')} · ${pct.toStringAsFixed(0)}%',
      'failed' => job.error == null ? t('job_failed') : NativeBridge.friendlyError(job.error!),
      'cancelled' => t('job_cancelled'),
      _ => job.state,
    };
    final showBar = job.isActive || job.state == 'paused';
    final indeterminate = job.state == 'saving' || job.state == 'queued' || (job.state == 'running' && pct == 0);

    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 4, 8),
      child: Row(
        children: [
          _Thumb(thumbnail: job.thumbnail, audio: job.audio, small: true),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  job.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textDirection: dirOf(job.title),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  '${job.quality} · $status',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: job.state == 'failed' ? scheme.error : scheme.onSurfaceVariant),
                ),
                if (showBar) ...[
                  const SizedBox(height: 6),
                  LinearProgressIndicator(
                    value: indeterminate ? null : pct / 100,
                    minHeight: 4,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ],
              ],
            ),
          ),
          if (job.canPause)
            IconButton(
              tooltip: t('pause'),
              icon: const Icon(Icons.pause),
              onPressed: () => controller.pauseJob(job.id),
            ),
          if (job.canResume)
            IconButton(
              tooltip: job.state == 'failed' ? t('retry') : t('resume'),
              icon: Icon(job.state == 'failed' ? Icons.refresh : Icons.play_arrow),
              onPressed: () => controller.resumeJob(job.id),
            ),
          if (job.isActive || job.state == 'paused')
            IconButton(
              tooltip: t('cancel'),
              icon: const Icon(Icons.close),
              onPressed: () => controller.cancelJob(job.id),
            )
          else
            IconButton(
              tooltip: t('remove'),
              icon: const Icon(Icons.delete_outline),
              onPressed: () => controller.removeJob(job.id),
            ),
        ],
      ),
    );
  }
}

class _Thumb extends StatelessWidget {
  const _Thumb({required this.thumbnail, required this.audio, this.photo = false, this.small = false, this.selected});
  final bool photo;
  final String? thumbnail;
  final bool audio;
  final bool small;

  /// null = not selecting; otherwise draws a check mark over the picture.
  final bool? selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final placeholder = Container(
      color: scheme.surfaceContainerHighest,
      child: Icon(audio ? Icons.music_note : (photo ? Icons.image : Icons.movie), color: scheme.outline),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: small ? 80 : 112,
        height: small ? 45 : 63,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (thumbnail != null)
              Image.network(thumbnail!, fit: BoxFit.cover, errorBuilder: (_, _, _) => placeholder)
            else
              placeholder,
            if (selected == true)
              Container(
                color: scheme.primary.withValues(alpha: 0.55),
                child: Icon(Icons.check_circle, color: scheme.onPrimary, size: 30),
              )
            else if (!small && !photo)
              Center(
                child: CircleAvatar(
                  radius: 14,
                  backgroundColor: Colors.black54,
                  child: Icon(audio ? Icons.music_note : Icons.play_arrow, size: 18, color: Colors.white),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
