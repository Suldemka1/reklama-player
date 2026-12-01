import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'camera_capture.dart';
import 'library.dart';
import 'station.dart';

class CameraDialog extends StatefulWidget {
  const CameraDialog(this.station, {super.key, this.camera});
  final Station station;
  final DesktopCamera? camera;
  @override
  State<CameraDialog> createState() => _CameraDialogState();
}

class _CameraDialogState extends State<CameraDialog> {
  late final camera = widget.camera ?? DesktopCamera();
  List<CameraDevice> devices = [];
  CameraDevice? selected;
  Process? process;
  Future<void> released = Future.value();
  StreamSubscription<Uint8List>? frames;
  Timer? deadline;
  Uint8List? frame, photo;
  Schedule? result;
  bool received = false;
  String error = '';
  int generation = 0;
  bool opening = true, sending = false;

  @override
  void initState() {
    super.initState();
    widget.station.addListener(accountChanged);
    discover();
  }

  void accountChanged() {
    if (!widget.station.signedIn &&
        mounted &&
        ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context);
    }
  }

  void stopCamera() {
    generation++;
    deadline?.cancel();
    final previous = process;
    process = null;
    if (previous != null) {
      previous.kill();
      released = previous.exitCode
          .timeout(
            const Duration(seconds: 2),
            onTimeout: () {
              previous.kill(ProcessSignal.sigkill);
              return previous.exitCode;
            },
          )
          .then((_) {});
    }
    frames?.cancel();
    frames = null;
  }

  void forget(Uint8List? value) {
    if (value != null) MemoryImage(value).evict();
  }

  Future<void> discover() async {
    setState(() {
      opening = true;
      error = '';
    });
    final id = generation;
    try {
      final available = await camera.devices();
      if (!mounted || id != generation) return;
      devices = available;
      if (available.isEmpty) {
        setState(() {
          opening = false;
          error = 'Камера не найдена. Подключите её и повторите поиск.';
        });
        return;
      }
      await open(
        available
                .where((d) => d.id == widget.station.preferredCamera)
                .firstOrNull ??
            available.first,
      );
    } catch (e) {
      if (mounted && id == generation) {
        setState(() {
          opening = false;
          error = '$e';
        });
      }
    }
  }

  Future<void> open(CameraDevice device) async {
    stopCamera();
    final id = generation;
    forget(frame);
    forget(photo);
    setState(() {
      selected = device;
      opening = true;
      frame = photo = null;
      result = null;
      received = false;
      error = '';
    });
    void fail(String message) {
      if (!mounted || id != generation) return;
      stopCamera();
      forget(frame);
      setState(() {
        frame = null;
        opening = false;
        error = message;
      });
    }

    try {
      await released;
      if (!mounted || generation != id) return;
      final p = await camera.open(device);
      if (!mounted || generation != id) {
        p.kill();
        return;
      }
      process = p;
      unawaited(p.stderr.drain<void>());
      deadline = Timer(
        const Duration(seconds: 10),
        () => fail(
          'Нет изображения. Проверьте доступ к камере или выберите другое устройство.',
        ),
      );
      frames = jpegFrames(p.stdout).listen(
        (bytes) {
          if (!mounted || generation != id) return;
          deadline?.cancel();
          if (opening) widget.station.rememberCamera(device.id);
          forget(frame);
          setState(() {
            frame = bytes;
            opening = false;
          });
        },
        onError: (_) => fail('Ошибка чтения изображения с камеры.'),
        onDone: () =>
            fail('Камера остановлена. Проверьте подключение и разрешения.'),
      );
    } on ProcessException {
      fail('Не удалось запустить FFmpeg. Проверьте установку плеера.');
    } catch (e) {
      fail('Не удалось открыть камеру. $e');
    }
  }

  void capture() {
    stopCamera();
    setState(() {
      photo = frame;
      frame = null;
    });
  }

  Future<void> send() async {
    final image = photo;
    if (image == null || sending) return;
    setState(() {
      sending = true;
      error = '';
    });
    try {
      final response = await widget.station.analyzePhoto(image);
      if (mounted) {
        setState(() {
          result = response;
          received = true;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(
          () => error = e is LoginRequired
              ? 'Войдите в учётную запись экрана повторно.'
              : 'Отправка не удалась. $e',
        );
      }
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  @override
  void dispose() {
    widget.station.removeListener(accountChanged);
    stopCamera();
    forget(frame);
    forget(photo);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final image = photo ?? frame;
    return AlertDialog(
      title: Text(photo == null ? 'Камера экрана' : 'Снимок аудитории'),
      content: SizedBox(
        width: 500,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (devices.length > 1 && photo == null)
                DropdownButton<CameraDevice>(
                  isExpanded: true,
                  value: selected,
                  items: [
                    for (final device in devices)
                      DropdownMenuItem(value: device, child: Text(device.name)),
                  ],
                  onChanged: (device) {
                    if (device != null) open(device);
                  },
                ),
              if (image != null)
                SizedBox(
                  height: 210,
                  width: double.infinity,
                  child: Image.memory(image, gaplessPlayback: true),
                ),
              if (opening) const LinearProgressIndicator(),
              if (!received && error.isEmpty)
                Text(
                  photo == null
                      ? 'Предпросмотр с камеры. Сделайте снимок с согласия зрителей.'
                      : 'Отправить этот снимок на сервер для подбора плейлиста?',
                ),
              if (received)
                Text(
                  result == null
                      ? 'Снимок отправлен. Показ по расписанию.'
                      : 'Получен плейлист. Роликов: ${result!.clips.length}',
                ),
              if (error.isNotEmpty)
                Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Закрыть'),
        ),
        if (photo != null)
          TextButton(
            onPressed: sending ? null : () => open(selected!),
            child: const Text('Переснять'),
          ),
        if (photo == null && error.isNotEmpty)
          TextButton(onPressed: discover, child: const Text('Повторить поиск')),
        if (photo == null && error.isEmpty)
          FilledButton(
            onPressed: frame == null ? null : capture,
            child: const Text('Сделать фото'),
          ),
        if (photo != null && !received)
          FilledButton(
            onPressed: sending ? null : send,
            child: Text(sending ? 'Обработка…' : 'Отправить на анализ'),
          ),
      ],
    );
  }
}
