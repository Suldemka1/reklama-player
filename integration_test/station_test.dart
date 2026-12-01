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
  testWidgets('Видео, горячая смена очереди и показ без сервера', (
    tester,
  ) async {
    MediaKit.ensureInitialized();
    final root = await Directory.systemTemp.createTemp('tvsi-integration');
    final server = DemoServer();
    await server.start();
    addTearDown(server.close);
    final s = Station();
    await tester.pumpWidget(MaterialApp(home: PlaybackView(s.playback)));
    await s.start(directory: root, endpoint: server.endpoint);
    expect(s.fatal, isNull);
    expect(s.current, isNull);
    await s.login(server.endpoint.origin, 'test', 'demo');
    expect(s.active?.version, 1);
    expect(s.downloads, 3);
    await s.playback.controllers[s.playback.front].waitUntilFirstFrameRendered
        .timeout(const Duration(seconds: 15));
    // Inspect all three cuts, including the wrap to the first clip. The decoded
    // standby player must become the visible one without being reopened.
    for (var cut = 0; cut < 3; cut++) {
      final next = s.active!.clips[(s.index + 1) % s.active!.clips.length];
      final standby = s.playback.players[1 - s.playback.front];
      await s.playback.prepare(s.library.file(next).uri);
      expect(standby.state.playing, isFalse);
      expect(standby.state.width, greaterThan(0));
      await s.player.seek(
        s.player.state.duration - const Duration(milliseconds: 500),
      );
      final timeout = DateTime.now().add(const Duration(seconds: 5));
      while (s.player != standby && DateTime.now().isBefore(timeout)) {
        await tester.pump(const Duration(milliseconds: 20));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(s.player, same(standby));
      expect(s.current!.hash, next.hash);
    }
    expect(s.index, 0);
    await s.player.pause();
    final previous = s.current!.hash;
    server.version++;
    await s.sync();
    expect(s.current!.hash, previous);
    expect(s.pending?.version, 2);
    expect(s.downloads, 4);
    expect(s.hits, 3);
    server.online = false;
    await s.sync();
    expect(s.online, isFalse);
    await s.player.seek(Duration(seconds: s.current!.seconds - 1));
    await s.player.play();
    final until = DateTime.now().add(const Duration(seconds: 12));
    while (s.active?.version != 2 && DateTime.now().isBefore(until)) {
      await tester.pump(const Duration(milliseconds: 100));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(s.active?.version, 2);
    expect(s.plays, 4);
    expect((await s.library.restore())?.version, 2);
    await tester.pumpWidget(const SizedBox());
    await s.shutdown();
    s.dispose();

    final restarted = Station();
    await tester.pumpWidget(
      MaterialApp(home: PlaybackView(restarted.playback)),
    );
    await restarted.start(directory: root, endpoint: server.endpoint);
    expect(restarted.active?.version, 2);
    expect(restarted.online, isFalse);
    expect(restarted.downloads, 0);
    await restarted
        .playback
        .controllers[restarted.playback.front]
        .waitUntilFirstFrameRendered
        .timeout(const Duration(seconds: 15));
    // Revoking all assignments stops this screen at the next clip boundary.
    server.online = true;
    server.assigned = false;
    server.version++;
    await restarted.sync();
    expect(restarted.pending!.clips, isEmpty);
    await restarted.advance();
    expect(restarted.current, isNull);
    expect((await restarted.library.restore())!.clips, isEmpty);
    server.assigned = true;
    await restarted.sync();
    expect(restarted.current, isNotNull);
    server.authorized = false;
    await restarted.sync();
    expect(restarted.signedIn, isFalse);
    expect(restarted.current, isNull);
    expect(await restarted.library.restore(), isNull);
    await tester.pumpWidget(const SizedBox());
    await restarted.shutdown();
    restarted.dispose();
    await root.delete(recursive: true);
  });
}
