part of 'settings_page.dart';

class _SettingsGroupEyebrow extends StatelessWidget {
  const _SettingsGroupEyebrow(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 7),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          fontSize: 12,
          color: p.textSubtle,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}

class _SettingsMenuEntry {
  const _SettingsMenuEntry({
    required this.icon,
    required this.iconColor,
    required this.iconBackground,
    required this.title,
    required this.onTap,
    this.value,
  });

  final IconData icon;
  final Color iconColor;
  final Color iconBackground;
  final String title;
  final String? value;
  final VoidCallback onTap;
}

class _SettingsMenuCard extends StatelessWidget {
  const _SettingsMenuCard({required this.items});

  final List<_SettingsMenuEntry> items;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    return Container(
      decoration: BoxDecoration(
        color: p.elevated,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: p.hairline),
        boxShadow: p.cardShadow,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                thickness: 1,
                indent: 62,
                endIndent: 16,
                color: p.hairline,
              ),
            Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: items[i].onTap,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 13,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: items[i].iconBackground,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          items[i].icon,
                          size: 18,
                          color: items[i].iconColor,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(child: _MenuLabel(items[i])),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 19,
                        color: p.textSubtle,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _MenuLabel extends StatelessWidget {
  const _MenuLabel(this.entry);
  final _SettingsMenuEntry entry;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final theme = Theme.of(context).textTheme;
    final title = Text(
      entry.title,
      style: theme.bodyMedium?.copyWith(
        fontSize: 15,
        color: p.textPrimary,
        fontWeight: FontWeight.w600,
      ),
    );
    if (entry.value?.isNotEmpty != true) return title;
    final value = Text(
      entry.value!,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.bodySmall?.copyWith(color: p.textSubtle),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (entry.title.length > 9 ||
            MediaQuery.textScalerOf(context).scale(15) > 18 ||
            constraints.maxWidth < 210) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [title, value],
          );
        }
        return Row(
          children: [
            title,
            const SizedBox(width: 12),
            Expanded(
              child: Align(alignment: Alignment.centerRight, child: value),
            ),
          ],
        );
      },
    );
  }
}
