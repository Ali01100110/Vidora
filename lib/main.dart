import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'app_controller.dart';
import 'l10n.dart';
import 'native_bridge.dart';
import 'pages/download_page.dart';
import 'pages/library_page.dart';
import 'pages/settings_page.dart';
import 'pages/status_page.dart';
import 'share_sheet.dart';

void main() {
  // Must come first: AppController sets up platform channels in its constructor,
  // which throws (→ black screen) if the Flutter engine binding doesn't exist yet.
  WidgetsFlutterBinding.ensureInitialized();
  runApp(SaveVideosApp(controller: AppController()..init()));
}

/// Entry point for ShareActivity: the popup over other apps (Share → Vidora).
@pragma('vm:entry-point')
void shareMain() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(ShareSheetApp(controller: AppController()));
}

ThemeData appTheme(Brightness b) =>
    ThemeData(colorSchemeSeed: const Color(0xFF4F46E5), brightness: b, useMaterial3: true);

ThemeMode themeModeOf(String s) => switch (s) {
  'light' => ThemeMode.light,
  'dark' => ThemeMode.dark,
  _ => ThemeMode.system,
};

const appLocalizations = <LocalizationsDelegate<dynamic>>[
  GlobalMaterialLocalizations.delegate,
  GlobalWidgetsLocalizations.delegate,
  GlobalCupertinoLocalizations.delegate,
];

class SaveVideosApp extends StatelessWidget {
  const SaveVideosApp({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    // Rebuild everything when theme or language changes.
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => MaterialApp(
        title: 'Vidora',
        debugShowCheckedModeBanner: false,
        theme: appTheme(Brightness.light),
        darkTheme: appTheme(Brightness.dark),
        themeMode: themeModeOf(controller.settings.themeMode),
        locale: Locale(controller.settings.language),
        supportedLocales: const [Locale('en'), Locale('ar')],
        localizationsDelegates: appLocalizations,
        home: HomeShell(controller: controller),
      ),
    );
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.controller});
  final AppController controller;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  final _linkController = TextEditingController();
  final _subs = <StreamSubscription>[];
  late final AppLifecycleListener _lifecycle;
  int _tab = 0;
  String? _clipboardOffer;

  AppController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    final bridge = NativeBridge.instance;
    _lifecycle = AppLifecycleListener(
      onResume: () {
        c.loadLibrary();
        _checkClipboard();
      },
    );
    _subs.add(bridge.sharedLinks.listen(_onShared));
    _subs.add(bridge.openTab.listen(_openTab));
    bridge
        .initialSharedLink()
        .then((url) {
          if (url != null) _onShared(url);
        })
        .catchError((_) {});
    bridge
        .takeLaunchTab()
        .then((tab) {
          if (tab != null) _openTab(tab);
        })
        .catchError((_) {});
    // Android only lets apps read the clipboard once their window has focus.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future.delayed(const Duration(milliseconds: 600), _checkClipboard);
    });
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _lifecycle.dispose();
    _linkController.dispose();
    super.dispose();
  }

  void _openTab(String tab) {
    if (tab == 'downloads') setState(() => _tab = 1);
  }

  Future<void> _checkClipboard() async {
    await Future.delayed(const Duration(milliseconds: 300));
    final url = await c.checkClipboard();
    if (!mounted || url == null || url == _linkController.text.trim()) return;
    setState(() => _clipboardOffer = url);
  }

  Future<void> _acceptClipboard() async {
    final url = _clipboardOffer!;
    setState(() => _clipboardOffer = null);
    await c.markClipboardSeen(url);
    await _onShared(url);
  }

  Future<void> _dismissClipboard() async {
    final url = _clipboardOffer!;
    setState(() => _clipboardOffer = null);
    await c.markClipboardSeen(url);
  }

  /// A link arrived (Share menu or clipboard): show the Download tab and look it up.
  Future<void> _onShared(String url) async {
    setState(() => _tab = 0);
    if (c.busy) {
      _snack(t('busy_wait'));
      return;
    }
    _linkController.text = url;
    final err = await c.fetch(url);
    if (err != null) _snack(err);
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => Scaffold(
        appBar: AppBar(
          title: Text(switch (_tab) {
            0 => t('app_name'),
            1 => t('my_downloads'),
            _ => t('status_title'),
          }),
          actions: [
            IconButton(
              tooltip: t('settings'),
              icon: const Icon(Icons.settings_outlined),
              onPressed: () =>
                  Navigator.of(context).push(MaterialPageRoute(builder: (_) => SettingsPage(controller: c))),
            ),
          ],
        ),
        body: Column(
          children: [
            if (_clipboardOffer != null)
              MaterialBanner(
                leading: const Icon(Icons.content_paste_go),
                content: Text(
                  '${t('clipboard_found')}\n${_clipboardOffer!}',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                actions: [
                  TextButton(onPressed: _dismissClipboard, child: Text(t('dismiss'))),
                  FilledButton(onPressed: _acceptClipboard, child: Text(t('download'))),
                ],
              ),
            Expanded(
              child: IndexedStack(
                index: _tab,
                children: [
                  DownloadPage(
                    controller: c,
                    linkController: _linkController,
                    onMessage: _snack,
                    onQueued: () => setState(() => _tab = 1),
                  ),
                  LibraryPage(controller: c, onMessage: _snack),
                  StatusPage(controller: c, active: _tab == 2, onMessage: _snack),
                ],
              ),
            ),
          ],
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _tab,
          onDestinationSelected: (i) => setState(() => _tab = i),
          destinations: [
            NavigationDestination(
              icon: c.busy
                  ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                  : const Icon(Icons.download_outlined),
              selectedIcon: const Icon(Icons.download),
              label: t('download'),
            ),
            NavigationDestination(
              icon: Badge(
                isLabelVisible: c.activeJobs > 0 || c.library.isNotEmpty,
                backgroundColor: c.activeJobs > 0 ? Theme.of(context).colorScheme.primary : null,
                label: Text(c.activeJobs > 0 ? '↓${c.activeJobs}' : '${c.library.length}'),
                child: const Icon(Icons.video_library_outlined),
              ),
              selectedIcon: const Icon(Icons.video_library),
              label: t('my_downloads'),
            ),
            NavigationDestination(
              icon: const Icon(Icons.donut_large_outlined),
              selectedIcon: const Icon(Icons.donut_large),
              label: t('status_tab'),
            ),
          ],
        ),
      ),
    );
  }
}
