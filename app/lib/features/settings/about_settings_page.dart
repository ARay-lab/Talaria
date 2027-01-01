import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/config.dart';
import '../../design_system/design_system.dart';
import 'settings_scaffold.dart';

/// Subpage: About Talaria.
class AboutSettingsPage extends ConsumerWidget {
  const AboutSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final config = ref.watch(configProvider);
    final url = config.baseUrl;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    return SettingsScaffold(
      title: '关于 Talaria',
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + bottomInset),
        children: [
          TalariaSectionCard(
            children: [
              Row(
                children: [
                  const TalariaAppBadge(size: 40, elevated: false),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Talaria',
                          style: textTheme.titleSmall?.copyWith(
                            color: p.textPrimary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '自托管个人助手',
                          style: textTheme.bodySmall?.copyWith(color: p.textMuted),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: p.surfaceSoft,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  'REST/SSE：${config.isConfigured ? '$url/api/v1' : '未配置'}\n'
                  'MCP：${config.isConfigured ? '$url/mcp' : '未配置'}',
                  style: textTheme.labelSmall?.copyWith(
                    color: p.textMuted,
                    fontFamily: 'monospace',
                    height: 1.55,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
