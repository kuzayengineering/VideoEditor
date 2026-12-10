import 'package:flutter_test/flutter_test.dart';
import 'package:video_editor/model/text_date.dart';

void main() {
  test('reads dates written in titles', () {
    final want = DateTime(2026, 12, 10, 12);
    for (final s in [
      'December 10, 2026',
      'Dec 10 2026',
      'Dec. 10th, 2026',
      'Our trip\nDecember 10, 2026',
      '10 December 2026',
      '10th of December, 2026',
      '12/10/2026',
      '2026-12-10',
    ]) {
      expect(dateInText(s), want, reason: s);
    }
  });

  test('ignores text without a whole date', () {
    for (final s in [
      'Hello',
      'December 2026',
      'May the best win',
      '2/30/2026',
    ]) {
      expect(dateInText(s), isNull, reason: s);
    }
  });
}
