import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'screens/login_screen.dart';
import 'src/core/config/app_platform.dart';
import 'src/core/theme/seas_theme.dart';
import 'src/features/omr_grading/presentation/screens/sheet_studio_and_omr_lab_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    const ProviderScope(
      child: SeasApp(),
    ),
  );
}

class SeasApp extends StatelessWidget {
  const SeasApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SEAS OMR — نظام أتمتة وتصحيح الاختبارات',
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: SeasTheme.light(isDesktop: AppPlatform.isDesktop),
      // Desktop (Windows/Linux) launches directly into the Cross-Platform Offline OMR Studio
      // without initializing mobile-only camera plugins; Mobile keeps full camera & login flow.
      home: AppPlatform.isDesktop ? const SheetStudioAndOmrLabScreen() : const LoginScreen(),
    );
  }
}
