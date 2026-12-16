import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seas_mobile/main.dart';
import 'package:seas_mobile/src/features/omr_grading/presentation/screens/sheet_studio_and_omr_lab_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('SeasApp and SheetStudioAndOmrLabScreen render cleanly inside ProviderScope', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});

    await tester.pumpWidget(
      const ProviderScope(
        child: SeasApp(),
      ),
    );
    await tester.pump();
    expect(find.byType(SeasApp), findsOneWidget);

    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: SheetStudioAndOmrLabScreen(),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(SheetStudioAndOmrLabScreen), findsOneWidget);
  });
}
