import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:vixeo/app.dart';

void main() {
  testWidgets('Vixeo boots to the wordmark splash while restoring session',
      (WidgetTester tester) async {
    await tester.pumpWidget(const ProviderScope(child: VixeoApp()));
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is Image &&
            w.image is AssetImage &&
            (w.image as AssetImage).assetName ==
                'assets/branding/vixeo_wordmark.png',
      ),
      findsWidgets,
    );
    // Let the intro bumper's timers run out before the test tears down.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
