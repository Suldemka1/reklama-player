import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:reklama/playback.dart';
import 'package:reklama/screen_login.dart';
import 'package:reklama/station.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final address = Platform.environment['TVSI_TEST_SERVER'];
  testWidgets('Вход через форму и воспроизведение с настоящего API', (
    tester,
  ) async {
    MediaKit.ensureInitialized();
    final root = await Directory.systemTemp.createTemp('tvsi-screen-login');
    final station = Station();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) => Scaffold(
            body: Column(
              children: [
                Expanded(child: PlaybackView(station.playback)),
                ElevatedButton(
                  onPressed: () => showDialog<void>(
                    context: ctx,
                    builder: (_) => ScreenLoginDialog(station),
                  ),
                  child: const Text('Открыть вход'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await station.start(directory: root).timeout(const Duration(seconds: 10));
    await tester.tap(find.text('Открыть вход'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), address!);
    await tester.enterText(
      fields.at(1),
      Platform.environment['TVSI_TEST_LOGIN']!,
    );
    await tester.enterText(
      fields.at(2),
      Platform.environment['TVSI_TEST_PASSWORD']!,
    );
    await tester.tap(find.text('Войти'));
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (find.byType(ScreenLoginDialog).evaluate().isNotEmpty &&
        DateTime.now().isBefore(deadline)) {
      await tester.pump(const Duration(milliseconds: 100));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(find.byType(ScreenLoginDialog), findsNothing);
    expect(station.signedIn, isTrue);
    expect(station.current, isNotNull);
    await station
        .playback
        .controllers[station.playback.front]
        .waitUntilFirstFrameRendered
        .timeout(const Duration(seconds: 15));
    await station.logout();
    expect(station.signedIn, isFalse);
    expect(station.current, isNull);
    await tester.pumpWidget(const SizedBox());
    await station.shutdown();
    station.dispose();
    await root.delete(recursive: true);
  }, skip: address == null);
}
