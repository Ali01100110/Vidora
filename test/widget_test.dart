import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:save_videos/photo_extractor.dart';
import 'package:save_videos/app_controller.dart';
import 'package:save_videos/l10n.dart';
import 'package:save_videos/main.dart';
import 'package:save_videos/models.dart';
import 'package:save_videos/native_bridge.dart';
import 'package:save_videos/settings.dart';
import 'package:save_videos/video_downloader.dart';
import 'package:save_videos/web_extractor.dart';

void main() {
  testWidgets('shows link field and tabs', (tester) async {
    await tester.pumpWidget(SaveVideosApp(controller: AppController()));
    expect(find.text('Video link'), findsOneWidget);
    expect(find.text('Get video'), findsOneWidget);
    expect(find.text('My downloads'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2)); // let the startup clipboard check finish
  });

  test('parseUrl validates links', () {
    expect(VideoDownloader.parseUrl(' https://x.com/a.mp4 ').host, 'x.com');
    expect(() => VideoDownloader.parseUrl('ftp://x.com/a.mp4'), throwsA(isA<DownloadException>()));
    expect(() => VideoDownloader.parseUrl('not a url'), throwsA(isA<DownloadException>()));
  });

  test('routes direct files vs platform pages', () {
    expect(VideoDownloader.isDirectVideoLink(Uri.parse('https://x.com/a/clip.MP4')), isTrue);
    expect(VideoDownloader.isDirectVideoLink(Uri.parse('https://youtube.com/watch?v=abc')), isFalse);
  });

  test('extracts link from shared text', () {
    expect(NativeBridge.extractUrl('Look! https://vm.tiktok.com/ZM123/ lol'), 'https://vm.tiktok.com/ZM123/');
    expect(NativeBridge.extractUrl('no link here'), isNull);
  });

  group('quality options from yt-dlp JSON', () {
    // Trimmed-down shape of real YouTube `-J` output.
    final json = <String, dynamic>{
      'title': 'Test video',
      'duration': 100,
      'thumbnail': 'https://i.ytimg.com/x.jpg',
      'extractor_key': 'Youtube',
      'formats': [
        {'format_id': 'sb0', 'ext': 'mhtml', 'vcodec': 'none', 'acodec': 'none'},
        {'format_id': '140', 'ext': 'm4a', 'vcodec': 'none', 'acodec': 'mp4a.40.2', 'tbr': 129, 'filesize': 1600000},
        {'format_id': '251', 'ext': 'webm', 'vcodec': 'none', 'acodec': 'opus', 'tbr': 140, 'filesize': 1700000},
        {'format_id': '137', 'ext': 'mp4', 'vcodec': 'avc1.640028', 'acodec': 'none', 'height': 1080, 'tbr': 4000, 'filesize': 50000000},
        {'format_id': '399', 'ext': 'mp4', 'vcodec': 'av01.0.08M.08', 'acodec': 'none', 'height': 1080, 'tbr': 2000, 'filesize': 25000000},
        {'format_id': '271', 'ext': 'webm', 'vcodec': 'vp9', 'acodec': 'none', 'height': 1440, 'tbr': 9000, 'filesize': 110000000},
        {'format_id': '18', 'ext': 'mp4', 'vcodec': 'avc1.42001E', 'acodec': 'mp4a.40.2', 'height': 360, 'tbr': 500, 'filesize': 6000000},
      ],
    };
    final info = MediaInfo.fromYtDlp('https://youtu.be/x', json);

    test('lists heights high to low, then MP3 and M4A', () {
      expect(info.options.map((o) => o.label), ['1440p', '1080p', '360p', 'MP3', 'M4A']);
    });

    test('prefers H.264 and flags VP9/AV1-only heights', () {
      final p1080 = info.options.firstWhere((o) => o.height == 1080);
      final p1440 = info.options.firstWhere((o) => o.height == 1440);
      expect(p1080.h264, isTrue);
      expect(p1080.sizeBytes, 50000000 + 1700000); // H.264 video + best audio (opus 140k)
      expect(p1440.h264, isFalse);
      expect(p1080.formatOptions.first[1], contains("vcodec~='^(avc|h264)'"));
      expect(p1440.formatOptions.first[1], isNot(contains('vcodec')));
    });

    test('360p progressive format does not double-count audio', () {
      expect(info.options.firstWhere((o) => o.height == 360).sizeBytes, 6000000);
    });

    test('audio options convert with -x', () {
      final mp3 = info.options.firstWhere((o) => o.kind == OptionKind.mp3);
      expect(mp3.formatOptions, containsAll([['-x'], ['--audio-format', 'mp3']]));
      expect(mp3.sizeBytes, 100 * 190 * 1000 ~/ 8);
    });
  });

  group('browser fallback (Instagram / Facebook pages)', () {
    test('Facebook: HD before SD, JSON escapes decoded', () {
      const html = r'<script>{"browser_native_sd_url":"https:\/\/video.fbcdn.net\/v\/sd.mp4?a=1&b=2",'
          r'"browser_native_hd_url":"https:\/\/video.fbcdn.net\/v\/hd.mp4?a=1"}</script>';
      final v = WebExtractor.findVideos(html: html);
      expect(v.map((e) => e.label), ['HD', 'SD']);
      expect(v.first.url, 'https://video.fbcdn.net/v/hd.mp4?a=1');
      expect(v.last.url, 'https://video.fbcdn.net/v/sd.mp4?a=1&b=2');
    });

    test('Instagram: first video_versions entry', () {
      const html = r'{"video_versions":[{"width":720,"height":1280,"url":"https:\/\/scontent.cdninstagram.com\/v\/a.mp4?x=1"},'
          r'{"width":480,"url":"https:\/\/scontent.cdninstagram.com\/v\/b.mp4"}]}';
      final v = WebExtractor.findVideos(html: html);
      expect(v.single.url, 'https://scontent.cdninstagram.com/v/a.mp4?x=1');
    });

    test('og:video meta tag with HTML entities', () {
      const html = '<meta property="og:video" content="https://cdn.example.com/v.mp4?a=1&amp;b=2">';
      expect(WebExtractor.findVideos(html: html).single.url, 'https://cdn.example.com/v.mp4?a=1&b=2');
    });

    test('streamed .mp4 request: byte range removed, flagged as maybe silent', () {
      final v = WebExtractor.findVideos(html: '', mediaRequests: [
        'https://video.fbcdn.net/v/x.mp4?oh=abc&bytestart=0&byteend=999',
      ]);
      expect(v.single.url, 'https://video.fbcdn.net/v/x.mp4?oh=abc');
      expect(v.single.maybeNoAudio, isTrue);
    });

    test('blob: video tags are ignored, nothing found → null info', () {
      expect(WebExtractor.findVideos(html: '<p>login</p>', videoTags: ['blob:https://x']), isEmpty);
      expect(WebExtractor.parse(pageUrl: 'https://instagram.com/p/x', pageJson: null, mediaRequests: []), isNull);
    });

    test('parse builds options with title, thumbnail and MP3 from best link', () {
      final page = jsonEncode(jsonEncode({
        'html': '<meta property="og:title" content="Cool reel • Instagram">'
            '<meta property="og:image" content="https://img/x.jpg">'
            '<meta property="og:video" content="https://cdn/v.mp4">',
        'videos': <String>[],
        'title': 'Instagram',
      }));
      final info = WebExtractor.parse(pageUrl: 'https://www.instagram.com/reel/abc/', pageJson: page, mediaRequests: [])!;
      expect(info.title, 'Cool reel');
      expect(info.thumbnail, 'https://img/x.jpg');
      expect(info.site, 'Instagram');
      expect(info.viaBrowser, isTrue);
      expect(info.options.map((o) => o.label), ['Video', 'MP3', 'M4A']);
      expect(info.options.every((o) => o.sourceUrl == 'https://cdn/v.mp4'), isTrue);
      expect(info.options.first.formatOptions, isEmpty); // direct file, no -f
    });
  });

  group('settings → yt-dlp options', () {
    final video720 = QualityOption(kind: OptionKind.video, label: '720p', height: 720);
    final mp3 = QualityOption(kind: OptionKind.mp3, label: 'MP3');

    test('picked subtitle track is embedded in video, not MP3', () {
      final s = AppSettings();
      const manual = SubtitleTrack('ar', 'Arabic');
      const auto = SubtitleTrack('en-orig', 'English', auto: true);
      expect(buildYtDlpOptions(video720, s, subtitle: manual),
          containsAll([['--write-subs'], ['--sub-langs', 'ar'], ['--embed-subs']]));
      expect(buildYtDlpOptions(video720, s, subtitle: auto), containsAll([['--write-auto-subs']]));
      expect(buildYtDlpOptions(mp3, s, subtitle: manual).any((o) => o.first == '--embed-subs'), isFalse);
      expect(buildYtDlpOptions(video720, s).any((o) => o.first == '--embed-subs'), isFalse);
    });

    test('subtitle tracks: real ones first, auto only spoken language', () {
      final tracks = SubtitleTrack.fromYtDlp({
        'language': 'en',
        'subtitles': {
          'fr': [{'name': 'French'}],
          'live_chat': [{}],
        },
        'automatic_captions': {
          'en-orig': [{'name': 'English (Original)'}],
          'en': [{'name': 'English'}],
          'de': [{'name': 'German'}],
          'ar': [{'name': 'Arabic'}],
        },
      }, extraLangs: {'ar'});
      expect(tracks.map((t) => '${t.code}:${t.auto}'), ['fr:false', 'en-orig:true', 'ar:true']);
      expect(tracks[1].name, 'English');
    });

    test('MP3 gets cover art + tags only when enabled', () {
      final on = AppSettings()..audioTags = true;
      final off = AppSettings()..audioTags = false;
      expect(buildYtDlpOptions(mp3, on), containsAll([['--embed-thumbnail'], ['--embed-metadata']]));
      expect(buildYtDlpOptions(mp3, off).any((o) => o.first == '--embed-thumbnail'), isFalse);
    });

    test('trim + subtitles: plain .srt for the app to shift, not embedded by yt-dlp', () {
      final o = buildYtDlpOptions(video720, AppSettings(),
          trim: const TrimRange(65, 130), subtitle: const SubtitleTrack('ar', 'Arabic'));
      final flat = o.map((e) => e.join(' ')).toList();
      expect(flat, containsAll(['--convert-subs srt', '--download-sections *65-130']));
      expect(flat, isNot(contains('--embed-subs')));
    });

    test('site names', () {
      expect(siteName('YoutubeTab'), 'Youtube');
      expect(siteName('InstagramStory'), 'InstagramStory');
      expect(siteName('FacebookReel'), 'Facebook');
      expect(siteName('Youtube'), 'Youtube');
      expect(siteName(null), isNull);
    });

    test('links in shared text', () {
      expect(findLink('Look! https://vm.tiktok.com/ZMabc/.'), 'https://vm.tiktok.com/ZMabc/');
      expect(findLink('vt.tiktok.com/ZSxyz/ so funny'), 'https://vt.tiktok.com/ZSxyz/');
      expect(findLink('(https://youtu.be/abc)'), 'https://youtu.be/abc');
      expect(findLink('no link here'), isNull);
      expect(findLink('mail me@x.com/hi'), isNull);
    });

    test('single video links', () {
      for (final u in [
        'https://www.tiktok.com/@a/video/123',
        'https://vm.tiktok.com/ZMabc/',
        'https://www.instagram.com/reel/AbC-1/',
        'https://youtu.be/abc',
        'https://fb.watch/abc/',
      ]) {
        expect(isSingleVideoLink(Uri.parse(u)), isTrue, reason: u);
      }
      for (final u in ['https://www.tiktok.com/@a', 'https://www.youtube.com/@NASA/shorts', 'https://www.instagram.com/nasa/', 'https://www.instagram.com/p/abc/']) {
        expect(isSingleVideoLink(Uri.parse(u)), isFalse, reason: u);
      }
    });

    test('errors are explained', () {
      expect(errorKey('ERROR: Unsupported URL: https://www.tiktok.com/@a/photo/1'), 'err_photo');
      expect(errorKey('ERROR: [Instagram] x: Instagram sent an empty media response. Use --cookies'), 'needs_login');
      expect(errorKey('ERROR: [twitter] 1: No video could be found in this tweet'), 'err_no_video');
      expect(errorKey('ERROR: unable to download video data: HTTP Error 403: Forbidden'), 'err_blocked');
      expect(errorKey('OSError: [Errno 28] No space left on device'), 'err_storage');
      expect(errorKey('something odd'), isNull);
    });

    test('vertical videos are named by their width', () {
      final info = MediaInfo.fromYtDlp('https://tiktok.com/x', {
        'formats': [
          {'height': 1280, 'width': 720, 'vcodec': 'h264', 'acodec': 'aac'},
          {'height': 1024, 'width': 576, 'vcodec': 'h264', 'acodec': 'aac'},
        ],
      });
      final video = info.options.where((o) => !o.isAudio).toList();
      expect(video.map((o) => o.label), ['720p', '576p']);
      expect(video.first.formatOptions.first[1], contains('[width<=720]'));
    });

    test('quick download picks quality without a lookup', () {
      expect(quickPreferred('ask'), isNull);
      expect(quickPreferred('360')!.formatOptions[1], ['-S', 'vcodec:h264,res:360,acodec:aac']);
      expect(quickPreferred('mp3')!.kind, OptionKind.mp3);
    });

    test('photo posts', () {
      expect(isPhotoPostLink(Uri.parse('https://www.instagram.com/p/AbC/')), isTrue);
      expect(isPhotoPostLink(Uri.parse('https://www.tiktok.com/@a/photo/1')), isTrue);
      expect(isPhotoPostLink(Uri.parse('https://www.instagram.com/reel/AbC/')), isFalse);
      final tweet = parseTweet('{"user":{"screen_name":"a"},"mediaDetails":[{"type":"photo","media_url_https":"https://p/1.jpg"}]}');
      expect(tweet!.items.single.url, 'https://p/1.jpg?name=orig');
      expect(parseTweet('{"mediaDetails":[{"type":"video"}]}'), isNull);
      expect(parseOpenGraph('<meta property="og:image" content="https://i.pinimg.com/736x/a.jpg">')!.items.single.url,
          'https://i.pinimg.com/originals/a.jpg');
      expect(parseOpenGraph('<meta property="og:video" content="x"><meta property="og:image" content="https://a/b.jpg">'),
          isNull);
    });

    test('Instagram unlabelled file is the H.264 one', () {
      final info = MediaInfo.fromYtDlp('https://instagram.com/reel/x', {
        'extractor_key': 'Instagram',
        'formats': [
          {'format_id': 'dash-v', 'ext': 'mp4', 'width': 576, 'height': 1024, 'vcodec': 'vp09', 'acodec': 'none'},
          {'format_id': '1', 'ext': 'mp4', 'url': 'https://cdn/x.mp4'},
        ],
      });
      final best = info.options.first;
      expect([best.label, best.h264, best.formatId], ['576p', true, '1']);
      expect(best.formatOptions, [['-f', '1/b']]);
    });

    test('typed times', () {
      expect(parseTime('83'), 83);
      expect(parseTime('1:23'), 83);
      expect(parseTime(' 1:02:03 '), 3723);
      expect(parseTime('1.30'), 90);
      expect(parseTime('1:75'), isNull);
      expect(parseTime('abc'), isNull);
      expect(parseTime(''), isNull);
    });

    test('trim adds --download-sections', () {
      final o = buildYtDlpOptions(video720, AppSettings(), trim: const TrimRange(65, 130));
      expect(o.last, ['--download-sections', '*65-130']);
    });

    test('settings round-trip through JSON', () {
      final s = AppSettings()
        ..defaultQuality = '720'
        ..wifiOnly = true
        ..parallel = 3
        ..themeMode = 'dark'
        ..language = 'ar';
      final back = AppSettings.fromJson(jsonDecode(jsonEncode(s.toJson())) as Map);
      expect([back.defaultQuality, back.wifiOnly, back.parallel, back.themeMode, back.language],
          ['720', true, 3, 'dark', 'ar']);
    });
  });

  group('default quality', () {
    final opts = [
      QualityOption(kind: OptionKind.video, label: '1440p', height: 1440, h264: false),
      QualityOption(kind: OptionKind.video, label: '1080p', height: 1080),
      QualityOption(kind: OptionKind.video, label: '480p', height: 480),
      QualityOption(kind: OptionKind.video, label: '360p', height: 360),
      QualityOption(kind: OptionKind.mp3, label: 'MP3'),
      QualityOption(kind: OptionKind.m4a, label: 'M4A'),
    ];
    String? pick(String p) => preferredOption(opts, p)?.label;

    test('ask → none', () => expect(pick('ask'), isNull));
    test('best skips VP9-only heights', () => expect(pick('best'), '1080p'));
    test('720 → closest at or below', () => expect(pick('720'), '480p'));
    test('1080 exact', () => expect(pick('1080'), '1080p'));
    test('audio', () {
      expect(pick('mp3'), 'MP3');
      expect(pick('m4a'), 'M4A');
    });
    test('target below all → smallest', () {
      expect(preferredOption(opts.sublist(1, 3), '360')?.label, '480p');
    });
  });

  test('playlist JSON → entries, channel tabs skipped', () {
    final info = MediaInfo.fromYtDlp('https://youtube.com/playlist?list=PL1', {
      '_type': 'playlist',
      'title': 'My list',
      'entries': [
        {'url': 'https://www.youtube.com/watch?v=a1', 'title': 'One', 'duration': 61, 'ie_key': 'Youtube'},
        {'url': 'b2', 'title': 'Two', 'ie_key': 'Youtube'},
        {'url': 'https://www.youtube.com/@x/shorts', 'title': 'Shorts', 'ie_key': 'YoutubeTab'},
      ],
    });
    expect(info.isPlaylist, isTrue);
    expect(info.entries.map((e) => e.title), ['One', 'Two']);
    expect(info.entries[1].url, 'https://www.youtube.com/watch?v=b2');
    expect(info.canTrim, isFalse);
    expect(info.options.map((o) => o.label), ['Best quality', '1080p', '720p', '480p', '360p', 'MP3', 'M4A']);
  });

  group('library search / filter / sort', () {
    SavedItem item(String title, {bool audio = false, int size = 1, int day = 1, String src = ''}) => SavedItem(
        id: title,
        title: title,
        uri: 'content://$title',
        mime: audio ? 'audio/mpeg' : 'video/mp4',
        quality: audio ? 'MP3' : '720p',
        sizeBytes: size,
        createdAt: DateTime(2026, 1, day),
        sourceUrl: src,
        isAudio: audio);
    final items = [
      item('Cat video', size: 30, day: 3, src: 'https://www.youtube.com/watch?v=1'),
      item('Song', audio: true, size: 5, day: 1, src: 'https://youtu.be/2'),
      item('Reel', size: 10, day: 2, src: 'https://www.instagram.com/reel/x'),
    ];
    List<String> names(List<SavedItem> l) => l.map((e) => e.title).toList();

    test('newest first by default', () => expect(names(filterLibrary(items)), ['Cat video', 'Reel', 'Song']));
    test('type filter', () {
      expect(names(filterLibrary(items, type: LibraryType.audio)), ['Song']);
      expect(names(filterLibrary(items, type: LibraryType.video)), ['Cat video', 'Reel']);
    });
    test('search title and site', () {
      expect(names(filterLibrary(items, query: 'cat')), ['Cat video']);
      expect(names(filterLibrary(items, query: 'instagram')), ['Reel']);
      expect(names(filterLibrary(items, query: 'youtube')), ['Cat video', 'Song']);
    });
    test('sorts', () {
      expect(names(filterLibrary(items, sort: LibrarySort.largest)), ['Cat video', 'Reel', 'Song']);
      expect(names(filterLibrary(items, sort: LibrarySort.oldest)), ['Song', 'Reel', 'Cat video']);
      expect(names(filterLibrary(items, sort: LibrarySort.name)), ['Cat video', 'Reel', 'Song']);
    });
  });

  group('translations', () {
    test('English and Arabic have the same keys', () {
      expect(L10n.ar.keys.toSet().difference(L10n.en.keys.toSet()), isEmpty, reason: 'extra in ar');
      expect(L10n.en.keys.toSet().difference(L10n.ar.keys.toSet()), isEmpty, reason: 'missing in ar');
    });

    test('every key used in the code exists', () {
      final used = <String>{};
      final pattern = RegExp(r"""\b_?t\('([a-z0-9_]+)'\)|labelKey: '([a-z0-9_]+)'|\(Library(?:Type|Sort)\.\w+, '([a-z0-9_]+)'\)""");
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.dart') || f.path.endsWith('l10n.dart')) continue;
        for (final m in pattern.allMatches(f.readAsStringSync())) {
          used.add(m.group(1) ?? m.group(2) ?? m.group(3)!);
        }
      }
      expect(used.length, greaterThan(50));
      expect(used.difference(L10n.en.keys.toSet()), isEmpty);
    });

    test('t() follows the language', () {
      L10n.lang = 'ar';
      expect(t('download'), 'تنزيل');
      L10n.lang = 'en';
      expect(t('download'), 'Download');
    });
  });

  test('YouTube single-video links get the staged lookup', () {
    bool yt(String u) => isYouTubeVideo(Uri.parse(u));
    expect(yt('https://www.youtube.com/watch?v=abc'), isTrue);
    expect(yt('https://youtu.be/abc'), isTrue);
    expect(yt('https://m.youtube.com/shorts/abc'), isTrue);
    expect(yt('https://www.youtube.com/@NASA/shorts'), isFalse);
    expect(yt('https://www.youtube.com/playlist?list=PL1'), isFalse);
    expect(yt('https://www.instagram.com/reel/x'), isFalse);
  });

  test('playlist size estimates grow with quality', () {
    QualityOption v(int? h) => QualityOption(kind: OptionKind.video, label: '', height: h);
    final s360 = estimateSize(v(360), 60)!, s1080 = estimateSize(v(1080), 60)!;
    expect(s360, (450 + 130) * 1000 ~/ 8 * 60);
    expect(s1080, greaterThan(s360 * 4));
    expect(estimateSize(QualityOption(kind: OptionKind.mp3, label: ''), 60), 190 * 1000 ~/ 8 * 60);
    expect(estimateSize(v(null), 60), s1080); // "Best quality" ≈ 1080p
  });
}
