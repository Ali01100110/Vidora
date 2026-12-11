/// Link checks and the app's error type. (Downloading itself now happens in
/// the Kotlin queue: see JobManager.kt.)
library;

/// Thrown for problems the user can act on (bad link, not a video, etc.).
class DownloadException implements Exception {
  DownloadException(this.message);
  final String message;
  @override
  String toString() => message;
}

class VideoDownloader {
  static const albumName = 'Vidora';

  static const _videoExtensions = {
    'mp4', 'm4v', 'mov', 'webm', 'mkv', '3gp', 'avi', 'mpg', 'mpeg', 'ts', 'flv', 'wmv',
  };

  /// Checks the text is an http(s) URL and returns it parsed.
  static Uri parseUrl(String input) {
    final text = input.trim();
    if (text.isEmpty) throw DownloadException('Paste a video link first.');
    final uri = Uri.tryParse(text);
    if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https') || uri.host.isEmpty) {
      throw DownloadException('That is not a valid http(s) link.');
    }
    return uri;
  }

  /// True when the URL itself names a video file (…/clip.mp4).
  static bool isDirectVideoLink(Uri uri) {
    final name = uri.path.split('/').last;
    final dot = name.lastIndexOf('.');
    return dot > 0 && _videoExtensions.contains(name.substring(dot + 1).toLowerCase());
  }
}
