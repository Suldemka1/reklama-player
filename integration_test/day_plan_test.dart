import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:reklama/playback.dart';
import 'package:reklama/station.dart';

import 'demo_server.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Смена периода во время ролика и ночной запуск без сети', (
    tester,
  ) async {
    MediaKit.ensureInitialized();
    final root = await Directory.systemTemp.createTemp('tvsi-day');
    final server = DemoServer()..daily = true;
    await server.start();
    addTearDown(server.close);
    final timer = Stopwatch();
    final noon = DateTime.utc(2026, 11, 30, 5);
    final morning = Station(
      clock: () => noon.subtract(const Duration(seconds: 3)).add(timer.elapsed),
    );
    Future<void> mount(Station station) async {
      await tester.pumpWidget(
        MaterialApp(home: PlaybackView(station.playback)),
      );
      await station.start(directory: root, endpoint: server.endpoint);
      expect(station.fatal, isNull);
    }

    Future<void> close(Station station) async {
      await tester.pumpWidget(const SizedBox());
      await station.shutdown();
      station.dispose();
    }

    await mount(morning);
    await morning.login(server.endpoint.origin, 'test', 'demo');
    expect(morning.current?.title, 'Линии степи');
    expect(morning.downloads, 4);
    server.online = false;
    timer.start();
    final deadline = DateTime.now().add(const Duration(seconds: 6));
    while (morning.current?.title != 'На связи' &&
        DateTime.now().isBefore(deadline)) {
      await tester.pump(const Duration(milliseconds: 40));
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
    expect(morning.current?.title, 'На связи');
    expect(morning.plays, 0); // The nine-second clip was cut at noon.
    await close(morning);
    final night = Station(
      clock: () => DateTime.utc(2026, 11, 30, 18),
    ); // 01:00 UTC+7
    await mount(night);
    expect(night.online, isFalse);
    expect(night.current?.title, 'Течение');
    expect(night.downloads, 0);
    await close(night);
    final gap = Station(clock: () => DateTime.utc(2026, 11, 30, 8));
    await mount(gap);
    expect(gap.current, isNull);
    await close(gap);
    await root.delete(recursive: true);
  });
}
