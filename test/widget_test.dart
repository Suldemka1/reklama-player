import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reklama/library.dart';

void main() {
  test('Повторная очередь использует кеш, автономный запуск восстанавливает порядок', () async {
    final root = await Directory.systemTemp.createTemp('tvsi-cache');
    final store = Library(root);
    final source = MediaSource();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final endpoint = Uri.parse('http://127.0.0.1:${server.port}/playlist');
    final data = utf8.encode('demo media');
    var transfers = 0;
    var corrupt = false;
    final item = {
      'title': 'Эфир',
      'category': 'Демо',
      'seconds': 4,
      'url': 'media',
      'bytes': data.length,
      'sha256': sha256.convert(data).toString(),
    };
    server.listen((r) async {
      if (r.uri.path == '/playlist') {
        r.response.write(
          jsonEncode({
            'version': 1,
            'items': [item, item],
          }),
        );
      } else {
        transfers++;
        r.response.add(corrupt ? List.filled(data.length, 42) : data);
      }
      await r.response.close();
    });
    addTearDown(() async {
      source.client.close(force: true);
      store.db.close();
      await server.close(force: true);
      await root.delete(recursive: true);
    });
    final queue = await source.fetch(endpoint);
    expect(await source.cache(store, queue.clips.first, endpoint), isTrue);
    expect(await source.cache(store, queue.clips.last, endpoint), isFalse);
    expect(transfers, 1);
    store.write('active', queue.encoded);
    final reopened = Library(root);
    expect((await reopened.restore())!.clips.length, 2);
    reopened.db.close();
    await store
        .file(queue.clips.first)
        .writeAsBytes(List.filled(data.length, 41));
    expect(await store.restore(), isNull);
    corrupt = true;
    await expectLater(
      source.cache(store, queue.clips.first, endpoint),
      throwsFormatException,
    );
    expect(
      store.media.listSync().where((f) => f.path.endsWith('.part')),
      isEmpty,
    );
    corrupt = false;
    expect(await source.cache(store, queue.clips.first, endpoint), isTrue);
    expect((await store.restore())!.version, 1);
  });
}
