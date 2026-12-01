import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as path;

typedef CameraDevice = ({String id, String name});

class DesktopCamera {
  String get _ffmpeg {
    if (!Platform.isWindows) return 'ffmpeg';
    final bundled = File(
      path.join(path.dirname(Platform.resolvedExecutable), 'ffmpeg.exe'),
    );
    return bundled.existsSync() ? bundled.path : 'ffmpeg.exe';
  }

  Future<List<CameraDevice>> devices() async {
    if (Platform.isWindows) {
      final probe = await Process.start(_ffmpeg, [
        '-hide_banner',
        '-list_devices',
        'true',
        '-f',
        'dshow',
        '-i',
        'dummy',
      ]);
      final log = probe.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();
      unawaited(probe.stdout.drain<void>());
      try {
        await probe.exitCode.timeout(const Duration(seconds: 8));
        final devices = <CameraDevice>[];
        for (final line in (await log).split('\n')) {
          final name = RegExp(r'"(.+)"\s+\(video\)').firstMatch(line)?.group(1);
          if (name != null) devices.add((id: name, name: name));
        }
        return devices;
      } finally {
        probe.kill();
      }
    }
    final root = Directory('/sys/class/video4linux');
    if (!await root.exists()) return [];
    final devices = <CameraDevice>[];
    await for (final entry in root.list()) {
      final node = path.basename(entry.path);
      if (!RegExp(r'^video\d+$').hasMatch(node)) continue;
      final name = await File(path.join(entry.path, 'name')).readAsString();
      devices.add((id: '/dev/$node', name: '${name.trim()} ($node)'));
    }
    devices.sort((a, b) => a.id.compareTo(b.id));
    return devices;
  }

  Future<Process> open(CameraDevice device) => Process.start(_ffmpeg, [
    '-hide_banner',
    '-nostdin',
    '-loglevel',
    'error',
    if (Platform.isWindows) ...[
      '-f',
      'dshow',
      '-i',
      'video=${device.id}',
    ] else ...[
      '-f',
      'v4l2',
      '-i',
      device.id,
    ],
    ...jpegOutput,
  ]);

  Process? _snapshotProcess;
  int _captureGeneration = 0;

  void cancelSnapshot() {
    _captureGeneration++;
    _snapshotProcess?.kill();
  }

  Future<Uint8List> snapshot(String? preferredId) async {
    final generation = _captureGeneration;
    final available = await devices();
    if (generation != _captureGeneration) {
      throw StateError('Съёмка остановлена');
    }
    final device = preferredId == null
        ? available.firstOrNull
        : available.where((d) => d.id == preferredId).firstOrNull;
    if (device == null) throw const CameraUnavailable('Камера не найдена');
    final capture = await open(device);
    _snapshotProcess = capture;
    unawaited(capture.stderr.drain<void>());
    try {
      if (generation != _captureGeneration) {
        throw StateError('Съёмка остановлена');
      }
      return await jpegFrames(capture.stdout).first
          .timeout(const Duration(seconds: 10));
    } finally {
      capture.kill();
      await capture.exitCode.timeout(
        const Duration(seconds: 2),
        onTimeout: () {
          capture.kill(ProcessSignal.sigkill);
          return capture.exitCode;
        },
      );
      _snapshotProcess = null;
    }
  }

  static const jpegOutput = [
    '-an',
    '-vf',
    "fps=6,scale=w='min(960,iw)':h='min(720,ih)':force_original_aspect_ratio=decrease",
    '-c:v',
    'mjpeg',
    '-q:v',
    '4',
    '-threads',
    '1',
    '-f',
    'image2pipe',
    'pipe:1',
  ];
}

/// FFmpeg emits complete, sequential JPEG images. Pipe chunks may split markers.
Stream<Uint8List> jpegFrames(Stream<List<int>> input) async* {
  final frame = BytesBuilder(copy: true);
  var previous = -1, started = false;
  await for (final chunk in input) {
    var from = 0;
    for (var i = 0; i < chunk.length; i++) {
      final value = chunk[i];
      if (!started && previous == 0xff && value == 0xd8) {
        started = true;
        frame.addByte(0xff);
        from = i;
      }
      if (started && previous == 0xff && value == 0xd9) {
        frame.add(chunk.sublist(from, i + 1));
        if (frame.length > 2 * 1024 * 1024) {
          throw const FormatException('Слишком большой кадр камеры');
        }
        yield frame.takeBytes();
        started = false;
        from = i + 1;
      }
      previous = value;
    }
    if (started) {
      frame.add(chunk.sublist(from));
      if (frame.length > 2 * 1024 * 1024) {
        throw const FormatException('Слишком большой кадр камеры');
      }
    }
  }
}

class CameraUnavailable implements Exception {
  const CameraUnavailable(this.message);
  final String message;
  @override
  String toString() => message;
}
