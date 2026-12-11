/// Data types shared across the app: video info, quality choices, the
/// download queue, saved downloads, and the rules that turn settings into
/// yt-dlp options.
library;

import 'photo_extractor.dart';
import 'settings.dart';

export 'photo_extractor.dart' show PhotoItem;

enum OptionKind { video, mp3, m4a, original }

/// One row in the "choose quality" list.
class QualityOption {
  QualityOption({
    required this.kind,
    required this.label,
    this.labelKey,
    this.height,
    this.sizeBytes,
    this.h264 = true,
    this.sourceUrl,
    this.sizePlus = false,
    this.portrait = false,
    this.quick = false,
    this.formatId,
    this.sizeUrl,
  });

  /// Download exactly this format (one the site doesn't describe).
  final String? formatId;

  /// A direct address to measure the size from, when the site doesn't state it.
  final String? sizeUrl;

  /// A vertical video: "720p" is then its width, not its height.
  final bool portrait;

  /// Offered before the lookup finishes: yt-dlp picks the closest quality itself.
  final bool quick;

  final OptionKind kind;

  /// The size is a lower bound (some playlist videos are still being measured).
  final bool sizePlus;

  QualityOption withSize(int? size, {bool plus = false}) => QualityOption(
        kind: kind,
        label: label,
        labelKey: labelKey,
        height: height,
        sizeBytes: size,
        h264: h264,
        sourceUrl: sourceUrl,
        sizePlus: plus,
        portrait: portrait,
        quick: quick,
        formatId: formatId,
        sizeUrl: sizeUrl,
      );

  /// Shown as-is ("1080p", "MP3") unless [labelKey] names a translated label.
  final String label;
  final String? labelKey;
  final int? height;
  final int? sizeBytes; // estimate; null if the site doesn't say

  /// False when this height only exists as VP9/AV1, which some phones can't play.
  final bool h264;

  /// Set when the browser fallback found a direct file: download this instead of the page URL.
  final String? sourceUrl;

  bool get isAudio => kind == OptionKind.mp3 || kind == OptionKind.m4a;

  /// The format part of the yt-dlp command for this choice.
  List<List<String>> get formatOptions {
    // Regex match: YouTube reports H.264 as "avc1.*", TikTok and others as "h264".
    const avc = "[vcodec~='^(avc|h264)']";
    switch (kind) {
      case OptionKind.video:
        if (sourceUrl != null) return const []; // a single direct file: take it as-is
        if (formatId != null) {
          return [
            ['-f', '$formatId/b'],
          ];
        }
        if (quick) {
          // -S "res" is the shorter side, so it works for vertical videos too.
          final sort = height == null ? 'vcodec:h264,res,acodec:aac' : 'vcodec:h264,res:$height,acodec:aac';
          return [
            ['-f', 'bv*+ba/b'],
            ['-S', sort],
            ['--merge-output-format', 'mp4'],
          ];
        }
        final h = height == null ? '' : '[${portrait ? 'width' : 'height'}<=$height]';
        final format = h264
            ? 'bv*$h$avc+ba[ext=m4a]/bv*$h$avc+ba/b$h$avc/bv*$h+ba/b$h/b'
            : 'bv*$h+ba/b$h/b';
        return [
          ['-f', format],
          ['--merge-output-format', 'mp4'],
        ];
      case OptionKind.mp3:
        return [
          ['-f', 'ba/b'],
          ['-x'],
          ['--audio-format', 'mp3'],
          ['--audio-quality', '0'],
        ];
      case OptionKind.m4a:
        return [
          ['-f', 'ba[ext=m4a]/ba/b'],
          ['-x'],
          ['--audio-format', 'm4a'],
        ];
      case OptionKind.original:
        return const [];
    }
  }
}

/// Part of a video to download, in seconds.
class TrimRange {
  const TrimRange(this.start, this.end);
  final int start;
  final int end;

  /// yt-dlp --download-sections value.
  String get section => '*$start-$end';
  String get label => '${formatDuration(start)}–${formatDuration(end)}';
}

/// yt-dlp's extractor name as people know the site: "YoutubeTab" -> "Youtube".
String? siteName(String? extractor) =>
    extractor?.replaceAll(RegExp(r'(Tab|Playlist|Channel|User|Reel|Shorts?|:.*)$'), '');

/// Reads a typed time: "83", "1:23", "1:02:03" (also "1.23"). Null if not a time.
int? parseTime(String text) {
  final t = text.trim().replaceAll('.', ':').replaceAll('٫', ':');
  if (t.isEmpty) return null;
  final parts = t.split(':');
  if (parts.length > 3) return null;
  var total = 0;
  for (var i = 0; i < parts.length; i++) {
    final n = int.tryParse(parts[i].trim());
    if (n == null || n < 0) return null;
    if (i > 0 && n >= 60) return null; // minutes/seconds after the first part are 0–59
    total = total * 60 + n;
  }
  return total;
}

/// The full yt-dlp option list for [option], adding what the settings ask for,
/// plus the [subtitle] track picked for this download.
List<List<String>> buildYtDlpOptions(QualityOption option, AppSettings s, {TrimRange? trim, SubtitleTrack? subtitle}) {
  final opts = [...option.formatOptions];
  final isVideo = option.kind == OptionKind.video || option.kind == OptionKind.original;
  if (isVideo && subtitle != null && option.sourceUrl == null) {
    // Exactly one track: one request, so YouTube is far less likely to refuse (HTTP 429).
    opts.addAll([
      [subtitle.auto ? '--write-auto-subs' : '--write-subs'],
      ['--sub-langs', subtitle.code],
      // A clip gets the whole video's subtitles: the app shifts them to the cut
      // itself (ClipSubtitles.kt), so it needs them as a plain .srt file.
      if (trim != null) ['--convert-subs', 'srt'] else ['--embed-subs'],
    ]);
  }
  if (s.audioTags && option.kind == OptionKind.mp3) {
    opts.addAll([
      ['--embed-thumbnail'],
      ['--embed-metadata'],
    ]);
  }
  if (s.audioTags && option.kind == OptionKind.m4a) {
    opts.add(['--embed-metadata']);
  }
  if (trim != null) {
    opts.add(['--download-sections', trim.section]);
  }
  return opts;
}

/// The option matching the "Default quality" setting, or null for "ask".
/// Heights pick the closest H.264 option at or below the target.
QualityOption? preferredOption(List<QualityOption> options, String pref) {
  if (pref == 'ask' || options.isEmpty) return null;
  if (pref == 'mp3') return _first(options, (o) => o.kind == OptionKind.mp3);
  if (pref == 'm4a') return _first(options, (o) => o.kind == OptionKind.m4a);
  final video = options.where((o) => !o.isAudio).toList();
  if (video.isEmpty) return null;
  final playable = video.where((o) => o.h264).toList();
  final pool = playable.isNotEmpty ? playable : video;
  if (pref == 'best') return pool.first;
  final target = int.tryParse(pref);
  if (target == null) return null;
  for (final o in pool) {
    if (o.height == null) return o; // single "best" option on simple sites
    if (o.height! <= target) return o;
  }
  return pool.last; // everything is taller than the target: take the smallest
}

/// Rough size of [seconds] of YouTube video in [option] (H.264 + AAC), used for
/// playlists where exact sizes aren't known without a slow lookup per video.
int? estimateSize(QualityOption option, int seconds) {
  const videoKbps = {144: 110, 240: 250, 360: 450, 480: 800, 720: 1600, 1080: 3000};
  final int kbps;
  switch (option.kind) {
    case OptionKind.mp3:
      kbps = 190;
    case OptionKind.m4a:
      kbps = 130;
    case OptionKind.original:
      return null;
    case OptionKind.video:
      final h = option.height ?? 1080;
      final key = videoKbps.keys.lastWhere((k) => k <= h, orElse: () => 144);
      kbps = videoKbps[key]! + 130;
  }
  return kbps * 1000 ~/ 8 * seconds;
}

/// A single YouTube video link (not a playlist / channel page).
bool isYouTubeVideo(Uri u) {
  final host = u.host.toLowerCase().replaceFirst(RegExp(r'^(www|m|music)\.'), '');
  if (host == 'youtu.be') return u.pathSegments.isNotEmpty;
  if (host != 'youtube.com') return false;
  final p = u.pathSegments;
  if (p.isEmpty) return false;
  if (p.first == 'watch') return (u.queryParameters['v'] ?? '').isNotEmpty;
  return const {'shorts', 'live', 'embed'}.contains(p.first) && p.length >= 2;
}

/// A link that is certainly one video (not a profile or playlist), so it can be
/// queued right away without looking it up first.
bool isSingleVideoLink(Uri u) {
  if (isYouTubeVideo(u)) return true;
  final host = u.host.toLowerCase().replaceFirst(RegExp(r'^(www|m|mobile|web)\.'), '');
  final path = u.path;
  bool has(String pattern) => RegExp(pattern).hasMatch(path);
  switch (host) {
    case 'tiktok.com':
      return has(r'^/(@[^/]+/video|t)/\w+');
    case 'vm.tiktok.com' || 'vt.tiktok.com' || 'fb.watch':
      return path.length > 1;
    case 'instagram.com':
      return has(r'/(reel|reels|tv)/[\w-]+'); // /p/ can be photos
    case 'facebook.com':
      return has(r'^/(reel|share/[rv])/') || has(r'/videos/') || (path.startsWith('/watch') && u.queryParameters.containsKey('v'));
  }
  return false;
}

/// The choices offered instantly, before yt-dlp has looked at the link.
List<QualityOption> quickOptions() => [
      QualityOption(kind: OptionKind.video, label: 'Best quality', labelKey: 'opt_best', quick: true),
      QualityOption(kind: OptionKind.video, label: '720p', height: 720, quick: true),
      QualityOption(kind: OptionKind.video, label: '480p', height: 480, quick: true),
      QualityOption(kind: OptionKind.mp3, label: 'MP3', quick: true),
      QualityOption(kind: OptionKind.m4a, label: 'M4A', quick: true),
    ];

/// The quick choice matching the "Default quality" setting, or null for "ask".
QualityOption? quickPreferred(String pref) {
  final all = quickOptions();
  return switch (pref) {
    'ask' => null,
    'best' => all.first,
    'mp3' => all[3],
    'm4a' => all[4],
    _ => QualityOption(kind: OptionKind.video, label: '${pref}p', height: int.tryParse(pref), quick: true),
  };
}

/// Which translated message explains a yt-dlp error; null to show it as it is.
String? errorKey(String raw) {
  final m = raw.toLowerCase();
  bool has(List<String> parts) => parts.any(m.contains);
  if (has(['no space left', 'enospc'])) return 'err_storage';
  if (m.contains('unsupported url') && m.contains('/photo/')) return 'err_photo';
  if (has(['no video could be found', 'no video found', 'there is no video'])) return 'err_no_video';
  if (has(['private video', 'is private', 'private account'])) return 'err_private';
  if (has([
    'log in', 'logged-in', 'login required', 'sign in', 'cookies', 'authentication', 'empty media response',
    'age-restricted', 'confirm your age',
  ])) {
    return 'needs_login';
  }
  if (has(['not available in your country', 'geo restrict', 'geo-restrict'])) return 'err_region';
  if (has(['video unavailable', 'removed', 'does not exist', 'http error 404', 'not found'])) return 'err_gone';
  if (m.contains('unsupported url')) return 'err_unsupported';
  if (has(['http error 403', 'http error 429', 'rate-limit', 'rate limit', 'ip address is blocked'])) return 'err_blocked';
  if (has([
    'timed out', 'connection reset', 'connection aborted', 'unable to download', 'name resolution',
    'unable to resolve', 'no address associated', 'network is unreachable', 'remote end closed',
  ])) {
    return 'err_network';
  }
  return null;
}

/// The first link in shared text such as "Watch this! https://…", also when the
/// "https://" is missing ("vm.tiktok.com/abc").
String? findLink(String text) {
  var link = RegExp(r'https?://[^\s<>"]+', caseSensitive: false).firstMatch(text)?.group(0);
  if (link == null) {
    final bare = RegExp(
      r'(?<![\w@.])((?:www\.|m\.|vm\.|vt\.)?(?:youtube\.com|youtu\.be|tiktok\.com|instagram\.com|facebook\.com|fb\.watch|x\.com|twitter\.com)/[^\s<>"]+)',
      caseSensitive: false,
    ).firstMatch(text)?.group(1);
    if (bare != null) link = 'https://$bare';
  }
  // Punctuation that belongs to the sentence, not the link.
  return link?.replaceFirst(RegExp(r'[.,;:!?)\]}»…،。]+$'), '');
}

T? _first<T>(Iterable<T> items, bool Function(T) test) {
  for (final i in items) {
    if (test(i)) return i;
  }
  return null;
}

/// A subtitle language a video offers. [auto] = YouTube's automatic captions.
class SubtitleTrack {
  const SubtitleTrack(this.code, this.name, {this.auto = false});
  final String code; // yt-dlp key, e.g. "en", "ar", "en-orig"
  final String name;
  final bool auto;

  /// Base language ("en-US" → "en", "en-orig" → "en").
  String get lang => code.split(RegExp('[-_]')).first.toLowerCase();

  @override
  bool operator ==(Object other) => other is SubtitleTrack && other.code == code && other.auto == auto;
  @override
  int get hashCode => Object.hash(code, auto);

  /// Real subtitles first; of the automatic ones only the spoken language
  /// (and [extraLangs], e.g. the app language) — not 100+ machine translations.
  static List<SubtitleTrack> fromYtDlp(Map<String, dynamic> j, {Set<String> extraLangs = const {}}) {
    String nameOf(String code, dynamic formats) {
      if (formats is List && formats.isNotEmpty && formats.first is Map) {
        final n = (formats.first as Map)['name'];
        if (n is String && n.trim().isNotEmpty) return n.trim();
      }
      return code;
    }

    final out = <SubtitleTrack>[];
    final manual = j['subtitles'];
    if (manual is Map) {
      manual.forEach((k, v) {
        if (k is String && k != 'live_chat') out.add(SubtitleTrack(k, nameOf(k, v)));
      });
    }
    final auto = j['automatic_captions'];
    if (auto is Map) {
      final spoken = (j['language'] as String?)?.split('-').first.toLowerCase();
      final have = out.map((t) => t.lang).toSet();
      final wanted = {?spoken, ...extraLangs};
      auto.forEach((k, v) {
        if (k is! String) return;
        final base = k.split('-').first.toLowerCase();
        final isOriginal = k.endsWith('-orig');
        // "xx-orig" is the spoken language; plain "xx" duplicates it, so skip those when -orig exists.
        if (isOriginal || (wanted.contains(base) && !have.contains(base) && !auto.containsKey('$base-orig'))) {
          if (have.add(base)) out.add(SubtitleTrack(k, nameOf(k, v).replaceAll(' (Original)', ''), auto: true));
        }
      });
    }
    return out;
  }
}

/// One video in a playlist or channel.
class PlaylistEntry {
  PlaylistEntry({required this.url, required this.title, this.durationSeconds, this.thumbnail});
  final String url;
  final String title;
  final int? durationSeconds;
  final String? thumbnail;
}

/// What yt-dlp tells us about a link before downloading.
class MediaInfo {
  MediaInfo({
    required this.url,
    required this.title,
    required this.options,
    this.thumbnail,
    this.durationSeconds,
    this.uploader,
    this.site,
    this.direct = false,
    this.infoJsonPath,
    this.viaBrowser = false,
    this.entries = const [],
    this.subtitles = const [],
    this.language,
    this.photos = const [],
  });

  /// Pictures of a photo post; empty for videos.
  final List<PhotoItem> photos;

  /// Spoken language yt-dlp reports ("en"), if any.
  final String? language;

  /// Subtitle languages this video offers (empty = none).
  final List<SubtitleTrack> subtitles;

  final String url;
  final String title;
  final String? thumbnail;
  final int? durationSeconds;
  final String? uploader;
  final String? site;
  final List<QualityOption> options;

  /// A plain file link (…/clip.mp4).
  final bool direct;

  /// yt-dlp's saved JSON; passed back with --load-info-json to skip re-extraction.
  final String? infoJsonPath;

  /// Found by loading the page in a hidden browser (yt-dlp couldn't get it).
  final bool viaBrowser;

  /// Videos in a playlist/channel; empty for a single video.
  final List<PlaylistEntry> entries;
  bool get isPlaylist => entries.isNotEmpty;

  /// Can be trimmed: a single yt-dlp video with a known length.
  bool get canTrim => !direct && !viaBrowser && !isPlaylist && photos.isEmpty && (durationSeconds ?? 0) > 1;

  /// Builds the quality list (or playlist) from yt-dlp's `-J` JSON.
  factory MediaInfo.fromYtDlp(String url, Map<String, dynamic> j, {String? infoJsonPath}) {
    final type = j['_type'] as String?;
    if (type == 'playlist' || type == 'multi_video') return _playlist(url, j);

    final duration = (j['duration'] as num?)?.round();
    final formats = ((j['formats'] as List?) ?? const [])
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .where((f) => f['ext'] != 'mhtml') // storyboard images
        .toList();

    int? sizeOf(Map<String, dynamic> f) {
      final s = (f['filesize'] as num?) ?? (f['filesize_approx'] as num?);
      if (s != null) return s.toInt();
      final tbr = f['tbr'] as num?; // kbit/s
      if (tbr != null && duration != null) return (tbr * 1000 / 8 * duration).round();
      return null;
    }

    bool hasVideo(Map<String, dynamic> f) => f['vcodec'] != 'none' && f['height'] != null;
    bool hasAudio(Map<String, dynamic> f) {
      final a = f['acodec'] as String?;
      return a != null && a != 'none';
    }

    bool isH264(Map<String, dynamic> f) {
      final v = (f['vcodec'] as String? ?? '').toLowerCase();
      return v.startsWith('avc') || v.startsWith('h264');
    }

    double rate(Map<String, dynamic> f) => ((f['tbr'] ?? f['abr'] ?? 0) as num).toDouble();

    final audioOnly = formats.where((f) => !hasVideo(f) && hasAudio(f)).toList()
      ..sort((a, b) => rate(b).compareTo(rate(a)));
    final bestAudio = audioOnly.isEmpty ? null : audioOnly.first;
    final audioSize = bestAudio == null ? null : sizeOf(bestAudio);
    final m4a = audioOnly.where((f) => f['ext'] == 'm4a').toList();
    final m4aSize = m4a.isEmpty ? audioSize : sizeOf(m4a.first);

    // Quality is named by the shorter side: a 720×1280 TikTok is "720p".
    var portrait = false;
    int shortSide(Map<String, dynamic> f) {
      final h = (f['height'] as num).toInt();
      final w = (f['width'] as num?)?.toInt() ?? 0;
      if (w > 0 && w < h) {
        portrait = true;
        return w;
      }
      return h;
    }

    final byHeight = <int, List<Map<String, dynamic>>>{};
    for (final f in formats.where(hasVideo)) {
      byHeight.putIfAbsent(shortSide(f), () => []).add(f);
    }
    final heights = byHeight.keys.where((h) => h >= 144).toList()..sort((a, b) => b.compareTo(a));

    final options = <QualityOption>[];
    for (final h in heights) {
      final list = byHeight[h]!;
      final h264 = list.where(isH264).toList();
      final pool = (h264.isNotEmpty ? h264 : list)..sort((a, b) => rate(b).compareTo(rate(a)));
      final pick = pool.first;
      var size = sizeOf(pick);
      if (size != null && !hasAudio(pick) && audioSize != null) size += audioSize;
      options.add(QualityOption(
        kind: OptionKind.video,
        label: _heightLabel(h),
        height: h,
        sizeBytes: size,
        h264: h264.isNotEmpty,
        portrait: portrait,
      ));
    }

    if (j['extractor_key'] == 'Instagram' && options.isNotEmpty) {
      final plain = formats.where((f) =>
          f['ext'] == 'mp4' && f['vcodec'] == null && f['height'] == null && '${f['url']}'.startsWith('https'));
      if (plain.isNotEmpty) {
        // It matches the largest listed size.
        final top = options.first;
        options[0] = QualityOption(
          kind: OptionKind.video,
          label: top.label,
          height: top.height,
          portrait: top.portrait,
          formatId: '${plain.first['format_id']}',
          sizeUrl: '${plain.first['url']}',
        );
      }
    }

    if (options.isEmpty) {
      options.add(QualityOption(kind: OptionKind.video, label: 'Best quality', labelKey: 'opt_best'));
    }

    if (bestAudio != null || formats.any(hasAudio) || formats.isEmpty) {
      options.add(QualityOption(
        kind: OptionKind.mp3,
        label: 'MP3',
        sizeBytes: duration == null ? null : duration * 190 * 1000 ~/ 8,
      ));
      options.add(QualityOption(kind: OptionKind.m4a, label: 'M4A', sizeBytes: m4aSize));
    }

    return MediaInfo(
      url: url,
      title: (j['title'] as String?)?.trim().isNotEmpty == true ? j['title'] : 'Video',
      thumbnail: j['thumbnail'] as String?,
      durationSeconds: duration,
      uploader: j['uploader'] as String? ?? j['channel'] as String?,
      site: siteName(j['extractor_key'] as String? ?? j['extractor'] as String?),
      options: options,
      infoJsonPath: infoJsonPath,
      subtitles: SubtitleTrack.fromYtDlp(j, extraLangs: {'en', 'ar'}),
      language: (j['language'] as String?)?.split('-').first.toLowerCase(),
    );
  }

  static MediaInfo _playlist(String url, Map<String, dynamic> j) {
    final entries = <PlaylistEntry>[];
    for (final e in ((j['entries'] as List?) ?? const []).whereType<Map>()) {
      final m = Map<String, dynamic>.from(e);
      // Channel home pages list their tabs (Videos, Shorts…) as nested playlists: skip those.
      final ie = m['ie_key'] as String? ?? '';
      final link = (m['url'] ?? m['webpage_url']) as String?;
      if (link == null || ie.endsWith('Tab') || link.contains('/playlist?')) continue;
      final thumbs = (m['thumbnails'] as List?)?.whereType<Map>().toList() ?? const [];
      entries.add(PlaylistEntry(
        url: link.startsWith('http') ? link : 'https://www.youtube.com/watch?v=$link',
        title: (m['title'] as String?) ?? 'Video ${entries.length + 1}',
        durationSeconds: (m['duration'] as num?)?.round(),
        thumbnail: thumbs.isEmpty ? m['thumbnail'] as String? : thumbs.last['url'] as String?,
      ));
    }
    return MediaInfo(
      url: url,
      title: (j['title'] as String?) ?? 'Playlist',
      uploader: j['uploader'] as String? ?? j['channel'] as String?,
      site: siteName(j['extractor_key'] as String?),
      thumbnail: entries.isEmpty ? null : entries.first.thumbnail,
      entries: entries,
      options: playlistOptions(),
    );
  }

  /// Per-video formats aren't known for a playlist, so offer caps that work on any video.
  static List<QualityOption> playlistOptions() => [
        QualityOption(kind: OptionKind.video, label: 'Best quality', labelKey: 'opt_best'),
        for (final h in [1080, 720, 480, 360]) QualityOption(kind: OptionKind.video, label: '${h}p', height: h),
        QualityOption(kind: OptionKind.mp3, label: 'MP3'),
        QualityOption(kind: OptionKind.m4a, label: 'M4A'),
      ];

  static String _heightLabel(int h) => switch (h) {
        >= 4320 => '8K',
        >= 2160 => '4K',
        >= 1440 => '1440p',
        _ => '${h}p',
      };
}

/// A download in the Kotlin queue (snapshot pushed over the channel).
class JobInfo {
  JobInfo({
    required this.id,
    required this.title,
    required this.state,
    required this.progress,
    this.thumbnail,
    this.quality = '',
    this.audio = false,
    this.eta = -1,
    this.error,
    this.uri,
    this.mime,
  });

  final String id;
  final String title;
  final String? thumbnail;
  final String quality;
  final bool audio;

  /// queued, waiting_wifi, running, saving, paused, done, failed, cancelled
  final String state;
  final double progress; // 0–100
  final int eta;
  final String? error;
  final String? uri;
  final String? mime;

  bool get isActive => const {'queued', 'waiting_wifi', 'running', 'saving'}.contains(state);
  bool get canPause => const {'queued', 'waiting_wifi', 'running'}.contains(state);
  bool get canResume => state == 'paused' || state == 'failed';

  factory JobInfo.fromMap(Map m) => JobInfo(
        id: m['id'] as String,
        title: m['title'] as String? ?? 'Video',
        thumbnail: m['thumbnail'] as String?,
        quality: m['quality'] as String? ?? '',
        audio: m['audio'] as bool? ?? false,
        state: m['state'] as String? ?? 'queued',
        progress: (m['progress'] as num?)?.toDouble() ?? 0,
        eta: (m['eta'] as num?)?.toInt() ?? -1,
        error: m['error'] as String?,
        uri: m['uri'] as String?,
        mime: m['mime'] as String?,
      );
}

/// A finished download saved on the phone.
class SavedItem {
  SavedItem({
    required this.id,
    required this.title,
    required this.uri,
    required this.mime,
    required this.quality,
    required this.sizeBytes,
    required this.createdAt,
    required this.sourceUrl,
    this.thumbnail,
    this.isAudio = false,
  });

  final String id;
  final String title;
  final String uri; // content:// on Android
  final String mime;
  final String quality;
  final int sizeBytes;
  final DateTime createdAt;
  final String sourceUrl;
  final String? thumbnail;
  final bool isAudio;

  bool get isImage => mime.startsWith('image/');

  /// "youtube", "instagram", … from the source link (empty if unknown).
  String get site {
    final host = Uri.tryParse(sourceUrl)?.host.toLowerCase() ?? '';
    if (host.isEmpty) return '';
    final parts = host.replaceFirst(RegExp(r'^(www|m|vm|vt)\.'), '').split('.');
    if (parts.first == 'youtu') return 'youtube';
    if (parts.first == 'fb') return 'facebook';
    return parts.length >= 2 ? parts[parts.length - 2] : parts.first;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'uri': uri,
        'mime': mime,
        'quality': quality,
        'size': sizeBytes,
        'created': createdAt.toIso8601String(),
        'source': sourceUrl,
        'thumb': thumbnail,
        'audio': isAudio,
      };

  factory SavedItem.fromJson(Map<String, dynamic> j) => SavedItem(
        id: j['id'].toString(),
        title: j['title'] as String? ?? 'Video',
        uri: j['uri'] as String,
        mime: j['mime'] as String? ?? 'video/mp4',
        quality: j['quality'] as String? ?? '',
        sizeBytes: (j['size'] as num?)?.toInt() ?? 0,
        createdAt: DateTime.tryParse(j['created'] as String? ?? '') ?? DateTime.now(),
        sourceUrl: j['source'] as String? ?? '',
        thumbnail: j['thumb'] as String?,
        isAudio: j['audio'] as bool? ?? false,
      );
}

enum LibraryType { all, video, audio, photo }

enum LibrarySort { newest, oldest, largest, name }

/// Search, type filter and sort for My downloads.
List<SavedItem> filterLibrary(
  List<SavedItem> items, {
  String query = '',
  LibraryType type = LibraryType.all,
  LibrarySort sort = LibrarySort.newest,
}) {
  final q = query.trim().toLowerCase();
  final out = items.where((i) {
    if (type == LibraryType.video && (i.isAudio || i.isImage)) return false;
    if (type == LibraryType.photo && !i.isImage) return false;
    if (type == LibraryType.audio && !i.isAudio) return false;
    if (q.isEmpty) return true;
    return i.title.toLowerCase().contains(q) || i.site.contains(q) || i.quality.toLowerCase().contains(q);
  }).toList();
  switch (sort) {
    case LibrarySort.newest:
      out.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    case LibrarySort.oldest:
      out.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    case LibrarySort.largest:
      out.sort((a, b) => b.sizeBytes.compareTo(a.sizeBytes));
    case LibrarySort.name:
      out.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
  }
  return out;
}

String mimeForExtension(String ext) => switch (ext.toLowerCase()) {
      'mp4' || 'm4v' => 'video/mp4',
      'mov' => 'video/quicktime',
      'webm' => 'video/webm',
      'mkv' => 'video/x-matroska',
      '3gp' => 'video/3gpp',
      'avi' => 'video/x-msvideo',
      'mp3' => 'audio/mpeg',
      'm4a' || 'aac' => 'audio/mp4',
      'opus' || 'ogg' => 'audio/ogg',
      'wav' => 'audio/wav',
      _ => 'application/octet-stream',
    };

/// Wraps text in a left-to-right isolate so "4.4 MB" doesn't flip inside Arabic text.
String ltr(String s) => '\u2066$s\u2069';

String formatBytes(int b) => ltr(_bytes(b));

String _bytes(int b) {
  if (b < 1024) return '$b B';
  if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
  if (b < 1024 * 1024 * 1024) return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
  return '${(b / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

String formatDuration(int s) {
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = s % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return ltr(h > 0 ? '$h:${two(m)}:${two(sec)}' : '$m:${two(sec)}');
}
