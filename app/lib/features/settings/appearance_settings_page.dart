import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/config.dart';
import '../../design_system/design_system.dart';
import 'settings_scaffold.dart';

/// Merged General & Appearance subpage (Display & Reading + Chat Interaction).
class GeneralAppearanceSettingsPage extends ConsumerWidget {
  const GeneralAppearanceSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.talaria;
    final config = ref.watch(configProvider);
    final prefs = ref.watch(displayPrefs);
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    return SettingsScaffold(
      title: '通用与外观',
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + bottomInset),
        children: [
          TalariaSectionCard(
            title: '显示与阅读',
            children: [
              TalariaSegmentedRow<String>(
                label: '主题',
                value: config.themeMode,
                options: const [('system', '自动'), ('light', '浅色'), ('dark', '深色')],
                onChanged: (mode) => ref.read(configProvider.notifier).setThemeMode(mode),
              ),
              Divider(height: 22, color: p.hairline),
              TalariaSegmentedRow<String>(
                label: '字号',
                value: prefs['font'] ?? '标准',
                options: const [('标准', '标准'), ('大', '大'), ('特大', '特大')],
                onChanged: (v) => ref.read(displayPrefs.notifier).set('font', v),
              ),
            ],
          ),
          const SizedBox(height: 18),
          TalariaSectionCard(
            title: '对话交互',
            children: [
              TalariaSegmentedRow<String>(
                label: '工具调用',
                value: prefs['tools'] ?? '显示',
                options: const [('显示', '显示'), ('折叠', '折叠'), ('隐藏', '隐藏')],
                onChanged: (v) => ref.read(displayPrefs.notifier).set('tools', v),
              ),
              Divider(height: 22, color: p.hairline),
              TalariaSegmentedRow<String>(
                label: '生成时发送',
                value: prefs['interrupt'] ?? '排队',
                options: const [('排队', '排队'), ('直接插嘴', '直接插嘴')],
                onChanged: (v) => ref.read(displayPrefs.notifier).set('interrupt', v),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
