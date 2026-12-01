import 'package:flutter_test/flutter_test.dart';
import 'package:reklama/camera_capture.dart';

void main() {
  test(
    'Кадры собираются при разделении маркеров между чтениями канала',
    () async {
      final frames = await jpegFrames(
        Stream.fromIterable([
          [0, 255],
          [216, 1, 2, 255],
          [217, 255, 216, 9, 255, 217, 255, 216, 3],
        ]),
      ).toList();
      expect(frames, [
        [255, 216, 1, 2, 255, 217],
        [255, 216, 9, 255, 217],
      ]);
    },
  );
}
