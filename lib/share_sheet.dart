import 'dart:async';

import 'package:flutter/material.dart';

import 'app_controller.dart';
import 'l10n.dart';
import 'main.dart' show appTheme, themeModeOf, appLocalizations;
import 'models.dart';
import 'native_bridge.dart';
import 'photo_extractor.dart';
import 'widgets/options_list.dart';
import 'widgets/photo_chooser.dart';

/// The popup shown over other apps after Share → Save Videos.
/// Runs in ShareActivity (its own Flutter engine, entry point `shareMain`).
class ShareSheetApp extends StatelessWidget {
  const ShareSheetApp({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => MaterialApp(
        debugShowCheckedModeBanner: false,
        color: Colors.transparent,
        theme: appTheme(Brightness.light),
        darkTheme: appTheme(Brightness.dark),
        themeMode: themeModeOf(controller.settings.themeMode),
        locale: Locale(controller.settings.language),
        supportedLocales: const [Locale('en'), Locale('ar')],
        localizationsDelegates: appLocalizations,
        home: ShareSheet(controller: controller),
      ),
    );
  }
}

enum _SheetState { loading, choosing, autoStarting, started, error }

class ShareSheet extends StatefulWidget {
  const ShareSheet({super.key, required this.controller});
  final AppController controller;

  @override
  State<ShareSheet> createState() => _ShareSheetState();
}

class _ShareSheetState extends State<ShareSheet> with SingleTickerProviderStateMixin {
  final _bridge = NativeBridge.instance;
  late final AnimationController _slide =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 220))..forward();
  StreamSubscription<String>? _sub;

  _SheetState _state = _SheetState.loading;
  String _message = '';
  QualityOption? _picked;
  String? _link;
  Timer? _autoTimer;

  AppController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _sub = _bridge.sharedLinks.listen(_load); // another share while the popup is open
    // Settings first: the Default quality decides whether to show the list at all.
    c.initForShare().then((_) => _bridge.initialSharedLink()).then((url) {
      if (url == null) {
        _fail(t('no_link_shared'));
      } else {
        _load(url);
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _autoTimer?.cancel();
    _slide.dispose();
    super.dispose();
  }

  Future<void> _load(String url) async {
    _autoTimer?.cancel();
    final quick = quickPreferred(c.settings.defaultQuality);
    // A short link may lead to a photo post, which needs choosing instead.
    if (quick != null && isShortLink(Uri.parse(url))) {
      setState(() => _state = _SheetState.loading);
      url = await resolveLink(url);
      if (!mounted) return;
    }
    // A default quality and a single-video link: nothing to look up first.
    if (quick != null && isSingleVideoLink(Uri.parse(url))) {
      setState(() {
        _link = url;
        _picked = quick;
        _state = _SheetState.autoStarting;
      });
      _autoTimer = Timer(const Duration(milliseconds: 1600), () => _pickQuick(quick));
      return;
    }
    _link = url;
    await _lookUp(url);
  }

  Future<void> _lookUp(String url) async {
    setState(() => _state = _SheetState.loading);
    final err = await c.fetch(url);
    if (!mounted || _state == _SheetState.started) return;
    if (err != null) {
      _fail(err);
      return;
    }
    final wanted = c.settings.defaultQuality;
    final audioPref = wanted == 'mp3' || wanted == 'm4a';
    // A video default ("720p", "best") needs the full list, not YouTube's quick 360p one.
    if (c.loadingMore && wanted != 'ask' && !audioPref) {
      setState(() => _state = _SheetState.choosing);
      await c.fullInfoReady;
      if (!mounted || _state != _SheetState.choosing || _picked != null || c.info == null) return;
    }
    final info = c.info!;
    final pref = info.isPlaylist ? null : preferredOption(info.options, wanted);
    if (pref == null) {
      setState(() => _state = _SheetState.choosing);
      return;
    }
    // Default quality set: start by itself after a short moment to allow "Change".
    setState(() {
      _picked = pref;
      _state = _SheetState.autoStarting;
    });
    _autoTimer = Timer(const Duration(milliseconds: 1600), () => _pick(pref));
  }

  void _changeQuality() {
    _autoTimer?.cancel();
    if (c.info == null) {
      // Started without a lookup: do it now to show the real list.
      _lookUp(_link!);
    } else {
      setState(() => _state = _SheetState.choosing);
    }
  }

  Future<void> _pickPhotos() async {
    final err = await c.downloadPhotos();
    if (!mounted) return;
    if (err != null) {
      _fail(err);
      return;
    }
    setState(() => _state = _SheetState.started);
    await Future.delayed(const Duration(milliseconds: 1100));
    await _close();
  }

  Future<void> _pickQuick(QualityOption option) async {
    _autoTimer?.cancel();
    setState(() => _picked = option);
    final err = await c.downloadQuick(option, link: _link);
    if (!mounted) return;
    if (err != null) {
      _fail(err);
      return;
    }
    setState(() => _state = _SheetState.started);
    await Future.delayed(const Duration(milliseconds: 1100));
    await _close();
  }

  void _fail(String msg) => setState(() {
        _state = _SheetState.error;
        _message = msg;
      });

  Future<void> _pick(QualityOption option) async {
    _autoTimer?.cancel();
    setState(() => _picked = option);
    final info = c.info!;
    String? err;
    if (info.isPlaylist) {
      final n = await c.downloadPlaylist(option);
      if (n == 0) err = t('nothing_selected');
    } else {
      err = await c.download(option);
    }
    if (!mounted) return;
    if (err != null) {
      _fail(err);
      return;
    }
    setState(() => _state = _SheetState.started);
    await Future.delayed(const Duration(milliseconds: 1100));
    await _close();
  }

  Future<void> _close() async {
    await _slide.reverse();
    await _bridge.finishActivity();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.8;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: Stack(children: [
          // Dimmed backdrop: tap outside to close.
          Positioned.fill(
            child: GestureDetector(
              onTap: _close,
              child: FadeTransition(opacity: _slide, child: const ColoredBox(color: Colors.black54)),
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: SlideTransition(
              position: Tween(begin: const Offset(0, 1), end: Offset.zero)
                  .animate(CurvedAnimation(parent: _slide, curve: Curves.easeOutCubic)),
              child: Material(
                color: scheme.surfaceContainerLow,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
                clipBehavior: Clip.antiAlias,
                child: SafeArea(
                  top: false,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: maxHeight),
                    child: ListenableBuilder(
                      listenable: c,
                      builder: (context, _) => _content(scheme),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _content(ColorScheme scheme) {
    final header = Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 8, 0),
      child: Column(children: [
        Container(
          width: 36,
          height: 4,
          decoration: BoxDecoration(color: scheme.outlineVariant, borderRadius: BorderRadius.circular(2)),
        ),
        Row(children: [
          Icon(Icons.download_for_offline, color: scheme.primary),
          const SizedBox(width: 8),
          Text(t('app_name'), style: Theme.of(context).textTheme.titleMedium),
          const Spacer(),
          IconButton(icon: const Icon(Icons.close), onPressed: _close),
        ]),
      ]),
    );

    final body = switch (_state) {
      _SheetState.loading => Padding(
          padding: const EdgeInsets.symmetric(vertical: 36),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 14),
            Text(c.detail.isEmpty ? t('getting_details') : c.detail),
            if (c.canQuickDownload) ...[
              const SizedBox(height: 18),
              Text(t('download_now'), style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 8),
              Wrap(spacing: 8, alignment: WrapAlignment.center, children: [
                for (final o in quickOptions())
                  ActionChip(label: Text(c.optionLabel(o)), onPressed: () => _pickQuick(o)),
              ]),
            ],
          ]),
        ),
      _SheetState.error => Padding(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 20),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.error_outline, size: 40, color: scheme.error),
            const SizedBox(height: 12),
            Text(_message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton.tonal(onPressed: _close, child: Text(t('close'))),
          ]),
        ),
      _SheetState.started => Padding(
          padding: const EdgeInsets.symmetric(vertical: 32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.check_circle, size: 48, color: Colors.green),
            const SizedBox(height: 12),
            Text('${t('downloading')} ${_picked == null ? '' : c.optionLabel(_picked!)}',
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(t('progress_in_notifications'), style: TextStyle(color: scheme.onSurfaceVariant)),
          ]),
        ),
      _SheetState.autoStarting => Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (c.info != null)
              _videoHeader(scheme)
            else
              Text(_link ?? '', maxLines: 2, overflow: TextOverflow.ellipsis, textDirection: TextDirection.ltr),
            const SizedBox(height: 18),
            const LinearProgressIndicator(),
            const SizedBox(height: 12),
            Text('${t('starting_in')} ${_picked == null ? '' : c.optionLabel(_picked!)}…',
                style: Theme.of(context).textTheme.titleSmall),
            TextButton(onPressed: _changeQuality, child: Text(t('change_quality'))),
          ]),
        ),
      _SheetState.choosing => _chooser(scheme),
    };

    return Column(mainAxisSize: MainAxisSize.min, children: [header, Flexible(child: body)]);
  }

  Widget _chooser(ColorScheme scheme) {
    final info = c.info!;
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      children: [
        _videoHeader(scheme),
        const SizedBox(height: 8),
        if (info.photos.isNotEmpty)
          PhotoChooser(photos: info.photos, selected: c.selected, onToggle: c.togglePhoto, onDownload: _pickPhotos)
        else if (info.isPlaylist) ...[
          PlaylistDownloadButton(
            count: c.selected.length,
            options: c.playlistOptionsWithSizes,
            refresh: c,
            onPick: _pick,
          ),
          const SizedBox(height: 8),
          PlaylistPicker(
            entries: info.entries,
            selected: c.selected,
            onToggle: c.toggleEntry,
            onSelectAll: c.selectAll,
          ),
        ] else ...[
          if (c.loadingMore)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
              child: Row(children: [
                const SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 8),
                Expanded(child: Text(t('loading_more_qualities'), style: TextStyle(color: scheme.onSurfaceVariant))),
              ]),
            ),
          OptionsList(
            options: info.options,
            preferred: preferredOption(info.options, c.settings.defaultQuality),
            onPick: _pick,
          ),
        ],
      ],
    );
  }

  Widget _videoHeader(ColorScheme scheme) {
    final info = c.info!;
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: 128,
              height: 72,
              child: info.thumbnail == null
                  ? ColoredBox(color: scheme.surfaceContainerHighest, child: const Icon(Icons.movie))
                  : Image.network(info.thumbnail!, fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => ColoredBox(color: scheme.surfaceContainerHighest)),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(info.title, maxLines: 2, overflow: TextOverflow.ellipsis, textDirection: dirOf(info.title),
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              Text(
                [
                  if (info.site != null) info.site!,
                  if (info.isPlaylist) '${info.entries.length} ${t('videos')}',
                  if (info.durationSeconds != null) formatDuration(info.durationSeconds!),
                ].join(' · '),
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
              ),
            ]),
          ),
        ]);
  }
}
