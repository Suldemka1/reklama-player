import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

const cacheBudget = 10 * 1024 * 1024 * 1024;

class Clip {
  Clip.fromJson(Map<String, dynamic> json)
    : title = json['title'] as String,
      category = json['category'] as String,
      seconds = json['seconds'] as int,
      url = json['url'] as String,
      bytes = json['bytes'] as int,
      hash = json['sha256'] as String {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(hash) ||
        bytes <= 0 ||
        bytes > cacheBudget ||
        seconds <= 0 ||
        title.isEmpty ||
        url.isEmpty) {
      throw const FormatException('Некорректная запись в очереди');
    }
  }
  final String title, category, url, hash;
  final int seconds, bytes;
  Map<String, dynamic> toJson() => {
    'title': title,
    'category': category,
    'seconds': seconds,
    'url': url,
    'bytes': bytes,
    'sha256': hash,
  };
}

class Schedule {
  Schedule(this.version, this.clips, [this.day]) {
    if (clips.length > 1000 || version < 1) {
      throw const FormatException('Некорректная очередь');
    }
  }
  factory Schedule.fromJson(Map<String, dynamic> json) {
    final version = json['version'] as int;
    return Schedule(
      version,
      (json['items'] as List).map((v) => Clip.fromJson(v)).toList(),
      json['daily'] == null ? null : DayPlan(version, json['daily']),
    );
  }
  final int version;
  final List<Clip> clips;
  final DayPlan? day;
  late final String encoded = jsonEncode({'version': version, 'items': clips});
}

class DayPlan {
  DayPlan(this.version, Map<String, dynamic> data)
    : offset = data['offsetMinutes'] as int,
      catalog = (data['catalog'] as List).map((v) => Clip.fromJson(v)).toList(),
      encoded = jsonEncode({'version': version, 'daily': data}) {
    Schedule resolve(List indices) =>
        Schedule(version, indices.map((i) => catalog[i as int]).toList());
    fallback = resolve(data['fallback']);
    final queues = (data['queues'] as Map<String, dynamic>).map(
      (id, refs) => MapEntry(id, resolve(refs)),
    );
    for (final slot in data['slots']) {
      final start = slot['start'] as int, end = slot['end'] as int;
      if (start < 0 ||
          end < 0 ||
          start >= 1440 ||
          end >= 1440 ||
          start == end) {
        throw const FormatException('Некорректное время показа');
      }
      slots.add((start: start, end: end, queue: queues[slot['playlistId']]!));
    }
  }
  final int version, offset;
  final List<Clip> catalog;
  final String encoded;
  late final Schedule fallback;
  final slots = <({int start, int end, Schedule queue})>[];

  int _minute(DateTime now) {
    final local = now.toUtc().add(Duration(minutes: offset));
    return local.hour * 60 + local.minute;
  }

  Schedule at(DateTime now) {
    final minute = _minute(now);
    for (final s in slots) {
      if (s.start < s.end
          ? minute >= s.start && minute < s.end
          : minute >= s.start || minute < s.end) {
        return s.queue;
      }
    }
    return fallback;
  }

  Duration untilBoundary(DateTime now) {
    final minute = _minute(now);
    var remaining = 1440;
    for (final s in slots) {
      for (final boundary in [s.start, s.end]) {
        final ahead = (boundary - minute) % 1440;
        if (ahead > 0 && ahead < remaining) remaining = ahead;
      }
    }
    return Duration(minutes: remaining) -
        Duration(
          seconds: now.toUtc().second,
          milliseconds: now.millisecond,
          microseconds: now.microsecond,
        );
  }
}

class Library {
  Library(this.root) : db = sqlite3.open(p.join(root.path, 'player.sqlite')) {
    db.execute(
      'CREATE TABLE IF NOT EXISTS state (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
    );
    db.execute(
      'CREATE TABLE IF NOT EXISTS plays (hash TEXT PRIMARY KEY, total INTEGER NOT NULL)',
    );
  }
  final Directory root;
  final Database db;
  final _verified = <String, DateTime>{};
  Directory get media => Directory(p.join(root.path, 'media'));
  File file(Clip clip) => File(p.join(media.path, '${clip.hash}.mp4'));
  String? read(String key) =>
      db.select('SELECT value FROM state WHERE key=?', [
            key,
          ]).firstOrNull?['value']
          as String?;
  void write(String key, String value) =>
      db.execute('INSERT OR REPLACE INTO state VALUES (?,?)', [key, value]);
  void saveAccount(
    String address,
    String login,
    String screen,
    String refresh,
  ) {
    db.execute('BEGIN');
    try {
      write('api', address);
      write('screen', screen);
      write('login', login);
      write('refresh', refresh);
      db.execute("DELETE FROM state WHERE key IN ('active', 'index', 'daily')");
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  DayPlan? restoreDay() {
    final value = read('daily');
    if (value == null) return null;
    final data = jsonDecode(value);
    return DayPlan(data['version'], data['daily']);
  }

  void saveDay(DayPlan? day) {
    if (day == null) {
      db.execute("DELETE FROM state WHERE key='daily'");
    } else {
      write('daily', day.encoded);
    }
  }

  int get plays =>
      db.select('SELECT coalesce(sum(total),0) AS n FROM plays').first['n']
          as int;
  void completed(Clip clip) => db.execute(
    'INSERT INTO plays VALUES (?,1) ON CONFLICT(hash) DO UPDATE SET total=total+1',
    [clip.hash],
  );
  Future<bool> valid(Clip clip) async {
    final local = file(clip);
    final stat = await local.stat();
    if (stat.type != FileSystemEntityType.file || stat.size != clip.bytes) {
      _verified.remove(clip.hash);
      return false;
    }
    if (_verified[clip.hash] == stat.modified) return true;
    if ((await sha256.bind(local.openRead()).first).toString() != clip.hash) {
      _verified.remove(clip.hash);
      return false;
    }
    _verified[clip.hash] = stat.modified;
    return true;
  }

  Future<Schedule?> restore() async {
    final saved = read('active');
    if (saved == null) return null;
    final schedule = Schedule.fromJson(jsonDecode(saved));
    for (final clip in schedule.clips) {
      if (!await valid(clip)) return null;
    }
    return schedule;
  }
}

class LoginRequired implements Exception {
  @override
  String toString() => 'Требуется вход экрана';
}

class ScreenTokens {
  ScreenTokens.fromJson(Map<String, dynamic> data)
    : screen = data['screenId'] as String,
      access = data['accessToken'] as String,
      refresh = data['refreshToken'] as String,
      expires = DateTime.parse(data['expiresAt'] as String);
  final String screen, access, refresh;
  final DateTime expires;
}

class MediaSource {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
  static const timeout = Duration(seconds: 15);
  ScreenTokens? tokens;
  Uri? server;

  Future<Map<String, dynamic>> post(Uri uri, Map<String, String> body) async {
    final request = await client.postUrl(uri).timeout(timeout);
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    request.add(utf8.encode(jsonEncode(body)));
    final response = await request.close().timeout(timeout);
    if (response.statusCode == 401) {
      await response.drain<void>().timeout(timeout);
      throw LoginRequired();
    }
    if (response.statusCode == 204) {
      await response.drain<void>().timeout(timeout);
      return {};
    }
    if (response.statusCode != 200) {
      await response.drain<void>().timeout(timeout);
      throw HttpException('HTTP ${response.statusCode}');
    }
    return jsonDecode(
      await response.timeout(timeout).transform(utf8.decoder).join(),
    ) as Map<String, dynamic>;
  }

  Future<Schedule?> analyzePhoto(
    Uri origin,
    String token,
    Uint8List jpeg,
  ) async {
    if (origin.origin != server?.origin) throw LoginRequired();
    final request = await client
        .postUrl(origin.resolve('/analyzer'))
        .timeout(timeout);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    request.headers.set(HttpHeaders.contentTypeHeader, 'image/jpeg');
    request.contentLength = jpeg.length;
    request.add(jpeg);
    final response = await request.close().timeout(timeout);
    final body = await response.timeout(timeout).transform(utf8.decoder).join();
    if (response.statusCode == 401) throw LoginRequired();
    if (response.statusCode == 204) return null;
    if (response.statusCode == 429) {
      throw const HttpException('Сервер занят. Попробуйте ещё раз.');
    }
    if (response.statusCode != 200) {
      throw HttpException(
        'Не удалось обработать снимок (HTTP ${response.statusCode})',
      );
    }
    if (body.trim().isEmpty) return null;
    final data = jsonDecode(body);
    if (data == null) return null;
    final playlist = Schedule.fromJson(data as Map<String, dynamic>);
    return playlist.clips.isEmpty ? null : playlist;
  }

  Future<HttpClientResponse> get(Uri uri) async {
    if (!{'http', 'https'}.contains(uri.scheme) || uri.host.isEmpty) {
      throw const FormatException('Нужен адрес HTTP или HTTPS');
    }
    final request = await client.getUrl(uri).timeout(timeout);
    request.followRedirects = false;
    if (tokens != null && server?.origin == uri.origin) {
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${tokens!.access}',
      );
    }
    final response = await request.close().timeout(timeout);
    if (response.statusCode == 401) {
      await response.drain<void>().timeout(timeout);
      throw LoginRequired();
    }
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>().timeout(timeout);
      throw HttpException('HTTP ${response.statusCode}');
    }
    return response;
  }

  Future<Schedule> fetch(Uri endpoint) async {
    final response = await get(
      endpoint.replace(
        queryParameters: {...endpoint.queryParameters, 'daily': '1'},
      ),
    );
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(timeout)) {
      if (buffer.length + chunk.length > 32 * 1024 * 1024) {
        throw const FormatException('Слишком большой манифест');
      }
      buffer.add(chunk);
    }
    return Schedule.fromJson(jsonDecode(utf8.decode(buffer.takeBytes())));
  }

  Future<bool> cache(Library library, Clip clip, Uri endpoint) async {
    if (await library.valid(clip)) return false;
    await library.media.create(recursive: true);
    final target = library.file(clip);
    final part = File('${target.path}.$pid.part');
    try {
      final response = await get(endpoint.resolve(clip.url));
      final sink = part.openWrite();
      var received = 0;
      try {
        await for (final chunk in response.timeout(timeout)) {
          received += chunk.length;
          if (received > clip.bytes) {
            throw const FormatException('Превышен размер ролика');
          }
          sink.add(chunk);
          await sink.flush();
        }
      } finally {
        await sink.close();
      }
      if (received != clip.bytes ||
          (await sha256.bind(part.openRead()).first).toString() != clip.hash) {
        throw const FormatException('Проверка SHA-256 или размера не пройдена');
      }
      await part.rename(target.path);
      return true;
    } finally {
      if (await part.exists()) await part.delete();
    }
  }
}
