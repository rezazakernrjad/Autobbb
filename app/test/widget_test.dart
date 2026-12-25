import 'package:flutter_test/flutter_test.dart';

import 'package:bbb_controller/main.dart';

void main() {
  testWidgets('App shows controller title', (WidgetTester tester) async {
    await tester.pumpWidget(const MyApp());
    expect(find.text('Auto BBB Controller'), findsOneWidget);
    expect(find.text('Bluetooth Initializing...'), findsOneWidget);
  });
}
