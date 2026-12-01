import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import 'playback.dart';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'library.dart';
import 'camera_capture.dart';

class Station extends ChangeNotifier {
  Station({DateTime Function()? clock, DesktopCamera? camera})
    : _clock = clock ?? DateTime.now,
      camera = camera ?? DesktopCamera();
  final DesktopCamera camera;
  static const autoIntervals = [0, 10, 30, 60, 300];
  int autoSeconds = 0;
  String autoStatus = '';
  String? preferredCamera;
  int _autoGeneration = 0;
  Timer? _autoTimer;
  Future<void>? _autoJob;
  Future<Uint8List>? _snapshot;
  bool _manualCamera = false;
  Schedule? _recommendation;
  int _recommendationIndex = 0;
  Clip? _inserted;
  Clip? get _nextRecommended {
    final clips = _recommendation?.clips;
    return clips != null && _recommendationIndex < clips.length
        ? clips[_recommendationIndex]
        : null;
  }

  Future<void> _cacheIdle = Future.value();
  Future<void> _withCache(Future<void> Function() action) {
    final task = _cacheIdle.then((_) => action());
    _cacheIdle = task.then<void>((_) {}, onError: (Object _) {});
    return task;
  }

  String get _settingsKey => 'audience:${server.origin}:$_screen';
  final DateTime Function() _clock;
  static const defaultApi = 'https://board.digitalpolytech.ru/playlists/current';
  final source = MediaSource();
  String loginName = '', _refresh = '', _screen = '';
  bool get signedIn => _refresh.isNotEmpty;
  Uri get server => Uri.parse(Uri.parse(api).origin);
  final playback = ClipPlayback();
  Player get player => playback.player;
  Future<void>? _presentation;
  late final Library library;
  RandomAccessFile? _lock;
  bool _hasLibrary = false;
  bool _closed = false;
  bool _changingSource = false;
  Future<void>? _startup, _sync, _advance;
  Schedule? active, pending;
  DayPlan? _day;
  Timer? _boundary;
  int index = 0, downloads = 0, hits = 0, plays = 0, cacheBytes = 0;
  bool busy = false, ready = false, switching = false, online = false;
  String api = defaultApi, status = 'Подготовка плеера', playbackIssue = '';
  String? fatal;
  DateTime? lastSync;
  Clip? get current =>
      _inserted ??
      (active?.clips.isNotEmpty == true ? active!.clips[index] : null);
  final _subscriptions = <StreamSubscription<dynamic>>[];
  Timer? _poll, _retry;

  Future<void> start({Directory? directory, Uri? endpoint}) =>
      _startup ??= _start(directory, endpoint);

  Future<void> _start(Directory? directory, Uri? endpoint) async {
    try {
      final root = directory ?? await getApplicationSupportDirectory();
      await root.create(recursive: true);
      _lock = await File(p.join(root.path, 'station.lock'))
          .open(mode: FileMode.append);
      try {
        await _lock!.lock(FileLock.exclusive);
      } on FileSystemException {
        throw StateError('Для этого хранилища уже открыт другой плеер');
      }
      if (Platform.isLinux) {
        final permissions = await Process.run('chmod', [
          '700',
          '--',
          root.path,
        ]);
        if (permissions.exitCode != 0) {
          throw const FileSystemException('Не удалось защитить каталог сеанса');
        }
      }
      library = Library(root);
      _hasLibrary = true;
      await library.media.create(recursive: true);
      await for (final entry in library.media.list()) {
        if (entry is File && entry.path.endsWith('.part')) await entry.delete();
      }
      final saved = library.read('api');
      api =
          endpoint?.toString() ??
          (saved == null || saved.isEmpty ? defaultApi : saved);
      api = server.resolve('/playlists/current').toString();
      loginName = library.read('login') ?? '';
      _screen = library.read('screen') ?? '';
      _refresh = library.read('refresh') ?? '';
      source.server = server;
      plays = library.plays;
      for (final output in playback.players) {
        await output.setVolume(0);
        _subscriptions.add(
          output.stream.completed.listen((done) {
            if (done) unawaited(_completed(output));
          }),
        );
        _subscriptions.add(
          output.stream.error.listen((error) {
            if (output != player) return;
            playbackIssue = error;
            notifyListeners();
            _retry?.cancel();
            _retry = Timer(const Duration(seconds: 2), advance);
          }),
        );
      }
      active = signedIn ? await library.restore() : null;
      if (signedIn) {
        _day = library.restoreDay();
        final due = _day?.at(_clock());
        if (due != null && due.encoded != active?.encoded) {
          var available = true;
          for (final clip in due.clips) {
            if (!await library.valid(clip)) {
              available = false;
              break;
            }
          }
          if (available) {
            _activate(due);
            library.write('index', '0');
          } else {
            active = null;
          }
        }
        _armBoundary();
      }
      if (active?.clips.isNotEmpty == true) {
        index =
            (int.tryParse(library.read('index') ?? '') ?? 0) %
            active!.clips.length;
        await _play();
      }
      ready = true;
      if (signedIn) {
        await sync();
        if (signedIn) _restoreAuto();
      } else {
        status = 'Войдите под учётной записью экрана';
        notifyListeners();
      }
      _poll = Timer.periodic(const Duration(seconds: 10), (_) async {
        await _followClock();
        if (!_closed) await sync();
      });
    } catch (e) {
      fatal = 'Не удалось запустить плеер. $e';
      notifyListeners();
    }
  }

  Future<void> _completed(Player output) async {
    try {
      await _presentation;
    } catch (_) {
      // _play handles an unsuccessful cut and schedules recovery.
      return;
    }
    await _advance;
    if (output == player && output.state.completed) {
      await advance(completed: true);
    }
  }

  Future<void> _play() async {
    final clip = current;
    _retry?.cancel();
    if (clip == null) {
      await playback.stop();
      notifyListeners();
      return;
    }
    playbackIssue = '';
    final resume = _inserted == null
        ? index
        : (index + 1) % active!.clips.length;
    library.write('index', '$resume');
    notifyListeners();
    try {
      _presentation = playback.present(library.file(clip).uri);
      await _presentation;
      notifyListeners();
    } catch (e) {
      playbackIssue = 'Не удалось открыть ролик. $e';
      _retry = Timer(const Duration(seconds: 2), advance);
      notifyListeners();
    } finally {
      _presentation = null;
    }
    _preloadNext();
  }

  void _preloadNext() {
    if (_closed || _presentation != null || current == null) return;
    final remaining = player.state.duration - player.state.position;
    final now = _clock();
    final boundary = _day?.untilBoundary(now);
    final delay = boundary != null && remaining > boundary
        ? boundary
        : remaining;
    final projected = _day?.at(
      now.add(delay.isNegative ? Duration.zero : delay),
    );
    final upcoming = projected == null
        ? pending
        : (projected.encoded == active?.encoded ? null : projected);
    final next = upcoming == null
        ? (_nextRecommended ??
              active!.clips[(index + 1) % active!.clips.length])
        : upcoming.clips.firstOrNull;
    if (next != null) {
      // A failed preload is handled by the normal skip/retry path at the cut.
      playback.prepare(library.file(next).uri).ignore();
    }
  }

  Future<void> advance({bool completed = false}) =>
      _advance ??= _next(completed).whenComplete(() => _advance = null);

  Future<void> _next(bool completed) async {
    if (_closed ||
        _changingSource ||
        switching ||
        _presentation != null ||
        current == null) {
      return;
    }
    switching = true;
    try {
      if (completed && playbackIssue.isEmpty) {
        library.completed(current!);
        plays = library.plays;
      }
      final due = _day?.at(_clock());
      if (due != null) pending = due.encoded == active?.encoded ? null : due;
      if (pending != null) {
        _activate(pending!);
      } else {
        final nextIndex = (index + 1) % active!.clips.length;
        final ad = completed && playbackIssue.isEmpty ? _nextRecommended : null;
        if (ad == null) {
          _recommendation = null;
          _inserted = null;
          index = nextIndex;
        } else {
          _inserted = ad;
          _recommendationIndex++;
          if (active!.clips[nextIndex].hash == ad.hash) index = nextIndex;
          autoStatus = 'Плейлист анализатора · ${ad.title}';
        }
      }
      await _play();
    } finally {
      switching = false;
      notifyListeners();
    }
  }

  void _armBoundary() {
    _boundary?.cancel();
    final day = _day;
    if (day == null || _closed) return;
    _boundary = Timer(day.untilBoundary(_clock()), () {
      _armBoundary();
      unawaited(_followClock());
    });
  }

  Future<void> _followClock() async {
    if (_day == null || _closed || _changingSource) return;
    await _advance;
    try {
      await _presentation;
    } catch (_) {
      // The playback path retries failed decodes.
    }
    final day = _day;
    if (day == null || _closed || _changingSource) return;
    await _offer(day.at(_clock()), switchNow: true);
  }

  Future<void> _offer(Schedule queue, {bool switchNow = false}) async {
    final previous = active;
    if (switchNow &&
        previous != null &&
        previous.version != queue.version &&
        listEquals(
          previous.clips.map((c) => c.hash).toList(),
          queue.clips.map((c) => c.hash).toList(),
        )) {
      // Editing another period should not restart the clip currently on screen.
      library.write('active', queue.encoded);
      active = queue;
    }
    if (current == null && active?.encoded != queue.encoded) {
      _activate(queue);
      await _play();
    } else {
      pending = queue.encoded == active?.encoded ? null : queue;
      if (pending != null && _recommendation != null) {
        _recommendation = null;
        autoStatus = 'Очередь обновлена';
      }
      if (pending != null && switchNow && current != null) {
        final paused = !player.state.playing && !player.state.completed;
        await advance();
        if (paused && current != null) await player.pause();
      } else {
        _preloadNext();
      }
    }
    notifyListeners();
  }

  void _activate(Schedule queue) {
    _recommendation = null;
    _inserted = null;
    library.write('active', queue.encoded);
    active = queue;
    pending = null;
    index = 0;
  }

  Future<void> sync() => _sync ??= _prepare().whenComplete(() => _sync = null);

  Future<void> _prepare() async {
    if (_closed || _changingSource || busy || !ready || !signedIn) return;
    busy = true;
    hits = 0;
    status = 'Запрашиваем очередь';
    notifyListeners();
    try {
      final uri = Uri.parse(api);
      if (source.tokens == null ||
          source.tokens!.expires.isBefore(
            DateTime.now().add(const Duration(minutes: 1)),
          )) {
        await _renewAccess();
      }
      final queue = await source.fetch(uri);
      online = true;
      await _withCache(() async {
        final unique = {
          for (final c in queue.day?.catalog ?? queue.clips) c.hash: c,
        };
        await _makeRoom(unique.values);
        var cursor = 0;
        final clips = unique.values.toList();
        Future<void> worker() async {
          while (cursor < clips.length) {
            final clip = clips[cursor++];
            status = 'Подготовка · ${clip.title}';
            notifyListeners();
            if (await source.cache(library, clip, uri)) {
              downloads++;
            } else {
              hits++;
            }
          }
        }

        await Future.wait([worker(), worker()]);
        await _advance;
        if (queue.day?.encoded != _day?.encoded) {
          library.saveDay(queue.day);
          _day = queue.day;
          _armBoundary();
        }
        await _offer(_day?.at(_clock()) ?? queue, switchNow: _day != null);
      });
      lastSync = DateTime.now();
      status = pending == null
          ? 'Очередь синхронизирована'
          : 'Новая очередь готова';
    } on LoginRequired {
      await _advance;
      await _clearAccount();
    } catch (e) {
      online = false;
      _recommendation = null;
      _preloadNext();
      status = 'Не удалось обновить очередь · $e';
    } finally {
      cacheBytes = 0;
      await for (final entry in library.media.list()) {
        if (entry is File && entry.path.endsWith('.mp4')) {
          cacheBytes += await entry.length();
        }
      }
      busy = false;
      notifyListeners();
    }
  }

  Future<void> _makeRoom(Iterable<Clip> incoming) async {
    final keep = {
      for (final c in _day?.catalog ?? <Clip>[]) c.hash: c.bytes,
      for (final c in incoming) c.hash: c.bytes,
      if (_inserted case final clip?) clip.hash: clip.bytes,
      for (final s in [active, pending, _recommendation])
        for (final c in s?.clips ?? <Clip>[]) c.hash: c.bytes,
    };
    if (keep.values.fold(0, (a, b) => a + b) > cacheBudget) {
      throw const FormatException(
        'Для двух очередей недостаточно места в кеше',
      );
    }
    // Only evict clips outside both playable schedules and the incoming one.
    await for (final entry in library.media.list()) {
      final name = entry.uri.pathSegments.last;
      if (entry is File &&
          name.endsWith('.mp4') &&
          !keep.containsKey(name.split('.').first)) {
        await entry.delete();
      }
    }
  }

  Future<void> _renewAccess() async {
    final expected = _refresh;
    final renewed = ScreenTokens.fromJson(
      await source.post(server.resolve('/auth/refresh'), {
        'refreshToken': expected,
      }),
    );
    if (expected != _refresh || renewed.screen != _screen) {
      throw LoginRequired();
    }
    source.tokens = renewed;
  }

  Future<Schedule?> analyzePhoto(
    Uint8List jpeg, {
    bool Function()? stillEnabled,
  }) async {
    final expected = _refresh;
    final scheduled = active?.encoded;
    bool relevant() =>
        expected == _refresh &&
        !_closed &&
        !_changingSource &&
        (stillEnabled?.call() ?? true) &&
        pending == null &&
        scheduled == active?.encoded &&
        (_day?.at(_clock()).encoded ?? scheduled) == scheduled;
    if (!signedIn || _changingSource || _closed) throw LoginRequired();
    if (jpeg.isEmpty || jpeg.length > 2 * 1024 * 1024) {
      throw const FormatException('Нужен снимок до 2 МБ');
    }
    if (source.tokens == null ||
        source.tokens!.expires.isBefore(
          DateTime.now().add(const Duration(minutes: 1)),
        )) {
      await _renewAccess();
    }
    if (expected != _refresh || _changingSource) throw LoginRequired();
    if (stillEnabled != null && !stillEnabled()) {
      throw StateError('Автосъёмка остановлена');
    }
    final result = await source.analyzePhoto(
      server,
      source.tokens!.access,
      jpeg,
    );
    if (expected != _refresh || _changingSource) throw LoginRequired();
    if (!relevant()) return null;
    if (result == null) {
      if (_recommendation != null) {
        _recommendation = null;
        _preloadNext();
      }
      return null;
    }
    await _withCache(() async {
      if (!relevant() || _recommendation?.encoded == result.encoded) return;
      _recommendation = null;
      await _makeRoom(result.clips);
      final endpoint = Uri.parse(api);
      for (final clip in result.clips) {
        if (!relevant()) return;
        if (endpoint.resolve(clip.url).origin != server.origin) {
          throw const FormatException(
            'Ролик должен находиться на сервере экрана',
          );
        }
        await source.cache(library, clip, endpoint);
      }
      if (!relevant()) return;
      _recommendationIndex = 0;
      _recommendation = result;
      _preloadNext();
    });
    return relevant() ? result : null;
  }

  void _restoreAuto() {
    preferredCamera = library.read('$_settingsKey:camera');
    final seconds = int.tryParse(library.read(_settingsKey) ?? '');
    _setAuto(autoIntervals.contains(seconds) ? seconds! : 0);
  }

  void configureAuto(int seconds) {
    if (!signedIn ||
        !ready ||
        _closed ||
        _changingSource ||
        !autoIntervals.contains(seconds)) {
      return;
    }
    library.write(_settingsKey, '$seconds');
    _setAuto(seconds);
  }

  void rememberCamera(String id) {
    if (!signedIn || _closed || _changingSource || preferredCamera == id) {
      return;
    }
    preferredCamera = id;
    library.write('$_settingsKey:camera', id);
  }

  void _setAuto(int seconds) {
    _autoGeneration++;
    _autoTimer?.cancel();
    camera.cancelSnapshot();
    _recommendation = null;
    autoSeconds = seconds;
    autoStatus = seconds == 0 ? '' : 'Ожидание снимка';
    if (seconds > 0 && !_closed) {
      _autoTimer = Timer.periodic(
        Duration(seconds: seconds),
        (_) => _startAutoShot(),
      );
      _startAutoShot();
    }
    _preloadNext();
    notifyListeners();
  }

  void _startAutoShot() {
    if (_autoJob != null ||
        !_canCapture ||
        !online ||
        current == null ||
        !player.state.playing ||
        pending != null) {
      return;
    }
    _autoJob = _takeAutoShot().whenComplete(() => _autoJob = null);
  }

  bool get _canCapture =>
      autoSeconds > 0 &&
      signedIn &&
      !_closed &&
      !_changingSource &&
      !_manualCamera;

  Future<void> _takeAutoShot() async {
    final generation = _autoGeneration;
    final queue = active!;
    bool enabled() => generation == _autoGeneration && _canCapture;
    bool relevant() =>
        enabled() &&
        online &&
        pending == null &&
        active?.encoded == queue.encoded &&
        (_day?.at(_clock()).encoded ?? queue.encoded) == queue.encoded;
    try {
      autoStatus = 'Съёмка';
      notifyListeners();
      _snapshot = camera.snapshot(preferredCamera);
      final jpeg = await _snapshot!;
      if (!relevant()) return;
      autoStatus = 'Анализ снимка';
      notifyListeners();
      final response = await analyzePhoto(jpeg, stillEnabled: relevant);
      if (!relevant()) return;
      autoStatus = response == null
          ? 'Показ по расписанию'
          : 'После ролика · плейлист анализатора';
    } catch (e) {
      if (enabled()) {
        _recommendation = null;
        _preloadNext();
        autoStatus = 'Автоснимок не обработан · $e';
      }
    } finally {
      _snapshot = null;
      if (enabled()) {
        if (autoStatus == 'Съёмка' || autoStatus == 'Анализ снимка') {
          autoStatus = 'Ожидание снимка';
        }
        notifyListeners();
      }
    }
  }

  Future<bool> pauseForManualCamera() async {
    if (_manualCamera || _closed || !signedIn) return false;
    _manualCamera = true;
    _autoGeneration++;
    camera.cancelSnapshot();
    try {
      await _snapshot;
    } catch (_) {
      /* A cancelled capture releases the device. */
    }
    return true;
  }

  void resumeAutoCamera() {
    _manualCamera = false;
    if (autoSeconds > 0 && _recommendation == null) {
      autoStatus = 'Ожидание снимка';
    }
    notifyListeners();
  }

  Future<void> login(String address, String name, String password) async {
    final parsed = Uri.tryParse(address.trim());
    if (parsed == null ||
        !{'https', 'http'}.contains(parsed.scheme) ||
        parsed.host.isEmpty ||
        parsed.userInfo.isNotEmpty) {
      throw const FormatException('Введите адрес сервера HTTP или HTTPS');
    }
    final target = Uri.parse(parsed.origin);
    if (_closed || _changingSource) throw StateError('Сеанс занят');
    _changingSource = true;
    try {
      await _sync;
      await _advance;
      final result = ScreenTokens.fromJson(
        await source.post(target.resolve('/auth/login'), {
          'login': name.trim(),
          'password': password,
        }),
      );
      final endpoint = target.resolve('/playlists/current').toString();
      _setAuto(0);
      _inserted = null;
      _day = null;
      _boundary?.cancel();
      library.saveAccount(endpoint, name.trim(), result.screen, result.refresh);
      api = endpoint;
      source.server = target;
      source.tokens = result;
      loginName = name.trim();
      _screen = result.screen;
      _refresh = result.refresh;
      active = pending = null;
      index = 0;
      await _play();
    } finally {
      _changingSource = false;
    }
    await sync();
    if (signedIn) _restoreAuto();
  }

  Future<void> _clearAccount() async {
    _setAuto(0);
    _inserted = null;
    preferredCamera = null;
    _day = null;
    _boundary?.cancel();
    library.saveAccount(api, '', '', '');
    source.tokens = null;
    loginName = _screen = _refresh = '';
    active = pending = null;
    index = 0;
    online = false;
    status = 'Войдите под учётной записью экрана';
    await _play();
  }

  Future<void> logout() async {
    if (_changingSource || _closed) return;
    _changingSource = true;
    try {
      await _sync;
      await _advance;
      final credential = _refresh;
      await _clearAccount();
      if (credential.isNotEmpty) {
        try {
          await source.post(server.resolve('/auth/logout'), {
            'refreshToken': credential,
          });
        } on IOException {
          // The local session is already closed when the server is offline.
        } on TimeoutException {
          // A timed-out logout has the same local effect as an offline logout.
        }
      }
    } finally {
      _changingSource = false;
      notifyListeners();
    }
  }

  @override
  void notifyListeners() {
    if (!_closed) super.notifyListeners();
  }

  Future<void> shutdown() async {
    _closed = true;
    _setAuto(0);
    _boundary?.cancel();
    source.client.close(force: true);
    await _startup;
    await _autoJob;
    await _cacheIdle;
    _poll?.cancel();
    for (final sub in _subscriptions) {
      await sub.cancel();
    }
    await _sync;
    await _advance;
    _retry?.cancel();
    await playback.close();
    if (_hasLibrary) library.db.close();
    await _lock?.close();
  }

  @override
  void dispose() {
    if (!_closed) unawaited(shutdown());
    super.dispose();
  }
}
