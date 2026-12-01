import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:reklama/camera_capture.dart';
import 'package:reklama/camera_dialog.dart';
import 'package:reklama/playback.dart';
import 'package:reklama/station.dart';

class FixtureCamera extends DesktopCamera {
  FixtureCamera(this.file);
  final String file;
  @override
  Future<List<CameraDevice>> devices() async => [
    (id: 'fixture', name: 'Тестовая камера'),
  ];
  @override
  Future<Process> open(CameraDevice device) => Process.start('ffmpeg', [
    '-hide_banner',
    '-nostdin',
    '-loglevel',
    'error',
    '-re',
    '-loop',
    '1',
    '-framerate',
    '6',
    '-i',
    file,
    ...DesktopCamera.jpegOutput,
  ]);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  testWidgets('Предпросмотр, снимок, пересъёмка и анализ через API', (
    tester,
  ) async {
    MediaKit.ensureInitialized();
    final root = await Directory.systemTemp.createTemp('tvsi-camera');
    final station = Station();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) => Scaffold(
            body: Column(
              children: [
                Expanded(child: PlaybackView(station.playback)),
                TextButton(
                  onPressed: () => showDialog<void>(
                    context: ctx,
                    builder: (_) => CameraDialog(
                      station,
                      camera: FixtureCamera(env['TVSI_TEST_PHOTO']!),
                    ),
                  ),
                  child: const Text('Камера'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    Future<void> waitFor(bool Function() condition) async {
      final limit = DateTime.now().add(const Duration(seconds: 15));
      while (!condition() && DateTime.now().isBefore(limit)) {
        await tester.pump(const Duration(milliseconds: 40));
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
      expect(condition(), isTrue);
    }

    await station.start(directory: root);
    await station.login(
      env['TVSI_TEST_SERVER']!,
      env['TVSI_TEST_LOGIN']!,
      env['TVSI_TEST_PASSWORD']!,
    );
    await tester.tap(find.text('Камера'));
    for (var i = 0; i < 2; i++) {
      await waitFor(
        () => find
            .widgetWithText(FilledButton, 'Сделать фото')
            .evaluate()
            .any((e) => (e.widget as FilledButton).onPressed != null),
      );
      await tester.tap(find.text('Сделать фото'));
      await tester.pump();
      if (i == 0) await tester.tap(find.text('Переснять'));
    }
    await tester.tap(find.text('Отправить на анализ'));
    await waitFor(
      () => find
          .text('Снимок отправлен. Показ по расписанию.')
          .evaluate()
          .isNotEmpty,
    );
    await tester.tap(find.text('Закрыть'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpWidget(const SizedBox());
    await station.shutdown();
    station.dispose();
    await root.delete(recursive: true);
  }, skip: env['TVSI_TEST_PHOTO'] == null || env['TVSI_TEST_SERVER'] == null);
}
