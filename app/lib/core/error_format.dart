import 'api_client.dart';

String formatUserError(Object error, {String? prefix}) {
  final raw = error.toString().trim();
  final lower = raw.toLowerCase();
  bool matches(String pattern) => RegExp(pattern).hasMatch(lower);
  final message = switch (error) {
    TalariaApiException(statusCode: 401 || 403) => '访问令牌无效，请检查设置',
    TalariaApiException(statusCode: final int code) when code >= 500 && code < 600 =>
      '服务器响应异常，请稍后重试',
    TalariaApiException(:final message) when message.trim().isNotEmpty => message,
    _ when matches('handshakeexception|tlsexception') => '安全连接握手失败，请检查证书配置',
    _ when matches('timeoutexception|timed out') => '请求超时，请稍后重试',
    _ when matches('connection refused|connection reset|network is unreachable') =>
      '服务器暂时不可达，请稍后重试',
    _ when matches('socketexception|failed host lookup|clientexception') => '无法连接到服务器，请检查网络',
    _ => raw.replaceFirst(RegExp(r'^(?:\w*Exception:\s*)+'), '').split('\n').first,
  };
  final label = switch (message.length) {
    0 => '请求失败，请稍后重试',
    > 120 => '${String.fromCharCodes(message.runes.take(100))}…',
    _ => message,
  };
  return prefix == null || prefix.isEmpty ? label : '$prefix：$label';
}
