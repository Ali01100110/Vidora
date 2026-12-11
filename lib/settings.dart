import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// A folder the user picked; null in [AppSettings] means "use the default".
class SaveFolder {
  SaveFolder(this.uri, this.name);
  final String uri;
  final String name;

  Map<String, dynamic> toJson() => {'uri': uri, 'name': name};
  static SaveFolder? fromJson(dynamic j) =>
      j is Map ? SaveFolder(j['uri'] as String, j['name'] as String) : null;
}

/// Everything in ⚙ Settings. Stored as app_flutter/settings.json; the Kotlin
/// download queue reads wifiOnly / parallel from the same file.
class AppSettings {
  // Save location
  SaveFolder? videoFolder; // null → Movies/Vidora
  SaveFolder? audioFolder; // null → Music/Vidora

  // Downloads
  /// ask | best | 1080 | 720 | 480 | 360 | mp3 | m4a
  String defaultQuality = 'ask';
  bool wifiOnly = false;
  int parallel = 2; // 1–3 at once
  /// Last subtitle language picked on the main screen (pre-selected next time).
  String subtitleLang = 'en';
  bool audioTags = true; // cover art + title/artist in MP3/M4A

  // App
  bool detectClipboard = true;
  String? lastClipboardUrl;
  /// WhatsApp statuses already saved (file names), to mark them "Saved".
  List<String> savedStatuses = [];
  String themeMode = 'system'; // system | light | dark
  String language = 'en'; // en | ar

  // yt-dlp
  bool autoUpdate = true;
  DateTime? lastUpdateCheck;

  static const defaultVideoLabel = 'Movies/Vidora';
  static const defaultAudioLabel = 'Music/Vidora';

  String get videoLabel => videoFolder?.name ?? defaultVideoLabel;
  String get audioLabel => audioFolder?.name ?? defaultAudioLabel;

  /// Check for a yt-dlp update at most once a day.
  bool get updateDue =>
      autoUpdate &&
      (lastUpdateCheck == null || DateTime.now().difference(lastUpdateCheck!) > const Duration(hours: 24));

  Map<String, dynamic> toJson() => {
        'videoFolder': videoFolder?.toJson(),
        'audioFolder': audioFolder?.toJson(),
        'defaultQuality': defaultQuality,
        'wifiOnly': wifiOnly,
        'parallel': parallel,
        'subtitleLang': subtitleLang,
        'audioTags': audioTags,
        'detectClipboard': detectClipboard,
        'lastClipboardUrl': lastClipboardUrl,
        'savedStatuses': savedStatuses,
        'themeMode': themeMode,
        'language': language,
        'autoUpdate': autoUpdate,
        'lastUpdateCheck': lastUpdateCheck?.toIso8601String(),
      };

  static AppSettings fromJson(Map j) {
    final s = AppSettings();
    s.videoFolder = SaveFolder.fromJson(j['videoFolder']);
    s.audioFolder = SaveFolder.fromJson(j['audioFolder']);
    s.defaultQuality = j['defaultQuality'] as String? ?? 'ask';
    s.wifiOnly = j['wifiOnly'] as bool? ?? false;
    s.parallel = ((j['parallel'] as num?)?.toInt() ?? 2).clamp(1, 3);
    s.subtitleLang = j['subtitleLang'] as String? ?? 'en';
    s.audioTags = j['audioTags'] as bool? ?? true;
    s.detectClipboard = j['detectClipboard'] as bool? ?? true;
    s.lastClipboardUrl = j['lastClipboardUrl'] as String?;
    s.savedStatuses = ((j['savedStatuses'] as List?) ?? const []).whereType<String>().toList();
    s.themeMode = j['themeMode'] as String? ?? 'system';
    s.language = j['language'] as String? ?? 'en';
    s.autoUpdate = j['autoUpdate'] as bool? ?? true;
    s.lastUpdateCheck = DateTime.tryParse(j['lastUpdateCheck'] as String? ?? '');
    return s;
  }

  static Future<File> get _file async =>
      File('${(await getApplicationDocumentsDirectory()).path}/settings.json');

  static Future<AppSettings> load() async {
    try {
      final f = await _file;
      if (!await f.exists()) return AppSettings();
      return fromJson(jsonDecode(await f.readAsString()) as Map);
    } catch (_) {
      return AppSettings();
    }
  }

  Future<void> save() async {
    final f = await _file;
    await f.writeAsString(jsonEncode(toJson()));
  }
}
