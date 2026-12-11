import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import 'l10n.dart';
import 'models.dart';
import 'video_downloader.dart' show DownloadException;
import 'web_extractor.dart';

/// A folder the user picked with Android's folder picker.
class PickedFolder {
  PickedFolder(this.uri, this.name);
  final String uri;
  final String name;
}

/// A file already sitting in the app's Movies/ or Music/ folder.
class ExistingFile {
  ExistingFile(this.uri, this.name, this.size, this.mime, this.added, this.audio);
  final String uri;
  final String name;
  final int size;
  final String mime;
  final DateTime added;
  final bool audio;
}

/// WhatsApp or WhatsApp Business, and whether we may read its statuses folder.
class StatusSource {
  StatusSource(this.key, this.label, this.installed, this.granted);
  final String key; // wa | w4b
  final String label;
  final bool installed;
  final bool granted;
}

/// One status file in WhatsApp's ".Statuses" folder.
class StatusFile {
  StatusFile(this.uri, this.name, this.mime, this.size, this.modified, this.source);
  final String uri;
  final String name;
  final String mime;
  final int size;
  final DateTime modified;
  final String source;
  bool get isVideo => mime.startsWith('video/');
}

/// Talks to the Kotlin side (NativeHandler.kt): yt-dlp, the download queue,
/// the browser fallback, files and folders.
class NativeBridge {
  NativeBridge._() {
    _channel.setMethodCallHandler(_onNativeCall);
  }
  static final instance = NativeBridge._();

  static const _channel = MethodChannel('save_videos/native');

  final _shared = StreamController<String>.broadcast();
  final _libraryChanged = StreamController<void>.broadcast();
  final _jobs = StreamController<List<JobInfo>>.broadcast();
  final _openTab = StreamController<String>.broadcast();

  bool get isSupported => Platform.isAndroid;

  /// Links shared into the app while it is running.
  Stream<String> get sharedLinks => _shared.stream;

  /// A queued download finished and was added to library.json.
  Stream<void> get libraryChanged => _libraryChanged.stream;

  /// The whole download queue, whenever it changes.
  Stream<List<JobInfo>> get jobs => _jobs.stream;

  /// A notification asked to open a tab ("downloads").
  Stream<String> get openTab => _openTab.stream;

  Future<dynamic> _onNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'shared':
        final url = extractUrl(call.arguments as String);
        if (url != null) _shared.add(url);
      case 'libraryChanged':
        _libraryChanged.add(null);
      case 'jobsChanged':
        _jobs.add(_parseJobs(call.arguments));
      case 'openTab':
        _openTab.add(call.arguments as String);
    }
  }

  static List<JobInfo> _parseJobs(dynamic raw) =>
      ((raw as List?) ?? const []).whereType<Map>().map(JobInfo.fromMap).toList();

  Future<String?> initialSharedLink() async {
    if (!isSupported) return null;
    final text = await _channel.invokeMethod<String>('getInitialShared');
    return text == null ? null : extractUrl(text);
  }

  Future<String?> takeLaunchTab() async {
    if (!isSupported) return null;
    return _channel.invokeMethod<String>('takeLaunchTab');
  }

  /// Unpacks yt-dlp in the background so the first lookup is fast.
  Future<void> warmUp() async {
    if (!isSupported) return;
    try {
      await _channel.invokeMethod('warmUp');
    } catch (_) {}
  }

  /// Asks yt-dlp what's behind [url]: title, thumbnail, qualities, or playlist entries.
  /// [fast]: YouTube's quick client (~3.5 s, 360p + audio only); see Ytdl.kt.
  Future<MediaInfo> getInfo(String url, {bool fast = false}) async {
    _requireAndroid();
    try {
      final res = Map<String, dynamic>.from(await _channel.invokeMethod('getInfo', {'url': url, 'fast': fast}));
      final decoded = jsonDecode(res['json'] as String);
      if (decoded is! Map) throw DownloadException('Could not read video details.');
      return MediaInfo.fromYtDlp(url, Map<String, dynamic>.from(decoded), infoJsonPath: res['path'] as String?);
    } on PlatformException catch (e) {
      throw YtDlpException(e.message ?? 'yt-dlp failed.');
    } on FormatException {
      throw DownloadException('Could not read video details.');
    }
  }

  /// Title, channel and thumbnail from YouTube's oEmbed API: well under a second,
  /// so the card appears while yt-dlp is still working. No qualities.
  Future<MediaInfo?> youtubePreview(String url) =>
      _oEmbed(url, Uri.https('www.youtube.com', '/oembed', {'url': url, 'format': 'json'}), 'Youtube');

  Future<MediaInfo?> tiktokPreview(String url) =>
      _oEmbed(url, Uri.https('www.tiktok.com', '/oembed', {'url': url}), 'TikTok');

  Future<MediaInfo?> _oEmbed(String url, Uri endpoint, String site) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final req = await client.getUrl(endpoint);
      final res = await req.close().timeout(const Duration(seconds: 5));
      if (res.statusCode != 200) return null;
      final j = jsonDecode(await res.transform(utf8.decoder).join());
      if (j is! Map) return null;
      return MediaInfo(
        url: url,
        title: (j['title'] as String?)?.isNotEmpty == true ? j['title'] as String : 'Video',
        uploader: j['author_name'] as String?,
        thumbnail: j['thumbnail_url'] as String?,
        site: site,
        options: const [],
      );
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// Loads the page in a hidden logged-out browser and looks for the video file.
  Future<MediaInfo?> browserExtract(String url) async {
    _requireAndroid();
    try {
      final res = Map<String, dynamic>.from(await _channel.invokeMethod('webExtract', {'url': url}));
      return WebExtractor.parse(
        pageUrl: url,
        pageJson: res['page'] as String?,
        mediaRequests: ((res['media'] as List?) ?? const []).cast<String>(),
      );
    } on PlatformException {
      return null;
    }
  }

  // ---------------------------------------------------------------- queue

  /// Adds a download to the queue; returns its job id.
  Future<String> enqueue({
    required String url,
    required List<List<String>> options,
    String? infoPath,
    required String title,
    String? thumbnail,
    required String quality,
    required bool audio,
    String? treeUri,
    required String source,
    bool needsDetails = false,
    bool image = false,
  }) async {
    _requireAndroid();
    try {
      return await _channel.invokeMethod<String>('enqueue', {
            'url': url,
            'options': options,
            'infoPath': infoPath,
            'title': title,
            'thumbnail': thumbnail,
            'quality': quality,
            'audio': audio,
            'treeUri': treeUri,
            'source': source,
            'needsDetails': needsDetails,
            'image': image,
          }) ??
          '';
    } on PlatformException catch (e) {
      throw DownloadException('Could not start the download: ${e.message}');
    }
  }

  /// Size of a direct file link (HEAD request), or null.
  Future<int?> contentLength(String url) async {
    try {
      return (await _channel.invokeMethod<num>('contentLength', {'url': url}))?.toInt();
    } catch (_) {
      return null;
    }
  }

  Future<List<JobInfo>> currentJobs() async {
    if (!isSupported) return const [];
    return _parseJobs(await _channel.invokeMethod('jobs'));
  }

  Future<void> pauseJob(String id) => _channel.invokeMethod('pauseJob', {'id': id});
  Future<void> resumeJob(String id) => _channel.invokeMethod('resumeJob', {'id': id});
  Future<void> cancelJob(String id) => _channel.invokeMethod('cancelJob', {'id': id});
  Future<void> removeJob(String id) => _channel.invokeMethod('removeJob', {'id': id});
  Future<void> clearFinished() => _channel.invokeMethod('clearFinished');

  /// After Wi-Fi-only / parallel settings change.
  Future<void> reschedule() async {
    if (isSupported) await _channel.invokeMethod('reschedule');
  }

  // ---------------------------------------------------------------- files

  Future<PickedFolder?> pickFolder() async {
    final res = await _channel.invokeMethod('pickFolder');
    if (res == null) return null;
    final m = Map<String, dynamic>.from(res);
    return PickedFolder(m['uri'] as String, m['name'] as String);
  }

  Future<void> open(String uri, String mime) => _action('open', uri, mime);
  Future<void> share(String uri, String mime) => _action('share', uri, mime);

  /// Deletes files; returns the ones that are now gone (may ask the user first).
  Future<Set<String>> deleteUris(List<String> uris) async {
    try {
      final gone = await _channel.invokeMethod<List>('deleteUris', {'uris': uris});
      return (gone ?? const []).cast<String>().toSet();
    } on PlatformException {
      return {};
    }
  }

  Future<bool> exists(String uri) async =>
      await _channel.invokeMethod<bool>('exists', {'uri': uri}) ?? false;

  /// Free / total bytes on the phone's storage.
  Future<(int free, int total)?> storageInfo() async {
    if (!isSupported) return null;
    try {
      final m = Map<String, dynamic>.from(await _channel.invokeMethod('storageInfo'));
      return ((m['free'] as num).toInt(), (m['total'] as num).toInt());
    } catch (_) {
      return null;
    }
  }

  /// Files already in the app's folders (asks for media permission).
  Future<List<ExistingFile>> scanExisting() async {
    final raw = await _channel.invokeMethod<List>('scanExisting') ?? const [];
    return raw.whereType<Map>().map((m) {
      return ExistingFile(
        m['uri'] as String,
        m['name'] as String? ?? 'file',
        (m['size'] as num?)?.toInt() ?? 0,
        m['mime'] as String? ?? 'video/mp4',
        DateTime.fromMillisecondsSinceEpoch(((m['added'] as num?)?.toInt() ?? 0) * 1000),
        m['audio'] as bool? ?? false,
      );
    }).toList();
  }

  // ------------------------------------------------------- WhatsApp status

  Future<List<StatusSource>> statusSources() async {
    if (!isSupported) return const [];
    final raw = await _channel.invokeMethod<List>('statusSources') ?? const [];
    return raw.whereType<Map>().map((m) => StatusSource(
          m['key'] as String,
          m['label'] as String,
          m['installed'] as bool? ?? false,
          m['granted'] as bool? ?? false,
        )).toList();
  }

  /// Opens Android's folder picker at the statuses folder: "ok" | "cancelled" | "wrong_folder".
  Future<String> grantStatusFolder(String key) async =>
      await _channel.invokeMethod<String>('statusGrant', {'key': key}) ?? 'cancelled';

  Future<List<StatusFile>> statusList() async {
    if (!isSupported) return const [];
    final raw = await _channel.invokeMethod<List>('statusList') ?? const [];
    return raw.whereType<Map>().map((m) => StatusFile(
          m['uri'] as String,
          m['name'] as String,
          m['mime'] as String,
          (m['size'] as num?)?.toInt() ?? 0,
          DateTime.fromMillisecondsSinceEpoch((m['modified'] as num?)?.toInt() ?? 0),
          m['source'] as String? ?? 'wa',
        )).toList();
  }

  /// JPEG preview bytes and video length (ms; 0 for photos).
  Future<(Uint8List, int)?> statusThumb(StatusFile f, {int size = 360}) async {
    try {
      final m = Map<String, dynamic>.from(
          await _channel.invokeMethod('statusThumb', {'uri': f.uri, 'video': f.isVideo, 'size': size}));
      return (m['bytes'] as Uint8List, (m['duration'] as num?)?.toInt() ?? 0);
    } catch (_) {
      return null;
    }
  }

  /// Copies a status into the gallery; returns the saved file's URI.
  Future<String> saveStatus(StatusFile f) async {
    try {
      return (await _channel.invokeMethod<String>('statusSave', {'uri': f.uri, 'name': f.name, 'mime': f.mime}))!;
    } on PlatformException catch (e) {
      throw DownloadException('Could not save: ${e.message}');
    }
  }

  // ---------------------------------------------------------------- misc

  /// Returns the raw status: DONE, ALREADY_UP_TO_DATE, …
  Future<String> updateYtDlp({bool nightly = true}) async {
    try {
      return await _channel.invokeMethod<String>('update', {'channel': nightly ? 'nightly' : 'stable'}) ??
          'UNKNOWN';
    } on PlatformException catch (e) {
      throw DownloadException('Update failed: ${e.message}');
    }
  }

  /// The app's own version ("1.0.0").
  Future<String?> appVersion() async {
    try {
      return await _channel.invokeMethod<String>('appVersion');
    } catch (_) {
      return null;
    }
  }

  Future<String?> version() async {
    try {
      return await _channel.invokeMethod<String>('version');
    } catch (_) {
      return null;
    }
  }

  /// Closes the share popup.
  Future<void> finishActivity() => _channel.invokeMethod('finish');

  Future<void> _action(String method, String uri, String mime) async {
    try {
      await _channel.invokeMethod(method, {'uri': uri, 'mime': mime});
    } on PlatformException catch (e) {
      final msg = e.message ?? '';
      throw DownloadException(msg.contains('No Activity')
          ? 'No app on this phone can open this file.'
          : 'Could not open the file. It may have been deleted.');
    }
  }

  void _requireAndroid() {
    if (!isSupported) throw DownloadException('This only works on Android.');
  }

  /// Pulls the first http(s) link out of shared text like "Watch this! https://…".
  static String? extractUrl(String text) => findLink(text);

  static String friendlyError(String raw) {
    final key = errorKey(raw);
    if (key != null) return t(key);
    final errors = raw.split('\n').where((l) => l.contains('ERROR')).toList();
    final line = errors.isNotEmpty ? errors.last : raw.split('\n').first;
    return line.replaceFirst(RegExp(r'^.*?ERROR:\s*'), '').trim();
  }
}

/// yt-dlp couldn't read the page; the browser fallback may still work.
class YtDlpException extends DownloadException {
  YtDlpException(this.raw) : super(NativeBridge.friendlyError(raw));

  /// yt-dlp's own words.
  final String raw;
}
