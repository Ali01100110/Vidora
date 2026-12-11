import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

import '../app_controller.dart';
import '../l10n.dart';
import '../models.dart';

/// Built-in player for downloaded videos and audio. Audio keeps playing
/// when the app goes to the background; next/previous walk the current list.
class PlayerPage extends StatefulWidget {
  const PlayerPage({super.key, required this.controller, required this.items, required this.start});
  final AppController controller;
  final List<SavedItem> items;
  final int start;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  VideoPlayerController? _player;
  late int _index = widget.start;
  bool _controlsVisible = true;
  String? _error;
  Timer? _hideTimer;

  SavedItem get item => widget.items[_index];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _player?.dispose();
    SystemChrome.setPreferredOrientations([]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  Future<void> _load() async {
    final old = _player;
    setState(() {
      _player = null;
      _error = null;
    });
    await old?.dispose();
    final p = VideoPlayerController.contentUri(
      Uri.parse(item.uri),
      videoPlayerOptions: VideoPlayerOptions(allowBackgroundPlayback: item.isAudio),
    );
    try {
      await p.initialize();
      p.addListener(_onTick);
      await p.play();
      if (!mounted) {
        await p.dispose();
        return;
      }
      setState(() => _player = p);
      _scheduleHide();
    } catch (e) {
      await p.dispose();
      if (mounted) setState(() => _error = t('cant_play'));
    }
  }

  bool _advancing = false;
  void _onTick() {
    final p = _player;
    if (p == null) return;
    final v = p.value;
    // At the end: play the next item in the list.
    if (!_advancing && v.isInitialized && !v.isPlaying && v.duration > Duration.zero &&
        v.position >= v.duration - const Duration(milliseconds: 300)) {
      if (_index < widget.items.length - 1) {
        _advancing = true;
        _go(1).whenComplete(() => _advancing = false);
      }
    }
    if (mounted) setState(() {});
  }

  Future<void> _go(int delta) async {
    final next = _index + delta;
    if (next < 0 || next >= widget.items.length) return;
    _index = next;
    await _load();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    if (item.isAudio) return;
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && (_player?.value.isPlaying ?? false)) setState(() => _controlsVisible = false);
    });
  }

  void _toggleControls() {
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _scheduleHide();
  }

  void _togglePlay() {
    final p = _player;
    if (p == null) return;
    p.value.isPlaying ? p.pause() : p.play();
    _scheduleHide();
  }

  void _seekBy(int seconds) {
    final p = _player;
    if (p == null) return;
    p.seekTo(p.value.position + Duration(seconds: seconds));
    _scheduleHide();
  }

  @override
  Widget build(BuildContext context) {
    final p = _player;
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggleControls,
          onDoubleTapDown: (d) {
            final w = MediaQuery.sizeOf(context).width;
            final rtl = Directionality.of(context) == TextDirection.rtl;
            final right = d.localPosition.dx > w / 2;
            _seekBy((right != rtl) ? 10 : -10);
          },
          child: Stack(children: [
            Center(child: _media(p)),
            if (_controlsVisible || p == null || !p.value.isPlaying) _controls(p),
          ]),
        ),
      ),
    );
  }

  Widget _media(VideoPlayerController? p) {
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.error_outline, color: Colors.white70, size: 48),
          const SizedBox(height: 12),
          Text(_error!, style: const TextStyle(color: Colors.white), textAlign: TextAlign.center),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: () => widget.controller.open(item),
            child: Text(t('open_with')),
          ),
        ]),
      );
    }
    if (p == null) return const CircularProgressIndicator();
    if (item.isAudio || p.value.size.isEmpty) {
      return Column(mainAxisSize: MainAxisSize.min, children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: SizedBox(
            width: 240,
            height: 240,
            child: item.thumbnail != null
                ? Image.network(item.thumbnail!, fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => const _AudioArt())
                : const _AudioArt(),
          ),
        ),
      ]);
    }
    return AspectRatio(aspectRatio: p.value.aspectRatio, child: VideoPlayer(p));
  }

  Widget _controls(VideoPlayerController? p) {
    final v = p?.value;
    final pos = v?.position ?? Duration.zero;
    final dur = v?.duration ?? Duration.zero;
    const white = Colors.white;
    return Positioned.fill(
      child: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.black54, Colors.transparent, Colors.transparent, Colors.black87],
          ),
        ),
        child: Column(children: [
          Row(children: [
            const BackButton(color: white),
            Expanded(
              child: Text(item.title,
                  textDirection: dirOf(item.title),
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: white, fontSize: 16)),
            ),
            IconButton(
              tooltip: t('share'),
              icon: const Icon(Icons.share, color: white),
              onPressed: () => widget.controller.share(item),
            ),
          ]),
          const Spacer(),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            IconButton(
              iconSize: 36,
              icon: const Icon(Icons.skip_previous, color: white),
              onPressed: _index > 0 ? () => _go(-1) : null,
            ),
            IconButton(iconSize: 36, icon: const Icon(Icons.replay_10, color: white), onPressed: () => _seekBy(-10)),
            IconButton(
              iconSize: 64,
              icon: Icon((v?.isPlaying ?? false) ? Icons.pause_circle_filled : Icons.play_circle_filled, color: white),
              onPressed: _togglePlay,
            ),
            IconButton(iconSize: 36, icon: const Icon(Icons.forward_10, color: white), onPressed: () => _seekBy(10)),
            IconButton(
              iconSize: 36,
              icon: const Icon(Icons.skip_next, color: white),
              onPressed: _index < widget.items.length - 1 ? () => _go(1) : null,
            ),
          ]),
          const Spacer(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Row(children: [
              Text(formatDuration(pos.inSeconds), style: const TextStyle(color: white)),
              Expanded(
                child: Slider(
                  value: pos.inMilliseconds.clamp(0, dur.inMilliseconds).toDouble(),
                  max: dur.inMilliseconds <= 0 ? 1 : dur.inMilliseconds.toDouble(),
                  onChanged: p == null
                      ? null
                      : (x) {
                          p.seekTo(Duration(milliseconds: x.round()));
                          _scheduleHide();
                        },
                ),
              ),
              Text(formatDuration(dur.inSeconds), style: const TextStyle(color: white)),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _AudioArt extends StatelessWidget {
  const _AudioArt();
  @override
  Widget build(BuildContext context) => const ColoredBox(
        color: Color(0xFF3730A3),
        child: Center(child: Icon(Icons.music_note, color: Colors.white70, size: 96)),
      );
}
