import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'src/core/config/app_platform.dart';
import 'src/core/l10n/app_preferences_providers.dart';
import 'src/core/l10n/seas_strings.dart';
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

class SeasApp extends ConsumerWidget {
  const SeasApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final locale = ref.watch(appLocaleProvider);
    final themeMode = ref.watch(appThemeModeProvider);

    return MaterialApp(
      title: 'SEAS OMR — Smart Examination & Assessment System',
      debugShowCheckedModeBanner: false,
      locale: locale,
      supportedLocales: const <Locale>[Locale('ar'), Locale('en')],
      localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
        SeasStrings.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: SeasTheme.light(isDesktop: AppPlatform.isDesktop, locale: locale),
      darkTheme: SeasTheme.dark(isDesktop: AppPlatform.isDesktop, locale: locale),
      themeMode: themeMode,
      // Authenticated Multi-Role Gate (6 Commercial Roles: Cloud SaaS + Bounded Offline).
      home: const SeasAuthGate(),
    );
  }
}
