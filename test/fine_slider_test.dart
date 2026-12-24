import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_editor/ui/fine_slider.dart';

void main() {
  testWidgets('the buttons move it by one and stop at the ends', (t) async {
    var value = 0.5;
    var ends = 0;
    late StateSetter rebuild;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return FineSlider(
                value: value,
                onChanged: (v) => setState(() => value = v),
                onChangeEnd: (_) => ends++,
              );
            },
          ),
        ),
      ),
    );
    expect(find.text('50'), findsOneWidget);
    await t.tap(find.byIcon(Icons.add));
    await t.pump();
    expect(value, closeTo(0.51, 1e-9));
    expect(find.text('51'), findsOneWidget);
    await t.tap(find.byIcon(Icons.remove));
    await t.tap(find.byIcon(Icons.remove));
    await t.pump();
    expect(value, closeTo(0.49, 1e-9));
    expect(ends, 3); // one undo step per tap

    rebuild(() => value = 0.995);
    await t.pump();
    await t.tap(find.byIcon(Icons.add));
    await t.pump();
    expect(value, 1.0);
  });
}
