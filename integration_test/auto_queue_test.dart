import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:reklama/camera_capture.dart';
import 'package:reklama/playback.dart';
import 'package:reklama/station.dart';

import 'demo_server.dart';

class TestCamera extends DesktopCamera {
  @override
  Future<Uint8List> snapshot(String? preferredId) async =>
      Uint8List.fromList([255, 216, 255, 217]);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Автоподбор учитывает очередь и отмену ожидающей рекомендации', (
    tester,
  ) async {
    MediaKit.ensureInitialized();
    final root = await Directory.systemTemp.createTemp('tvsi-auto-queue');
    final server = DemoServer();
    await server.start();
    addTearDown(server.close);
    final s = Station(camera: TestCamera());
    await tester.pumpWidget(MaterialApp(home: PlaybackView(s.playback)));
    Future<void> until(bool Function() done) async {
      final deadline = DateTime.now().add(const Duration(seconds: 6));
      while (!done() && DateTime.now().isBefore(deadline)) {
        await tester.pump(const Duration(milliseconds: 30));
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
      expect(done(), isTrue, reason: s.autoStatus);
    }

    await s.start(directory: root);
    await s.login(server.endpoint.origin, 'test', 'demo');
    final clips = s.active!.clips;
    Future<void> finishClip() async {
      final plays = s.plays;
      await s.player.seek(
        s.player.state.duration - const Duration(milliseconds: 350),
      );
      await until(() => s.plays > plays && !s.switching);
    }

    for (final (status, empty) in [(200, false), (204, true), (200, true)]) {
      server.analyzerStatus = status;
      server.emptyBody = empty;
      s.configureAuto(60);
      await until(() => s.autoStatus == 'Показ по расписанию');
      expect(s.current, clips.first);
      s.configureAuto(0);
    }
    await finishClip();
    expect(s.current, clips[1]);
    server.emptyBody = false;
    server.recommendation = [3, 0];
    s.configureAuto(60);
    await until(() => s.autoStatus.startsWith('После ролика'));
    expect(s.current, clips[1]);
    await finishClip();
    expect(s.current!.title, 'Вечер джаза');
    await s.sync();
    await finishClip();
    expect(s.current!.hash, clips[0].hash);
    await finishClip();
    expect(s.current, clips[2]);

    // An empty response also cancels a previously queued playlist.
    await s.analyzePhoto(await s.camera.snapshot(null));
    server.recommendation = null;
    expect(await s.analyzePhoto(await s.camera.snapshot(null)), isNull);
    await finishClip();
    expect(s.current, clips.first);
    server.recommendation = [3, 0];
    s.configureAuto(60);
    await until(() => s.autoStatus.startsWith('После ролика'));
    server.assigned = false;
    await s.sync();
    expect(s.pending!.clips, isEmpty);
    await s.player.seek(
      s.player.state.duration - const Duration(milliseconds: 350),
    );
    await until(() => s.current == null && !s.switching);
    await tester.pumpWidget(const SizedBox());
    await s.shutdown();
    s.dispose();
    await root.delete(recursive: true);
  });
}
