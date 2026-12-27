import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'core/config.dart';
import 'core/theme.dart';
import 'features/home_shell.dart';

class TalariaApp extends ConsumerWidget {
  const TalariaApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final config = ref.watch(configProvider);
    final themeMode = switch (config.themeMode) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    final factor = switch (ref.watch(displayPrefs)['font']) {
      '大' => 1.12,
      '特大' => 1.25,
      _ => 1.0,
    };
    return MaterialApp(
      builder: (context, child) {
        final media = MediaQuery.of(context);
        final dark = Theme.of(context).brightness == Brightness.dark;
        final overlay = SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
          statusBarBrightness: dark ? Brightness.dark : Brightness.light,
          systemNavigationBarColor: Colors.transparent,
          systemNavigationBarIconBrightness: dark ? Brightness.light : Brightness.dark,
        );
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlay,
          child: MediaQuery(
            data: media.copyWith(textScaler: _ReaderScale(media.textScaler, factor)),
            child: child!,
          ),
        );
      },
      title: 'Talaria',
      debugShowCheckedModeBanner: false,
      theme: TalariaTheme.light(),
      darkTheme: TalariaTheme.dark(),
      themeMode: themeMode,
      home: const HomeShell(),
    );
  }
}

class _ReaderScale extends TextScaler {
  const _ReaderScale(this.system, this.factor);
  final TextScaler system;
  final double factor;
  @override
  double scale(double fontSize) => system.scale(fontSize * factor);
  @override
  double get textScaleFactor => scale(16) / 16;
}
