import 'package:flutter_test/flutter_test.dart';
import 'package:reklama/library.dart';

void main() {
  test('Семь периодов суток, включая полночь, используют UTC+7', () {
    final ranges = [
      (360, 540),
      (540, 720),
      (720, 840),
      (840, 1020),
      (1020, 1140),
      (1140, 1380),
      (1380, 360),
    ];
    final data = {
      'offsetMinutes': 420,
      'catalog': [
        for (int i = 0; i < 7; i++)
          {
            'title': '$i',
            'category': 'Демо',
            'seconds': 1,
            'url': '/$i',
            'bytes': 1,
            'sha256': '$i'.padLeft(64, '0'),
          },
      ],
      'fallback': [],
      'slots': [
        for (int i = 0; i < 7; i++)
          {'start': ranges[i].$1, 'end': ranges[i].$2, 'playlistId': '$i'},
      ],
      'queues': {
        for (int i = 0; i < 7; i++) '$i': [i],
      },
    };
    final day = DayPlan(3, data);
    final midnight = DateTime.utc(2026, 11, 29, 17);
    String at(int m) =>
        day.at(midnight.add(Duration(minutes: m))).clips.single.title;
    for (int i = 0; i < 7; i++) {
      expect(at(ranges[i].$1), '$i');
      expect(at(ranges[i].$2 - 1), '$i');
    }
    expect(at(0), '6');
    expect(
      day.untilBoundary(
        midnight.add(const Duration(hours: 22, minutes: 59, seconds: 59)),
      ),
      const Duration(seconds: 1),
    );
    expect(
      day.untilBoundary(midnight.add(const Duration(hours: 23))),
      const Duration(hours: 7),
    );
    data['slots'] = [
      {'start': 1380, 'end': 360, 'playlistId': '6'},
    ];
    expect(
      DayPlan(4, data).at(midnight.add(const Duration(hours: 12))).clips,
      isEmpty,
    );
  });
}
