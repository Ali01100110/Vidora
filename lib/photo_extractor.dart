/// Finds the pictures in a post. yt-dlp only handles video, so photo posts are
/// read from the public pages the sites show to logged-out visitors.
library;

import 'dart:convert';
import 'dart:io';

/// One picture (or a video inside a mixed photo post).
class PhotoItem {
  const PhotoItem(this.url, {this.isVideo = false, this.thumbnail});
  final String url;
  final bool isVideo;
  final String? thumbnail;
}

class PhotoPost {
  const PhotoPost(this.title, this.items);
  final String title;
  final List<PhotoItem> items;
}

const _browser =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0 Safari/537.36';

String _host(Uri u) => u.host.toLowerCase().replaceFirst(RegExp(r'^(www|m|mobile)\.'), '');

/// Instagram and TikTok photo posts: try these before asking yt-dlp.
bool isPhotoPostLink(Uri u) {
  final h = _host(u);
  if (h == 'instagram.com') return RegExp(r'/p/[\w-]+').hasMatch(u.path);
  if (h == 'tiktok.com') return u.path.contains('/photo/');
  return false;
}

/// Sites where a post may turn out to be a picture: try after yt-dlp fails.
bool mayBePhotoLink(Uri u) {
  final h = _host(u);
  if (isPhotoPostLink(u)) return true;
  if ((h == 'x.com' || h == 'twitter.com') && u.path.contains('/status/')) return true;
  if (h.startsWith('pinterest.') || h == 'pin.it') return true;
  if (h == 'threads.net' || h == 'threads.com') return u.path.contains('/post/');
  if (h == 'facebook.com') return u.path.contains('/photo') || u.path.startsWith('/share/p/');
  return false;
}

/// Short links hide whether the post is a video or photos.
bool isShortLink(Uri u) {
  final h = _host(u);
  return h == 'vm.tiktok.com' || h == 'vt.tiktok.com' || h == 'pin.it' || (h == 'tiktok.com' && u.path.startsWith('/t/'));
}

/// Where a short link leads; the link itself if that can't be found out.
Future<String> resolveLink(String url) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
  try {
    var current = Uri.parse(url);
    for (var i = 0; i < 4 && isShortLink(current); i++) {
      final req = await client.getUrl(current);
      req.followRedirects = false;
      req.headers.set(HttpHeaders.userAgentHeader, _browser);
      final res = await req.close().timeout(const Duration(seconds: 6));
      final next = res.headers.value(HttpHeaders.locationHeader);
      await res.drain<void>();
      if (next == null) break;
      final to = current.resolve(next);
      // An expired link goes to the home page: keep the original for the error message.
      if (to.pathSegments.where((s) => s.isNotEmpty).isEmpty) break;
      current = to;
    }
    return current.toString();
  } catch (_) {
    return url;
  } finally {
    client.close(force: true);
  }
}

/// Instagram's embed page only comes with a bare identity; a full browser one gets the app page.
Future<String?> _get(String url, {String ua = 'Mozilla/5.0'}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final req = await client.getUrl(Uri.parse(url));
    req.headers.set(HttpHeaders.userAgentHeader, ua);
    req.headers.set(HttpHeaders.acceptLanguageHeader, 'en');
    final res = await req.close().timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) return null;
    return await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 15));
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

/// The pictures of the post at [url], or null if none were found.
Future<PhotoPost?> fetchPhotos(String url) async {
  final u = Uri.parse(url);
  final h = _host(u);
  try {
    if (h == 'instagram.com') {
      final code = RegExp(r'/(?:p|reel|tv)/([\w-]+)').firstMatch(u.path)?.group(1);
      if (code == null) return null;
      final page = await _get('https://www.instagram.com/p/$code/embed/captioned/');
      return page == null ? null : parseInstagramEmbed(page);
    }
    if (h == 'tiktok.com') {
      // The web page only carries the post's data under the /video/ address.
      final page = await _get(url.replaceFirst('/photo/', '/video/'), ua: _browser);
      return page == null ? null : parseTikTokPage(page);
    }
    if (h == 'x.com' || h == 'twitter.com') {
      final id = RegExp(r'/status/(\d+)').firstMatch(u.path)?.group(1);
      if (id == null) return null;
      final json = await _get('https://cdn.syndication.twimg.com/tweet-result?id=$id&token=a');
      return json == null ? null : parseTweet(json);
    }
    final page = await _get(url);
    return page == null ? null : parseOpenGraph(page);
  } catch (_) {
    return null; // the page changed shape: treat as "no pictures"
  }
}

String _unescapeHtml(String s) => s
    .replaceAll('&amp;', '&')
    .replaceAll('&quot;', '"')
    .replaceAll('&#064;', '@')
    .replaceAll('&#39;', "'")
    .replaceAll('&#x27;', "'");

PhotoPost? parseInstagramEmbed(String html) {
  final author = RegExp(r'alt="Instagram post shared by (?:&#064;|@)([\w.]+)').firstMatch(html)?.group(1);
  final title = author == null ? 'Instagram' : 'Instagram @$author';

  // Newer pages carry the whole post as a JSON string inside a script.
  final packed = RegExp(r'"contextJSON":("(?:\\.|[^"\\])*")').firstMatch(html)?.group(1);
  if (packed != null) {
    final decoded = jsonDecode(jsonDecode(packed) as String);
    final media = decoded?['gql_data']?['shortcode_media'];
    if (media is Map) {
      final edges = media['edge_sidecar_to_children']?['edges'] as List?;
      final nodes = edges == null ? [media] : [for (final e in edges) e['node']];
      final items = <PhotoItem>[];
      for (final n in nodes.whereType<Map>()) {
        final picture = n['display_url'] as String?;
        final video = n['video_url'] as String?;
        if (n['is_video'] == true) {
          if (video != null) items.add(PhotoItem(video, isVideo: true, thumbnail: picture));
        } else if (picture != null) {
          items.add(PhotoItem(picture, thumbnail: picture));
        }
      }
      if (items.isNotEmpty) return PhotoPost(title, items);
    }
  }

  // Single photo: it's simply the picture on the page.
  final img = RegExp(r'class="EmbeddedMediaImage"[^>]*?\ssrc="([^"]+)"').firstMatch(html)?.group(1);
  if (img == null || html.contains('data-media-type="GraphVideo"')) return null;
  final link = _unescapeHtml(img);
  return PhotoPost(title, [PhotoItem(link, thumbnail: link)]);
}

PhotoPost? parseTikTokPage(String html) {
  final raw = RegExp(r'<script id="__UNIVERSAL_DATA_FOR_REHYDRATION__"[^>]*>(.*?)</script>', dotAll: true)
      .firstMatch(html)
      ?.group(1);
  if (raw == null) return null;
  final item = jsonDecode(raw)?['__DEFAULT_SCOPE__']?['webapp.video-detail']?['itemInfo']?['itemStruct'];
  final images = item?['imagePost']?['images'] as List?;
  if (images == null) return null;
  final items = <PhotoItem>[
    for (final i in images)
      if ((i?['imageURL']?['urlList'] as List?)?.isNotEmpty ?? false)
        PhotoItem(i['imageURL']['urlList'][0] as String, thumbnail: i['imageURL']['urlList'][0] as String),
  ];
  if (items.isEmpty) return null;
  final author = item['author']?['uniqueId'];
  return PhotoPost(author == null ? 'TikTok' : 'TikTok @$author', items);
}

PhotoPost? parseTweet(String json) {
  final j = jsonDecode(json) as Map<String, dynamic>;
  final items = <PhotoItem>[
    for (final m in (j['mediaDetails'] as List?) ?? const [])
      if (m['type'] == 'photo' && m['media_url_https'] != null)
        PhotoItem('${m['media_url_https']}?name=orig', thumbnail: '${m['media_url_https']}?name=small'),
  ];
  if (items.isEmpty) return null;
  final name = j['user']?['screen_name'];
  return PhotoPost(name == null ? 'X' : 'X @$name', items);
}

PhotoPost? parseOpenGraph(String html) {
  String? meta(String property) {
    final tag = RegExp('<meta[^>]+(?:property|name)="$property"[^>]*>').firstMatch(html)?.group(0);
    final value = tag == null ? null : RegExp(r'content="([^"]*)"').firstMatch(tag)?.group(1);
    return value == null ? null : _unescapeHtml(value);
  }

  // A page with a video must not be offered as its cover picture.
  if (meta('og:video') != null || meta('og:video:url') != null) return null;
  var img = meta('og:image');
  if (img == null || !img.startsWith('http')) return null;
  img = img.replaceFirst(RegExp(r'i\.pinimg\.com/\d+x/'), 'i.pinimg.com/originals/');
  return PhotoPost(meta('og:title') ?? 'Photo', [PhotoItem(img, thumbnail: img)]);
}
