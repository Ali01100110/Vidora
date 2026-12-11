import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'l10n.dart';
import 'models.dart';
import 'photo_extractor.dart';
import 'native_bridge.dart';
import 'settings.dart';
import 'video_downloader.dart';

enum Phase { idle, fetching, choosing }

/// App state for every screen: link lookup, the download queue, the library,
/// storage, and settings. Downloads themselves run in the Kotlin queue.
class AppController extends ChangeNotifier {
  AppController({NativeBridge? bridge}) : _native = bridge ?? NativeBridge.instance;

  final NativeBridge _native;

  // ---- link lookup
  Phase phase = Phase.idle;
  MediaInfo? info;

  /// Title and thumbnail that arrived before the lookup (TikTok), and the link being looked up.
  MediaInfo? preview;
  String? pendingUrl;
  String detail = '';
  TrimRange? trim; // part of the current video to download (null = all)
  SubtitleTrack? subtitle; // subtitles to embed in this download (null = none)
  final selected = <int>{}; // ticked playlist entries

  /// Full details of playlist videos, fetched in the background for sizes
  /// (and reused by the download so it starts without a second lookup).
  final entryInfo = <String, MediaInfo>{};
  final _resolving = <String>{};
  int _generation = 0;

  // ---- queue, library, storage
  List<JobInfo> jobs = const [];
  final library = <SavedItem>[];
  (int free, int total)? storage;

  // ---- settings
  AppSettings settings = AppSettings();
  String? ytDlpVersion;
  String? appVersion;
  bool updating = false;

  /// The quick YouTube list is showing; the full (HD) list is still loading.
  bool loadingMore = false;
  Completer<void>? _fullDone;

  /// Completes when the full quality list is in (or failed).
  Future<void> get fullInfoReady => _fullDone?.future ?? Future.value();

  bool get busy => phase == Phase.fetching;
  int get activeJobs => jobs.where((j) => j.isActive).length;

  // ================================================================ startup

  Future<void> init() async {
    _native.libraryChanged.listen((_) => loadLibrary());
    _native.jobs.listen((j) {
      jobs = j;
      notifyListeners();
    });
    await Future.wait([loadLibrary(), _loadSettings()]);
    if (!_native.isSupported) return;
    jobs = await _native.currentJobs();
    appVersion = await _native.appVersion();
    notifyListeners();
    await _native.warmUp();
    if (settings.updateDue) {
      unawaited(Future.delayed(const Duration(seconds: 45), () => busy ? null : updateYtDlp()));
    }
    ytDlpVersion ??= await _native.version();
    notifyListeners();
  }

  /// Lighter start for the share popup.
  Future<void> initForShare() async {
    await _loadSettings();
    unawaited(_native.warmUp());
  }

  Future<void> _loadSettings() async {
    settings = await AppSettings.load();
    L10n.lang = settings.language;
    notifyListeners();
  }

  // ================================================================ lookup

  /// Returns an error message, or null on success.
  Future<String?> fetch(String input, {bool forceYtDlp = false}) async {
    final Uri uri;
    try {
      uri = VideoDownloader.parseUrl(input);
    } on DownloadException catch (e) {
      return e.message;
    }
    final url = uri.toString();
    trim = null;
    subtitle = null;
    selected.clear();
    entryInfo.clear();
    _generation++;
    preview = null;
    pendingUrl = url;

    if ((VideoDownloader.isDirectVideoLink(uri) && !forceYtDlp) || !_native.isSupported) {
      info = MediaInfo(
        url: url,
        title: uri.pathSegments.isEmpty ? url : Uri.decodeComponent(uri.pathSegments.last),
        direct: true,
        options: [QualityOption(kind: OptionKind.original, label: 'Original file', labelKey: 'opt_original')],
      );
      phase = Phase.choosing;
      notifyListeners();
      return null;
    }

    if (isYouTubeVideo(uri) && !forceYtDlp) return _fetchYouTube(url);

    var link = url;
    if (isShortLink(uri) || isPhotoPostLink(uri)) {
      phase = Phase.fetching;
      info = null;
      loadingMore = false;
      detail = t('getting_details');
      final gen = _generation;
      notifyListeners();
      link = await resolveLink(url);
      if (gen != _generation) return null;
      if (isPhotoPostLink(Uri.parse(link))) {
        final post = await fetchPhotos(link);
        if (gen != _generation) return null;
        // A post with only videos is better handled by yt-dlp.
        if (post != null && post.items.any((p) => !p.isVideo)) return _showPhotos(link, post);
      }
    }

    phase = Phase.fetching;
    info = null;
    loadingMore = false;
    detail = t('getting_details');
    final gen = _generation;
    notifyListeners();
    if (uri.host.contains('tiktok.com')) {
      unawaited(_native.tiktokPreview(url).then((p) {
        if (gen == _generation && phase == Phase.fetching && p != null) {
          preview = p;
          notifyListeners();
        }
      }));
    }
    try {
      final found = await _native.getInfo(link);
      if (gen != _generation) return null; // another link, or already downloading
      info = found;
      if (info!.isPlaylist) {
        if (info!.entries.isEmpty) throw DownloadException(t('playlist_empty'));
        selected.addAll(List.generate(info!.entries.length, (i) => i));
      }
      phase = Phase.choosing;
      notifyListeners();
      if (info!.isPlaylist) _resolveEntries();
      if (info!.options.any((o) => o.sizeUrl != null)) unawaited(_measureDirectSizes());
      return null;
    } on YtDlpException catch (e) {
      // yt-dlp was blocked (often Instagram/Facebook asking for a login):
      // load the page like a normal logged-out browser and look for the video.
      if (gen != _generation) return null;
      detail = t('trying_another_way');
      notifyListeners();
      if (mayBePhotoLink(Uri.parse(link))) {
        final post = await fetchPhotos(link);
        if (gen != _generation) return null;
        if (post != null) return _showPhotos(link, post);
      }
      final viaBrowser = await _native.browserExtract(url);
      if (gen != _generation) return null;
      if (viaBrowser != null) {
        info = viaBrowser;
        phase = Phase.choosing;
        notifyListeners();
        unawaited(_measureDirectSizes());
        return null;
      }
      phase = Phase.idle;
      notifyListeners();
      return e.message;
    } on DownloadException catch (e) {
      if (gen != _generation) return null;
      phase = Phase.idle;
      notifyListeners();
      return e.message;
    }
  }

  /// YouTube in stages, because the full lookup needs ~18 s on a phone:
  ///  1. oEmbed title + thumbnail (well under a second),
  ///  2. quick lookup: 360p + audio (~3.5 s), ready to download,
  ///  3. full lookup: every quality (~18 s), replaces the list.
  /// Returns (error or null) once something can be downloaded.
  Future<String?> _fetchYouTube(String url) {
    final gen = _generation;
    final first = Completer<String?>();
    void done([String? error]) {
      if (!first.isCompleted) first.complete(error);
    }

    phase = Phase.fetching;
    info = null;
    loadingMore = true;
    _fullDone = Completer<void>();
    final fullDone = _fullDone!;
    detail = t('getting_details');
    notifyListeners();

    _native.youtubePreview(url).then((preview) {
      if (gen != _generation || preview == null || info != null) return;
      info = preview;
      phase = Phase.choosing;
      notifyListeners();
    });

    final fast = _native.getInfo(url, fast: true).then<MediaInfo?>((v) => v, onError: (_) => null);
    final full = _native.getInfo(url).then<Object>((v) => v, onError: (Object e) => e);

    fast.then((f) {
      if (gen != _generation || !loadingMore || f == null || f.options.isEmpty) return;
      info = f;
      phase = Phase.choosing;
      notifyListeners();
      done();
    });

    full.then((r) async {
      if (gen != _generation) {
        done(); // replaced by another link or a quick download
        return;
      }
      if (r is MediaInfo) {
        if (subtitle != null && !r.subtitles.contains(subtitle)) subtitle = null;
        info = r;
        phase = Phase.choosing;
        loadingMore = false;
        notifyListeners();
        done();
      } else {
        final f = await fast;
        if (gen != _generation) return;
        loadingMore = false;
        if (f != null && f.options.isNotEmpty) {
          info = f; // keep the quick list
          phase = Phase.choosing;
          notifyListeners();
          done();
        } else {
          info = null;
          phase = Phase.idle;
          notifyListeners();
          done(r is DownloadException ? r.message : '$r');
        }
      }
      if (!fullDone.isCompleted) fullDone.complete();
    });
    return first.future;
  }

  String? _showPhotos(String url, PhotoPost post) {
    info = MediaInfo(
      url: url,
      title: post.title,
      thumbnail: post.items.first.thumbnail,
      options: const [],
      photos: post.items,
    );
    selected.addAll(List.generate(post.items.length, (i) => i));
    phase = Phase.choosing;
    notifyListeners();
    return null;
  }

  void togglePhoto(int i) {
    selected.contains(i) ? selected.remove(i) : selected.add(i);
    notifyListeners();
  }

  /// Queues the ticked pictures. Returns an error message, or null.
  Future<String?> downloadPhotos() async {
    final current = info;
    if (current == null) return t('nothing_to_download');
    final picked = selected.toList()..sort();
    if (picked.isEmpty) return t('nothing_selected');
    try {
      for (final i in picked) {
        final p = current.photos[i];
        await _native.enqueue(
          url: p.url,
          options: const [],
          title: current.photos.length == 1 ? current.title : '${current.title} ${i + 1}',
          thumbnail: p.thumbnail,
          quality: t(p.isVideo ? 'video' : 'photo'),
          audio: false,
          treeUri: p.isVideo ? settings.videoFolder?.uri : null,
          source: current.url,
          image: !p.isVideo,
        );
      }
    } on DownloadException catch (e) {
      return e.message;
    }
    clear();
    return null;
  }

  /// True while a single video is still being looked up: [downloadQuick] works already.
  bool get canQuickDownload {
    final url = pendingUrl;
    final waiting = phase == Phase.fetching || (loadingMore && (info?.options.isEmpty ?? true));
    return waiting && url != null && isSingleVideoLink(Uri.parse(url));
  }

  /// Queues [url] without waiting for a lookup; the queue fills in the details.
  Future<String?> downloadQuick(QualityOption option, {String? link}) async {
    final url = link ?? pendingUrl;
    if (url == null) return t('nothing_to_download');
    final known = info ?? preview;
    final host = Uri.parse(url).host.replaceFirst('www.', '');
    try {
      await _native.enqueue(
        url: url,
        options: buildYtDlpOptions(option, settings),
        title: known?.title ?? '${t('video_from')} $host',
        thumbnail: known?.thumbnail,
        quality: optionLabel(option),
        audio: option.isAudio,
        treeUri: _folderFor(option)?.uri,
        source: url,
        needsDetails: true,
      );
      _generation++; // the lookup still running no longer matters
      clear();
      phase = Phase.idle;
      notifyListeners();
      return null;
    } on DownloadException catch (e) {
      return e.message;
    }
  }

  void clear() {
    preview = null;
    pendingUrl = null;
    info = null;
    loadingMore = false;
    if (_fullDone?.isCompleted == false) _fullDone!.complete();
    trim = null;
    subtitle = null;
    entryInfo.clear();
    _generation++;
    selected.clear();
    phase = Phase.idle;
    notifyListeners();
  }

  void setTrim(TrimRange? range) {
    trim = range;
    notifyListeners();
  }

  void setSubtitle(SubtitleTrack? track) {
    subtitle = track;
    if (track != null && settings.subtitleLang != track.lang) {
      settings.subtitleLang = track.lang;
      unawaited(settings.save());
    }
    notifyListeners();
  }

  /// The track to pre-select when subtitles are switched on: the language used
  /// last time, else the video's spoken language, else English, else the first.
  SubtitleTrack? defaultSubtitle(List<SubtitleTrack> tracks) {
    if (tracks.isEmpty) return null;
    for (final want in [settings.subtitleLang, ?info?.language, 'en']) {
      for (final t in tracks) {
        if (t.lang == want && !t.auto) return t;
      }
      for (final t in tracks) {
        if (t.lang == want) return t;
      }
    }
    return tracks.first;
  }

  void toggleEntry(int i) {
    selected.contains(i) ? selected.remove(i) : selected.add(i);
    notifyListeners();
    _resolveEntries();
  }

  void selectAll(bool all) {
    selected.clear();
    if (all && info != null) selected.addAll(List.generate(info!.entries.length, (i) => i));
    notifyListeners();
    _resolveEntries();
  }

  // ---- playlist sizes

  /// Durations for ticked playlist videos that don't list one (YouTube Shorts tabs),
  /// via the quick lookup, two at a time, top of the list first.
  void _resolveEntries() {
    final current = info;
    if (current == null || !current.isPlaylist) return;
    final gen = _generation;
    final todo = (selected.toList()..sort())
        .map((i) => current.entries[i])
        .where((e) => e.durationSeconds == null && !entryInfo.containsKey(e.url) && !_resolving.contains(e.url))
        .map((e) => e.url)
        .take(60)
        .toList();
    Future<void> worker() async {
      while (todo.isNotEmpty && gen == _generation) {
        final url = todo.removeAt(0);
        if (!_resolving.add(url)) continue;
        notifyListeners();
        try {
          final details = await _native.getInfo(url, fast: true);
          if (gen == _generation) entryInfo[url] = details;
        } catch (_) {
          // Leave it unknown.
        } finally {
          _resolving.remove(url);
          if (gen == _generation) notifyListeners();
        }
      }
    }

    final slots = _resolving.length >= 2 ? 0 : 2 - _resolving.length;
    for (var k = 0; k < slots; k++) {
      unawaited(worker());
    }
  }

  int? entryDuration(PlaylistEntry e) => e.durationSeconds ?? entryInfo[e.url]?.durationSeconds;

  /// Playlist quality list with estimated total sizes for the ticked videos.
  List<QualityOption> playlistOptionsWithSizes() {
    final current = info;
    if (current == null) return const [];
    final picked = selected.map((i) => current.entries[i]).toList();
    return [
      for (final o in current.options)
        () {
          var total = 0;
          var known = 0;
          for (final e in picked) {
            final d = entryDuration(e);
            final size = d == null ? null : estimateSize(o, d);
            if (size != null) {
              total += size;
              known++;
            }
          }
          return known == 0 ? o : o.withSize(total, plus: known < picked.length);
        }(),
    ];
  }

  /// Estimated 360p–1080p size range for one playlist video.
  (int min, int max)? entrySizeRange(PlaylistEntry e) {
    final d = entryDuration(e);
    if (d == null) return null;
    return (
      estimateSize(QualityOption(kind: OptionKind.video, label: '', height: 360), d)!,
      estimateSize(QualityOption(kind: OptionKind.video, label: '', height: 1080), d)!,
    );
  }

  bool isResolving(PlaylistEntry e) => _resolving.contains(e.url);

  /// Browser-found files: ask the server for their size.
  Future<void> _measureDirectSizes() async {
    final current = info;
    if (current == null) return;
    final gen = _generation;
    final urls = current.options.map((o) => o.sourceUrl ?? o.sizeUrl).whereType<String>().toSet();
    final sizes = <String, int?>{};
    await Future.wait(urls.map((u) async => sizes[u] = await _native.contentLength(u)));
    if (gen != _generation || info != current) return;
    info = MediaInfo(
      url: current.url,
      title: current.title,
      thumbnail: current.thumbnail,
      durationSeconds: current.durationSeconds,
      uploader: current.uploader,
      site: current.site,
      direct: current.direct,
      viaBrowser: current.viaBrowser,
      infoJsonPath: current.infoJsonPath,
      language: current.language,
      subtitles: current.subtitles,
      options: [
        for (final o in current.options)
          o.isAudio || o.sizeBytes != null ? o : o.withSize(sizes[o.sourceUrl ?? o.sizeUrl]),
      ],
    );
    notifyListeners();
  }

  // ================================================================ downloads

  /// Options with sizes scaled to the trimmed part, when trimming is on.
  List<QualityOption> get shownOptions {
    final current = info;
    if (current == null) return const [];
    final cut = current.canTrim ? trim : null;
    final total = current.durationSeconds ?? 0;
    if (cut == null || total <= 0) return current.options;
    final f = (cut.end - cut.start) / total;
    return [for (final o in current.options) o.sizeBytes == null ? o : o.withSize((o.sizeBytes! * f).round())];
  }

  String optionLabel(QualityOption o) => o.labelKey != null ? t(o.labelKey!) : o.label;

  /// Queues the current video in [option]. Returns an error, or null.
  Future<String?> download(QualityOption option) async {
    final current = info;
    if (current == null) return t('nothing_to_download');
    try {
      final cut = current.canTrim ? trim : null;
      await _native.enqueue(
        url: option.sourceUrl ?? current.url,
        options: buildYtDlpOptions(option, settings, trim: cut, subtitle: subtitle),
        infoPath: option.sourceUrl == null ? current.infoJsonPath : null,
        title: current.title,
        thumbnail: current.thumbnail,
        quality: cut == null ? optionLabel(option) : '${optionLabel(option)} ✂ ${cut.label}',
        audio: option.isAudio,
        treeUri: _folderFor(option)?.uri,
        source: current.url,
      );
      clear();
      return null;
    } on DownloadException catch (e) {
      return e.message;
    }
  }

  /// Queues every ticked playlist entry. Returns how many were added.
  Future<int> downloadPlaylist(QualityOption option) async {
    final current = info;
    if (current == null) return 0;
    var n = 0;
    for (final i in selected.toList()..sort()) {
      final e = current.entries[i];
      final details = entryInfo[e.url]; // quick lookup: only for the thumbnail
      try {
        await _native.enqueue(
          url: e.url,
          options: buildYtDlpOptions(option, settings),
          title: e.title,
          thumbnail: details?.thumbnail ?? e.thumbnail,
          quality: optionLabel(option),
          audio: option.isAudio,
          treeUri: _folderFor(option)?.uri,
          source: e.url,
        );
        n++;
      } catch (_) {}
    }
    if (n > 0) clear();
    return n;
  }

  SaveFolder? _folderFor(QualityOption o) => o.isAudio ? settings.audioFolder : settings.videoFolder;

  Future<void> pauseJob(String id) => _native.pauseJob(id);
  Future<void> resumeJob(String id) => _native.resumeJob(id);
  Future<void> cancelJob(String id) => _native.cancelJob(id);
  Future<void> removeJob(String id) => _native.removeJob(id);
  Future<void> clearFinishedJobs() => _native.clearFinished();

  // ================================================================ library

  Future<File> get _libraryFile async =>
      File('${(await getApplicationDocumentsDirectory()).path}/library.json');

  Future<void> loadLibrary() async {
    try {
      final f = await _libraryFile;
      if (!await f.exists()) return;
      final list = jsonDecode(await f.readAsString()) as List;
      library
        ..clear()
        ..addAll(list.whereType<Map>().map((e) => SavedItem.fromJson(Map<String, dynamic>.from(e))));
      notifyListeners();
    } catch (_) {
      // Corrupt file: keep what we have rather than crash.
    }
  }

  Future<void> _saveLibrary() async {
    final f = await _libraryFile;
    await f.writeAsString(jsonEncode(library.map((e) => e.toJson()).toList()));
  }

  Future<String?> open(SavedItem item) async {
    try {
      if (!await _native.exists(item.uri)) return t('file_missing');
      await _native.open(item.uri, item.mime);
      return null;
    } on DownloadException catch (e) {
      return e.message;
    }
  }

  Future<bool> fileExists(SavedItem item) => _native.exists(item.uri);

  Future<String?> share(SavedItem item) async {
    try {
      await _native.share(item.uri, item.mime);
      return null;
    } on DownloadException catch (e) {
      return e.message;
    }
  }

  /// Deletes [items] from the phone (or only from the list). Returns how many went.
  Future<int> deleteItems(List<SavedItem> items, {required bool fromPhone}) async {
    await loadLibrary(); // pick up anything the queue added meanwhile
    Set<String> gone;
    if (fromPhone) {
      gone = await _native.deleteUris(items.map((e) => e.uri).toList());
    } else {
      gone = items.map((e) => e.uri).toSet();
    }
    library.removeWhere((e) => gone.contains(e.uri));
    await _saveLibrary();
    notifyListeners();
    unawaited(refreshStorage());
    return gone.length;
  }

  /// Rebuilds list entries from files already in the app's folders.
  Future<int> findExisting() async {
    final files = await _native.scanExisting();
    await loadLibrary();
    final known = library.map((e) => e.uri).toSet();
    var added = 0;
    for (final f in files) {
      if (known.contains(f.uri)) continue;
      final dot = f.name.lastIndexOf('.');
      library.add(SavedItem(
        id: 'scan_${f.uri.hashCode}',
        title: dot > 0 ? f.name.substring(0, dot) : f.name,
        uri: f.uri,
        mime: f.mime,
        quality: dot > 0 ? f.name.substring(dot + 1).toUpperCase() : '',
        sizeBytes: f.size,
        createdAt: f.added,
        sourceUrl: '',
        isAudio: f.audio,
      ));
      added++;
    }
    if (added > 0) {
      await _saveLibrary();
      notifyListeners();
    }
    return added;
  }

  // ================================================================ storage

  int get libraryBytes => library.fold(0, (s, e) => s + e.sizeBytes);
  int get videoBytes => library.where((e) => !e.isAudio).fold(0, (s, e) => s + e.sizeBytes);
  int get audioBytes => library.where((e) => e.isAudio).fold(0, (s, e) => s + e.sizeBytes);

  Future<void> refreshStorage() async {
    storage = await _native.storageInfo();
    notifyListeners();
  }

  Future<int> deleteAllAudio() => deleteItems(library.where((e) => e.isAudio).toList(), fromPhone: true);

  Future<int> deleteOlderThan(int days) {
    final cutoff = DateTime.now().subtract(Duration(days: days));
    return deleteItems(library.where((e) => e.createdAt.isBefore(cutoff)).toList(), fromPhone: true);
  }

  // ================================================================ clipboard

  /// A link copied since we last offered one, if clipboard detection is on.
  Future<String?> checkClipboard() async {
    if (!settings.detectClipboard || busy) return null;
    try {
      final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
      if (text == null) return null;
      final url = NativeBridge.extractUrl(text);
      if (url == null || url == settings.lastClipboardUrl) return null;
      return url;
    } catch (_) {
      return null;
    }
  }

  /// Don't offer this link again.
  Future<void> markClipboardSeen(String url) async {
    settings.lastClipboardUrl = url;
    await settings.save();
  }

  // ================================================================ settings

  /// Applies [change], saves, and tells the queue if download rules changed.
  Future<void> updateSettings(void Function(AppSettings s) change, {bool reschedule = false}) async {
    change(settings);
    L10n.lang = settings.language;
    await settings.save();
    notifyListeners();
    if (reschedule) await _native.reschedule();
  }

  Future<String?> pickFolder({required bool audio}) async {
    try {
      final picked = await _native.pickFolder();
      if (picked == null) return null;
      final folder = SaveFolder(picked.uri, picked.name);
      await updateSettings((s) => audio ? (s.audioFolder = folder) : (s.videoFolder = folder));
      return null;
    } catch (e) {
      return '${t('folder_error')}: $e';
    }
  }

  Future<void> resetFolder({required bool audio}) =>
      updateSettings((s) => audio ? (s.audioFolder = null) : (s.videoFolder = null));

  /// Updates yt-dlp (nightly builds get site fixes first). Returns a message.
  Future<String> updateYtDlp() async {
    if (updating) return t('already_updating');
    updating = true;
    notifyListeners();
    try {
      final status = await _native.updateYtDlp();
      settings.lastUpdateCheck = DateTime.now();
      await settings.save();
      if (status == 'DONE') ytDlpVersion = await _native.version();
      return switch (status) {
        'DONE' => t('ytdlp_updated'),
        'ALREADY_UP_TO_DATE' => t('ytdlp_up_to_date'),
        _ => '${t('update_finished')} ($status)',
      };
    } on DownloadException catch (e) {
      return e.message;
    } finally {
      updating = false;
      notifyListeners();
    }
  }
}
