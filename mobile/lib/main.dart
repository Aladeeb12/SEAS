import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'src/core/config/app_platform.dart';
import 'src/core/theme/seas_theme.dart';
import 'src/features/shell/presentation/screens/seas_app_shell.dart';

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
      // Unified Multi-Role Gate: Login -> Admin/Instructor RBAC Shell OR Read-Only Learner/Guardian Portal.
      home: const SeasAuthGate(),
    );
  }
}
