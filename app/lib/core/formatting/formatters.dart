/// Shared human-readable time, date and file-size formatters across all modules.
String _twoDigits(int value) => value.toString().padLeft(2, '0');

/// Formats a chat message divider timestamp (`HH:mm`, `昨天 HH:mm`, `M月d日 HH:mm`).
String formatChatTimestamp(String raw, {DateTime? now}) {
  final dt = DateTime.tryParse(raw)?.toLocal();
  if (dt == null) return '';
  final current = (now ?? DateTime.now()).toLocal();
  final hm = '${_twoDigits(dt.hour)}:${_twoDigits(dt.minute)}';
  if (dt.year == current.year &&
      dt.month == current.month &&
      dt.day == current.day) {
    return hm;
  }
  final yesterday = current.subtract(const Duration(days: 1));
  if (dt.year == yesterday.year &&
      dt.month == yesterday.month &&
      dt.day == yesterday.day) {
    return '昨天 $hm';
  }
  return '${dt.month}月${dt.day}日 $hm';
}

/// Formats relative time for Feed / Goal timelines.
///
/// When [spaced] is true, adds a space before `分钟前` / `小时前` / `天前` and
/// formats older dates as `M月d日` (matching Goals); when false, uses compact
/// Feed style (`5分钟前`, `昨天`, `MM-dd`).
String formatRelativeTimestamp(
  String? raw, {
  DateTime? now,
  bool spaced = false,
}) {
  if (raw == null || raw.trim().isEmpty) return '';
  final parsed = DateTime.tryParse(raw);
  if (parsed == null) return '';
  final local = parsed.toLocal();
  final current = (now ?? DateTime.now()).toLocal();
  final diff = current.difference(local);
  final gap = spaced ? ' ' : '';

  if (diff.isNegative) {
    if (!spaced || diff.inMinutes > -2) return '刚刚';
  }
  if (diff.inSeconds < 60) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes}$gap分钟前';
  if (diff.inHours < 24) return '${diff.inHours}$gap小时前';

  if (spaced) {
    if (diff.inDays < 7) return '${diff.inDays} 天前';
    if (local.year == current.year) {
      return '${local.month}月${local.day}日';
    }
    return '${local.year}-${_twoDigits(local.month)}-${_twoDigits(local.day)}';
  }

  final today = DateTime(current.year, current.month, current.day);
  final thatDay = DateTime(local.year, local.month, local.day);
  if (today.difference(thatDay).inDays == 1) return '昨天';
  return '${_twoDigits(local.month)}-${_twoDigits(local.day)}';
}

/// Formats a date section header (`今天`, `昨天`, `M月d日`, `YYYY年M月d日`).
String formatDaySectionLabel(String raw, {DateTime? now}) {
  final parsed = DateTime.tryParse(raw);
  if (parsed == null) return '';
  final local = parsed.toLocal();
  final current = (now ?? DateTime.now()).toLocal();
  final today = DateTime(current.year, current.month, current.day);
  final day = DateTime(local.year, local.month, local.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return '今天';
  if (diff == 1) return '昨天';
  if (local.year == current.year) return '${local.month}月${local.day}日';
  return '${local.year}年${local.month}月${local.day}日';
}

/// Formats `HH:mm` for an ISO timestamp.
String formatClockTime(String raw) {
  final parsed = DateTime.tryParse(raw);
  if (parsed == null) return '';
  final local = parsed.toLocal();
  return '${_twoDigits(local.hour)}:${_twoDigits(local.minute)}';
}

/// Formats `YYYY-MM-DD HH:mm` for local timestamps.
String formatDateTimeStamp(DateTime d) => d.toString().substring(0, 16);

/// Formats an ISO timestamp as `MM-dd HH:mm` (or `暂无` when empty).
String formatShortIsoTime(String? raw) {
  if (raw == null || raw.trim().isEmpty) return '暂无';
  final parsed = DateTime.tryParse(raw);
  if (parsed == null) return raw;
  final local = parsed.toLocal();
  return '${_twoDigits(local.month)}-${_twoDigits(local.day)} '
      '${_twoDigits(local.hour)}:${_twoDigits(local.minute)}';
}

/// Formats byte sizes (`B` / `KB` / `MB`).
String formatFileSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1048576) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / 1048576).toStringAsFixed(1)} MB';
}
