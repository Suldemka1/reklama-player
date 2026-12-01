import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:reklama/playback.dart';
import 'package:reklama/station.dart';

import 'camera_test.dart' show FixtureCamera;

class CountingCamera extends FixtureCamera {
  CountingCamera(super.file);
  int shots = 0;
  Completer<void>? hold;
  @override
  Future<Uint8List> snapshot(String? preferredId) async {
    shots++;
    final image = await super.snapshot(preferredId);
    await hold?.future;
    return image;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  testWidgets(
    'Пустой ответ анализатора, показ по расписанию и повторная съёмка',
    (tester) async {
      MediaKit.ensureInitialized();
      final root = await Directory.systemTemp.createTemp('tvsi-auto');
      final camera = CountingCamera(env['TVSI_TEST_PHOTO']!);
      final s = Station(camera: camera);
      await tester.pumpWidget(MaterialApp(home: PlaybackView(s.playback)));
      Future<void> until(bool Function() done) async {
        final limit = DateTime.now().add(const Duration(seconds: 18));
        while (!done() && DateTime.now().isBefore(limit)) {
          await tester.pump(const Duration(milliseconds: 30));
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
        expect(done(), isTrue, reason: s.autoStatus);
      }

      await s.start(directory: root);
      await s.login(
        env['TVSI_TEST_SERVER']!,
        env['TVSI_TEST_LOGIN']!,
        env['TVSI_TEST_PASSWORD']!,
      );
      final clips = s.active!.clips;
      expect(s.autoSeconds, 0);
      expect(s.current, clips.first);
      expect(camera.shots, 0);
      s.configureAuto(10);
      await until(() => s.autoStatus == 'Показ по расписанию');
      expect(camera.shots, 1);
      expect(s.current, clips.first);
      await s.player.seek(
        s.player.state.duration - const Duration(milliseconds: 450),
      );
      await until(() => s.current == clips[1] && !s.switching);
      expect(s.index, 1);
      expect(s.plays, 1);
      camera.hold = Completer<void>();
      await until(() => camera.shots == 2);
      s.configureAuto(0);
      camera.hold!.complete();
      await tester.pump(const Duration(milliseconds: 200));
      expect(s.autoStatus, isEmpty);
      await tester.pumpWidget(const SizedBox());
      await s.shutdown();
      s.dispose();
      final restarted = Station(camera: camera);
      await tester.pumpWidget(
        MaterialApp(home: PlaybackView(restarted.playback)),
      );
      await restarted.start(directory: root);
      expect(restarted.autoSeconds, 0);
      expect(camera.shots, 2);
      restarted.configureAuto(30);
      await until(() => camera.shots == 3);
      await tester.pumpWidget(const SizedBox());
      await restarted.shutdown();
      restarted.dispose();
      final resumed = Station(camera: camera);
      await tester.pumpWidget(
        MaterialApp(home: PlaybackView(resumed.playback)),
      );
      await resumed.start(directory: root);
      expect(resumed.autoSeconds, 30);
      await until(() => resumed.autoStatus == 'Показ по расписанию');
      expect(camera.shots, 4);
      resumed.configureAuto(0);
      await tester.pumpWidget(const SizedBox());
      await resumed.shutdown();
      resumed.dispose();
      await root.delete(recursive: true);
    },
    skip: env['TVSI_TEST_AUTO_QUEUE'] != '1',
  );
}
