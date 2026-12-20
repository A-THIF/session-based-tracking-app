import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:session_based_tracking_app/src/views/home_screen.dart';

void main() {
  testWidgets('HomeScreen renders TRACE entry actions', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(home: HomeScreen()),
      ),
    );
    await tester.pump();

    expect(find.text('TRACE'), findsOneWidget);
    expect(find.text('Real-time session tracking'), findsOneWidget);
    expect(find.text('Start a Session'), findsOneWidget);
  });
}
