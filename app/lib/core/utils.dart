import 'dart:math';

bool _asBool(dynamic value, [bool fallback = false]) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) return value.toLowerCase() == 'true' || value == '1';
  return fallback;
}

int _asInt(dynamic value, [int fallback = 0]) => value is num ? value.toInt() : int.tryParse('$value') ?? fallback;

double _asDouble(dynamic value, [double fallback = 0]) => value is num ? value.toDouble() : double.tryParse('$value') ?? fallback;

String _asString(dynamic value, [String fallback = '']) => value == null ? fallback : '$value';

Map<String, dynamic> _asMap(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return value.map((k, v) => MapEntry('$k', v));
  return {};
}

List<dynamic> _asList(dynamic value) => value is List ? value : const [];

// Explicit wrappers keep generated code tiny and predictable.
bool jsonBool(dynamic v, [bool d = false]) => _asBool(v, d);
int jsonInt(dynamic v, [int d = 0]) => _asInt(v, d);
double jsonDouble(dynamic v, [double d = 0]) => _asDouble(v, d);
String jsonString(dynamic v, [String d = '']) => _asString(v, d);
Map<String, dynamic> jsonMap(dynamic v) => _asMap(v);
List<dynamic> jsonList(dynamic v) => _asList(v);

String? optionalString(dynamic value) => value == null ? null : '$value';

double clamp01(double value) => value.clamp(0.0, 1.0).toDouble();

String truncate(String input, int maxLength) {
  if (input.length <= maxLength) return input;
  return '${input.substring(0, max(0, maxLength - 1))}…';
}

bool looksLikeUrl(String input) {
  final value = input.trim();
  return value.startsWith('http://') || value.startsWith('https://');
}

String extractFirstUrl(String text) {
  final match = RegExp(r'https?://[^\s]+').firstMatch(text);
  return match?.group(0) ?? '';
}
