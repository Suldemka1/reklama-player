import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// A real loopback HTTP service. Media travel through the same client and cache
/// as files served by a remote manifest endpoint.
class DemoServer {
  final assets = Directory(p.join(Directory.current.path, "assets", "demo"));
  late final HttpServer _server;
  late final List<dynamic> _catalog;
  var version = 1;
  var online = true;
  var authorized = true;
  var assigned = true;
  var daily = false;
  List<int>? recommendation;
  int analyzerStatus = 200;
  bool emptyBody = false;
  Uri get endpoint =>
      Uri.parse('http://127.0.0.1:${_server.port}/playlists/current');

  Future<void> start() async {
    _catalog = jsonDecode(
      await File(p.join(assets.path, 'catalog.json')).readAsString(),
    );
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((request) async {
      final response = request.response;
      try {
        if (!online) {
          response.statusCode = HttpStatus.serviceUnavailable;
        } else if (request.uri.path == '/auth/login' ||
            request.uri.path == '/auth/refresh') {
          final body = jsonDecode(await utf8.decoder.bind(request).join());
          if (!authorized ||
              !(request.uri.path == '/auth/login'
                  ? body['login'] == 'test' && body['password'] == 'demo'
                  : body['refreshToken'] == 'test-refresh')) {
            response.statusCode = HttpStatus.unauthorized;
          } else {
            response.write(
              jsonEncode({
                'screenId': 'test',
                'accessToken': 'test-access',
                'refreshToken': 'test-refresh',
                'expiresAt': DateTime.now()
                    .toUtc()
                    .add(const Duration(minutes: 30))
                    .toIso8601String(),
              }),
            );
          }
        } else if (!authorized ||
            request.headers.value('authorization') != 'Bearer test-access') {
          response.statusCode = HttpStatus.unauthorized;
        } else if (request.uri.path == '/analyzer') {
          final bytes = await request.fold<int>(
            0,
            (n, block) => n + block.length,
          );
          if (request.method != 'POST' ||
              request.headers.contentType?.mimeType != 'image/jpeg' ||
              bytes == 0) {
            response.statusCode = 400;
          } else {
            response.statusCode = analyzerStatus;
            response.headers.contentType = ContentType.json;
            if (analyzerStatus == 200 && !emptyBody) {
              response.write(
                jsonEncode(
                  recommendation == null
                      ? null
                      : {
                          'version': version,
                          'items': [
                            for (final i in recommendation!)
                              {
                                ..._catalog[i],
                                'url': '/media/${_catalog[i]['url']}',
                              },
                          ],
                        },
                ),
              );
            }
          }
        } else if (request.uri.path == '/playlists/current') {
          final order = !assigned
              ? <int>[]
              : (version.isOdd ? [0, 1, 2] : [3, 2, 1, 0]);
          response.headers.contentType = ContentType.json;
          response.write(
            jsonEncode({
              'version': version,
              if (daily && request.uri.queryParameters['daily'] == '1')
                'daily': {
                  'offsetMinutes': 420,
                  'catalog': [
                    for (final c in _catalog)
                      {...c, 'url': '/media/${c['url']}'},
                  ],
                  'fallback': [],
                  'slots': [
                    {'start': 540, 'end': 720, 'playlistId': 'morning'},
                    {'start': 720, 'end': 840, 'playlistId': 'lunch'},
                    {'start': 1380, 'end': 360, 'playlistId': 'night'},
                  ],
                  'queues': {
                    'morning': [0],
                    'lunch': [1],
                    'night': [2],
                  },
                },
              'items': [
                for (final index in order)
                  {
                    ..._catalog[index],
                    'url': '/media/${_catalog[index]['url']}',
                  },
              ],
            }),
          );
        } else {
          final clip = _catalog
              .where((c) => '/media/${c['url']}' == request.uri.path)
              .firstOrNull;
          if (clip == null) {
            response.statusCode = HttpStatus.notFound;
          } else {
            final data = await File(p.join(assets.path, clip['url']))
                .readAsBytes();
            response.headers.contentType = ContentType('video', 'mp4');
            response.contentLength = data.lengthInBytes;
            response.add(data);
          }
        }
      } finally {
        await response.close();
      }
    });
  }

  Future<void> close() => _server.close(force: true);
}
