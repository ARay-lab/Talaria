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
    return MaterialApp(
      title: 'Talaria',
      debugShowCheckedModeBanner: false,
      theme: TalariaTheme.light(),
      darkTheme: TalariaTheme.dark(),
      themeMode: themeMode,
      home: const HomeShell(),
    );
  }
}
