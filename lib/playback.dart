import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// The hidden player decodes the next clip while the visible one keeps its frame.
class ClipPlayback extends ChangeNotifier {
  final players = [Player(), Player()];
  late final controllers = [for (final p in players) VideoController(p)];
  int front = 0;
  Player get player => players[front];
  Uri? _requested;
  Future<void> _preparation = Future.value();

  Future<void> prepare(Uri uri) {
    if (_requested == uri) return _preparation;
    _requested = uri;
    final back = 1 - front;
    final previous = _preparation;
    final task = () async {
      // A newer published playlist may replace a preload already in progress.
      await previous.ignoreErrors();
      if (_requested != uri || back == front) return;
      final p = players[back];
      await p.open(Media(uri.toString()), play: false);
      // open() resets the dimensions for each file. The controller's first-frame
      // future on its own only describes its very first use.
      final deadline = DateTime.now().add(const Duration(seconds: 8));
      while ((p.state.width ?? 0) == 0) {
        if (_requested != uri || back == front) return;
        if (DateTime.now().isAfter(deadline)) {
          throw TimeoutException('Не удалось декодировать первый кадр');
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await controllers[back].waitUntilFirstFrameRendered.timeout(
        const Duration(seconds: 8),
      );
    }();
    _preparation = task;
    return task;
  }

  Future<void> present(Uri uri) async {
    try {
      await prepare(uri);
    } catch (_) {
      _requested = null;
      rethrow;
    }
    final back = 1 - front;
    await players[back].play();
    front = back;
    _requested = null;
    notifyListeners();
    // Only recycle the outgoing texture once Flutter has painted the cut.
    await SchedulerBinding.instance.endOfFrame.timeout(
      const Duration(milliseconds: 250),
      onTimeout: () {},
    );
  }

  Future<void> stop() async {
    _requested = null;
    await _preparation.ignoreErrors();
    await Future.wait([for (final p in players) p.stop()]);
  }

  Future<void> close() async {
    _requested = null;
    await _preparation.ignoreErrors();
    for (final p in players) {
      await p.dispose();
    }
    dispose();
  }
}

extension on Future<void> {
  Future<void> ignoreErrors() => catchError((Object _) {});
}

class PlaybackView extends StatelessWidget {
  const PlaybackView(this.playback, {super.key});
  final ClipPlayback playback;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: playback,
    builder: (_, _) => Stack(
      fit: StackFit.expand,
      children: [
        for (final slot in [1 - playback.front, playback.front])
          Video(
            key: ValueKey(slot),
            controller: playback.controllers[slot],
            controls: NoVideoControls,
            wakelock: false,
            pauseUponEnteringBackgroundMode: false,
          ),
      ],
    ),
  );
}
