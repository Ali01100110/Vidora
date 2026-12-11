import 'dart:convert';

import 'models.dart';

/// A video file link found inside a web page.
class FoundVideo {
  FoundVideo(this.url, this.label, {this.maybeNoAudio = false});
  final String url;
  final String label;

  /// Captured from a streaming request: may be video-only.
  final bool maybeNoAudio;
}

/// Turns what the hidden browser saw (page HTML, <video> tags, .mp4 requests)
/// into download options — how "sniffer" apps like Snaptube get public
/// Instagram/Facebook videos without logging in.
class WebExtractor {
  /// [pageJson] is the JSON string returned by the page script in MainActivity.
  static MediaInfo? parse({
    required String pageUrl,
    required String? pageJson,
    required List<String> mediaRequests,
  }) {
    var html = '';
    var title = '';
    var videoTags = <String>[];
    if (pageJson != null && pageJson != 'null') {
      try {
        // evaluateJavascript double-encodes: a JSON string containing our JSON.
        var decoded = jsonDecode(pageJson);
        if (decoded is String) decoded = jsonDecode(decoded);
        if (decoded is Map) {
          html = decoded['html'] as String? ?? '';
          title = decoded['title'] as String? ?? '';
          videoTags = ((decoded['videos'] as List?) ?? const []).cast<String>();
        }
      } catch (_) {}
    }

    final found = findVideos(html: html, videoTags: videoTags, mediaRequests: mediaRequests);
    if (found.isEmpty) return null;

    final ogTitle = _meta(html, 'og:title') ?? _meta(html, 'twitter:title');
    final cleanTitle = _cleanTitle(ogTitle ?? title);
    final thumb = _meta(html, 'og:image') ?? _meta(html, 'twitter:image');
    final best = found.first.url;

    return MediaInfo(
      url: pageUrl,
      title: cleanTitle.isEmpty ? 'Video' : cleanTitle,
      thumbnail: thumb,
      site: _site(pageUrl),
      viaBrowser: true,
      options: [
        for (final f in found)
          QualityOption(
            kind: OptionKind.video,
            label: f.maybeNoAudio ? '${f.label} (may have no sound)' : f.label,
            sourceUrl: f.url,
          ),
        QualityOption(kind: OptionKind.mp3, label: 'MP3', sourceUrl: best),
        QualityOption(kind: OptionKind.m4a, label: 'M4A', sourceUrl: best),
      ],
    );
  }

  /// Best first. Exposed for tests.
  static List<FoundVideo> findVideos({
    required String html,
    List<String> videoTags = const [],
    List<String> mediaRequests = const [],
  }) {
    final out = <FoundVideo>[];
    final seen = <String>{};
    void add(String? url, String label, {bool maybeNoAudio = false}) {
      if (url == null || url.isEmpty || !url.startsWith('http')) return;
      final key = url.split('?').first;
      if (seen.add(key)) out.add(FoundVideo(url, label, maybeNoAudio: maybeNoAudio));
    }

    // Facebook: progressive MP4s (video + audio) embedded in the page's JSON.
    add(_jsonString(html, 'browser_native_hd_url'), 'HD');
    add(_jsonString(html, 'playable_url_quality_hd'), 'HD');
    add(_jsonString(html, 'browser_native_sd_url'), 'SD');
    add(_jsonString(html, 'playable_url'), 'SD');

    // Instagram: "video_versions":[{"width":..,"url":"…"}], highest quality first.
    final versions = RegExp(r'"video_versions"\s*:\s*\[\s*\{[^\]]*?"url"\s*:\s*"((?:[^"\\]|\\.)*)"')
        .firstMatch(html);
    add(_unescape(versions?.group(1)), 'Best');
    add(_jsonString(html, 'video_url'), 'Best');

    // Standard tags most sites set for sharing.
    add(_meta(html, 'og:video:secure_url'), 'Video');
    add(_meta(html, 'og:video:url'), 'Video');
    add(_meta(html, 'og:video'), 'Video');

    for (final src in videoTags) {
      if (!src.startsWith('blob:')) add(src, 'Video');
    }

    // Last resort: .mp4 requests the page made. Streaming players ask for byte
    // ranges, so drop those parameters to get the whole file.
    if (out.isEmpty) {
      for (final req in mediaRequests) {
        final uri = Uri.tryParse(req);
        if (uri == null) continue;
        final params = Map.of(uri.queryParameters)
          ..remove('bytestart')
          ..remove('byteend');
        add(uri.replace(queryParameters: params.isEmpty ? null : params).toString(), 'Video',
            maybeNoAudio: true);
      }
    }
    return out;
  }

  static String? _jsonString(String html, String key) {
    final m = RegExp('"${RegExp.escape(key)}"\\s*:\\s*"((?:[^"\\\\]|\\\\.)*)"').firstMatch(html);
    return _unescape(m?.group(1));
  }

  /// Decodes a JSON string body: \/ → /, & → &, etc.
  static String? _unescape(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      return jsonDecode('"$raw"') as String;
    } catch (_) {
      return raw.replaceAll(r'\/', '/');
    }
  }

  static String? _meta(String html, String property) {
    final p = RegExp.escape(property);
    final m = RegExp('<meta[^>]+(?:property|name)="$p"[^>]+content="([^"]*)"', caseSensitive: false)
            .firstMatch(html) ??
        RegExp('<meta[^>]+content="([^"]*)"[^>]+(?:property|name)="$p"', caseSensitive: false)
            .firstMatch(html);
    final v = m?.group(1);
    return v == null || v.isEmpty ? null : _htmlEntities(v);
  }

  static String _htmlEntities(String s) => s
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#039;', "'")
      .replaceAll('&#39;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>');

  static String _cleanTitle(String t) => t
      .replaceAll(RegExp(r'\s*[|•·-]\s*(Instagram|Facebook)\s*$', caseSensitive: false), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static String? _site(String url) {
    final host = Uri.tryParse(url)?.host ?? '';
    if (host.contains('instagram')) return 'Instagram';
    if (host.contains('facebook') || host.contains('fb.watch')) return 'Facebook';
    return host.isEmpty ? null : host.replaceFirst('www.', '');
  }
}
