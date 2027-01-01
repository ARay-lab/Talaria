import 'package:material_ui/material_ui.dart';

import '../../core/theme.dart';
import '../../core/ui_primitives.dart';
import '../tokens.dart';

/// Uppercase/eyebrow section heading placed above a [TalariaSurfaceCard] or
/// [TalariaMenuCard].
class TalariaSectionEyebrow extends StatelessWidget {
  const TalariaSectionEyebrow(this.text, {super.key});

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

/// Standard Nebula Air elevated card surface (22px radius, hairline border,
/// ambient card shadow).
class TalariaSurfaceCard extends StatelessWidget {
  const TalariaSurfaceCard({
    super.key,
    required this.child,
    this.padding,
    this.margin,
    this.radius = TalariaRadii.lg,
    this.clipBehavior = Clip.antiAlias,
  });

  final Widget child;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double radius;
  final Clip clipBehavior;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    return Container(
      margin: margin,
      decoration: BoxDecoration(
        color: p.elevated,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: p.hairline),
        boxShadow: p.cardShadow,
      ),
      clipBehavior: clipBehavior,
      child: Material(
        type: MaterialType.transparency,
        child: padding == null
            ? child
            : Padding(padding: padding!, child: child),
      ),
    );
  }
}

/// Section wrapper pairing an optional [TalariaSectionEyebrow] with a padded
/// [TalariaSurfaceCard].
class TalariaSectionCard extends StatelessWidget {
  const TalariaSectionCard({
    super.key,
    this.title,
    required this.children,
    this.padding = const EdgeInsets.all(TalariaSpacing.cardPadding),
  });

  final String? title;
  final List<Widget> children;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final eyebrow = title?.trim() ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (eyebrow.isNotEmpty) TalariaSectionEyebrow(eyebrow),
        TalariaSurfaceCard(
          padding: padding,
          clipBehavior: Clip.none,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ],
    );
  }
}

/// Descriptor for one navigation/action row inside [TalariaMenuCard].
class TalariaMenuEntry {
  const TalariaMenuEntry({
    required this.icon,
    required this.iconColor,
    required this.iconBackground,
    required this.title,
    required this.onTap,
    this.value,
    this.key,
    this.enabled = true,
  });

  final Key? key;
  final IconData icon;
  final Color iconColor;
  final Color iconBackground;
  final String title;
  final String? value;
  final VoidCallback? onTap;
  final bool enabled;
}

/// Grouped settings/management menu card shared across Settings and Assistant
/// Management screens. Automatically wraps trailing values beneath the title
/// under narrow widths, long titles, or extra-large accessibility font scaling.
class TalariaMenuCard extends StatelessWidget {
  const TalariaMenuCard({super.key, required this.items});

  final List<TalariaMenuEntry> items;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;

    return TalariaSurfaceCard(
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
            _MenuEntryRow(
              entry: items[i],
              textTheme: textTheme,
            ),
          ],
        ],
      ),
    );
  }
}

class _MenuEntryRow extends StatelessWidget {
  const _MenuEntryRow({
    required this.entry,
    required this.textTheme,
  });

  final TalariaMenuEntry entry;
  final TextTheme textTheme;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final hasValue = entry.value != null && entry.value!.isNotEmpty;
    final titleWidget = Text(
      entry.title,
      style: textTheme.bodyMedium?.copyWith(
        fontSize: 15,
        color: entry.enabled ? p.textPrimary : p.textSubtle,
        fontWeight: FontWeight.w600,
      ),
    );
    final valueWidget = hasValue
        ? Text(
            entry.value!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textTheme.bodySmall?.copyWith(color: p.textSubtle),
          )
        : null;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: entry.key,
        onTap: entry.enabled ? entry.onTap : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          child: Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: entry.iconBackground,
                  borderRadius: BorderRadius.circular(10),
                ),
                alignment: Alignment.center,
                child: Icon(entry.icon, size: 18, color: entry.iconColor),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: valueWidget == null
                    ? titleWidget
                    : LayoutBuilder(
                        builder: (context, constraints) {
                          final shouldStack = entry.title.length > 9 ||
                              MediaQuery.textScalerOf(context).scale(15) > 18 ||
                              constraints.maxWidth < 210;
                          if (shouldStack) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [titleWidget, valueWidget],
                            );
                          }
                          return Row(
                            children: [
                              titleWidget,
                              const SizedBox(width: 12),
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.only(right: 4),
                                  child: Align(
                                    alignment: Alignment.centerRight,
                                    child: valueWidget,
                                  ),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
              ),
              Icon(Icons.chevron_right_rounded, size: 19, color: p.textSubtle),
            ],
          ),
        ),
      ),
    );
  }
}

/// Collapsible card used for advanced/debug configuration blocks.
class TalariaCollapsibleCard extends StatelessWidget {
  const TalariaCollapsibleCard({
    super.key,
    this.toggleKey,
    required this.icon,
    required this.title,
    this.subtitle,
    required this.expanded,
    required this.onToggle,
    required this.children,
  });

  final Key? toggleKey;
  final IconData icon;
  final String title;
  final String? subtitle;
  final bool expanded;
  final VoidCallback onToggle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return TalariaSurfaceCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: Colors.transparent,
            child: InkWell(
              key: toggleKey,
              onTap: onToggle,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                child: Row(
                  children: [
                    Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: p.surfaceSoft,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      alignment: Alignment.center,
                      child: Icon(icon, size: 17, color: p.textMuted),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: textTheme.bodyMedium?.copyWith(
                              fontSize: 14.5,
                              color: p.textPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (subtitle != null && subtitle!.isNotEmpty) ...[
                            const SizedBox(height: 1),
                            Text(
                              subtitle!,
                              style: textTheme.labelSmall?.copyWith(
                                color: p.textSubtle,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    Icon(
                      expanded
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      color: p.textSubtle,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Divider(height: 1, color: p.hairline),
                  const SizedBox(height: 14),
                  ...children,
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Label + horizontally scrollable [SegmentedPill] row that wraps cleanly on
/// narrow widths or large text scales.
class TalariaSegmentedRow<T> extends StatelessWidget {
  const TalariaSegmentedRow({
    super.key,
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final String label;
  final T value;
  final List<(T, String)> options;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      runSpacing: 8,
      spacing: 10,
      children: [
        Text(
          label,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                fontSize: 14.5,
                color: p.textPrimary,
                fontWeight: FontWeight.w600,
              ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SegmentedPill<T>(
            options: options,
            value: value,
            onChanged: onChanged,
            compact: true,
          ),
        ),
      ],
    );
  }
}
