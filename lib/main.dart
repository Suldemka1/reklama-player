import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import 'playback.dart';

import 'package:window_manager/window_manager.dart';

import 'station.dart';
import 'camera_dialog.dart';
import 'screen_login.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final full = args.contains('--fullscreen');
  try {
    MediaKit.ensureInitialized();
    await windowManager.ensureInitialized();
    await windowManager.waitUntilReadyToShow(
      WindowOptions(
        title: 'TVSI Media Player',
        minimumSize: const Size(540, 400),
        fullScreen: full,
      ),
    );
    runApp(
      MaterialApp(
        title: 'TVSI Media Player',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xffb4e99f),
            brightness: Brightness.dark,
          ),
        ),
        home: PlayerScreen(full: full),
      ),
    );
  } catch (error) {
    runApp(
      MaterialApp(
        home: Scaffold(
          body: Center(child: SelectableText('Ошибка запуска плеера\n$error')),
        ),
      ),
    );
  }
}

class PlayerScreen extends StatefulWidget {
  const PlayerScreen({super.key, required this.full});
  final bool full;
  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  final station = Station();
  late bool full = widget.full;
  @override
  void initState() {
    super.initState();
    unawaited(station.start());
  }

  @override
  void dispose() {
    station.dispose();
    super.dispose();
  }

  Future<void> fullscreen(bool value) async {
    await windowManager.setFullScreen(value);
    if (mounted) setState(() => full = value);
  }

  Future<void> manualCamera() async {
    if (!await station.pauseForManualCamera()) return;
    try {
      if (!mounted || !station.signedIn) return;
      await showDialog<void>(
        context: context,
        builder: (_) => CameraDialog(station, camera: station.camera),
      );
    } finally {
      if (mounted) station.resumeAutoCamera();
    }
  }

  Future<void> settings() async {
    if (station.signedIn) {
      final leave = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(station.loginName),
          content: ListenableBuilder(
            listenable: station,
            builder: (_, _) => SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(station.server.toString()),
                  const SizedBox(height: 16),
                  DropdownButtonFormField<int>(
                    initialValue: station.autoSeconds,
                    decoration: const InputDecoration(
                      labelText: 'Автосъёмка аудитории',
                    ),
                    items: const [
                      DropdownMenuItem(value: 0, child: Text('Выключена')),
                      DropdownMenuItem(
                        value: 10,
                        child: Text('Каждые 10 секунд'),
                      ),
                      DropdownMenuItem(
                        value: 30,
                        child: Text('Каждые 30 секунд'),
                      ),
                      DropdownMenuItem(value: 60, child: Text('Каждую минуту')),
                      DropdownMenuItem(
                        value: 300,
                        child: Text('Каждые 5 минут'),
                      ),
                    ],
                    onChanged: station.signedIn
                        ? (v) {
                            if (v != null) station.configureAuto(v);
                          }
                        : null,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    station.autoSeconds == 0
                        ? 'При включении плеер будет отправлять снимки на сервер и включать полученный плейлист после текущего ролика.'
                        : station.autoStatus,
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Закрыть'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Выйти'),
            ),
          ],
        ),
      );
      if (leave == true) await station.logout();
    } else {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => ScreenLoginDialog(station),
      );
    }
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.f11): () => fullscreen(!full),
      const SingleActivator(LogicalKeyboardKey.escape): () {
        if (full) fullscreen(false);
      },
      const SingleActivator(LogicalKeyboardKey.space): () {
        if (station.current != null) station.player.playOrPause();
      },
    },
    child: Focus(
      autofocus: true,
      child: AnimatedBuilder(
        animation: station,
        builder: (_, _) => Scaffold(
          backgroundColor: Colors.black,
          body: Column(
            children: [
              Expanded(
                child: GestureDetector(
                  onDoubleTap: () => fullscreen(!full),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Positioned.fill(child: PlaybackView(station.playback)),
                      if (station.autoSeconds > 0)
                        Positioned(
                          top: 8,
                          right: 8,
                          child: Tooltip(
                            message: 'Автосъёмка · ${station.autoStatus}',
                            child: const DecoratedBox(
                              decoration: BoxDecoration(
                                color: Colors.black54,
                                borderRadius: BorderRadius.all(
                                  Radius.circular(6),
                                ),
                              ),
                              child: Padding(
                                padding: EdgeInsets.all(5),
                                child: Icon(
                                  Icons.camera_alt_outlined,
                                  size: 16,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        ),
                      if (station.current == null || station.fatal != null)
                        Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.connected_tv, size: 48),
                              const SizedBox(height: 14),
                              Text(
                                station.fatal ??
                                    (station.ready && !station.signedIn
                                        ? 'Для показа войдите под учётной записью экрана'
                                        : station.busy || !station.ready
                                        ? 'Подготовка видео'
                                        : (station.active?.clips.isEmpty == true
                                              ? 'Для экрана нет роликов'
                                              : 'Ожидание очереди')),
                                style: Theme.of(context).textTheme.titleLarge,
                                textAlign: TextAlign.center,
                              ),
                              if (station.ready && !station.busy) ...[
                                const SizedBox(height: 8),
                                SelectableText(station.server.toString()),
                                TextButton(
                                  onPressed: settings,
                                  child: Text(
                                    station.signedIn
                                        ? 'Учётная запись'
                                        : 'Войти',
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (!full)
                ColoredBox(
                  color: const Color(0xff17261f),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    child: Row(
                      children: [
                        StreamBuilder<bool>(
                          stream: station.player.stream.playing,
                          initialData: station.player.state.playing,
                          builder: (_, s) => IconButton(
                            tooltip: s.data == true ? 'Пауза' : 'Продолжить',
                            onPressed: station.current == null
                                ? null
                                : station.player.playOrPause,
                            icon: Icon(
                              s.data == true ? Icons.pause : Icons.play_arrow,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Следующий ролик',
                          onPressed: station.current == null
                              ? null
                              : station.advance,
                          icon: const Icon(Icons.skip_next),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                station.current?.title ?? 'TVSI Media Player',
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (station.ready)
                                Tooltip(
                                  message: station.status,
                                  child: Text(
                                    !station.signedIn
                                        ? 'Требуется вход'
                                        : station.online
                                        ? 'Очередь v${station.active?.version ?? 1}'
                                        : (station.current == null
                                              ? 'Сервер недоступен'
                                              : 'Показ из кеша'),
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodySmall,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Обновить очередь',
                          onPressed: station.ready && !station.busy
                              ? station.sync
                              : null,
                          icon: const Icon(Icons.refresh),
                        ),
                        IconButton(
                          tooltip: 'Камера экрана',
                          onPressed: station.signedIn ? manualCamera : null,
                          icon: const Icon(Icons.photo_camera_outlined),
                        ),
                        IconButton(
                          tooltip: 'Учётная запись экрана',
                          onPressed: station.ready ? settings : null,
                          icon: const Icon(Icons.settings_outlined),
                        ),
                        IconButton(
                          tooltip: 'На весь экран',
                          onPressed: () => fullscreen(true),
                          icon: const Icon(Icons.fullscreen),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}
