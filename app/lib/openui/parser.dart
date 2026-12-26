sealed class OpenUIValue {
  const OpenUIValue();

  String? asString() => null;
  double? asNum() => null;
  bool? asBool() => null;
}

class OpenUIString extends OpenUIValue {
  const OpenUIString(this.value);
  final String value;

  @override
  String? asString() => value;
}

class OpenUINumber extends OpenUIValue {
  const OpenUINumber(this.value);
  final double value;

  @override
  String? asString() =>
      value == value.roundToDouble() ? value.toInt().toString() : value.toString();

  @override
  double? asNum() => value;

  @override
  bool? asBool() => value != 0;
}

class OpenUIBool extends OpenUIValue {
  const OpenUIBool(this.value);
  final bool value;

  @override
  String? asString() => value.toString();

  @override
  double? asNum() => value ? 1 : 0;

  @override
  bool? asBool() => value;
}

class OpenUINull extends OpenUIValue {
  const OpenUINull();
}

class OpenUIList extends OpenUIValue {
  const OpenUIList(this.items);
  final List<OpenUIValue> items;
  List<OpenUIValue> get values => items;
}

class OpenUIMap extends OpenUIValue {
  const OpenUIMap(this.entries);
  final Map<String, OpenUIValue> entries;
  Map<String, OpenUIValue> get values => entries;
}

class OpenUIReference extends OpenUIValue {
  const OpenUIReference(this.name);
  final String name;
}

class OpenUICall extends OpenUIValue {
  const OpenUICall(this.name, this.positional, this.named);

  final String name;
  final List<OpenUIValue> positional;
  final Map<String, OpenUIValue> named;

  OpenUIValue? arg(int index, [String? name]) {
    if (name != null && named.containsKey(name)) return named[name];
    if (index >= 0 && index < positional.length) return positional[index];
    return null;
  }

  String? str(int index, [String? name, String? fallback]) {
    final value = arg(index, name)?.asString();
    return value == null || value.isEmpty ? fallback : value;
  }

  double? numValue(int index, [String? name]) => arg(index, name)?.asNum();

  bool boolValue(int index, [String? name, bool fallback = false]) =>
      arg(index, name)?.asBool() ?? fallback;

  OpenUIList? listArg(int index, [String? name]) {
    final value = arg(index, name);
    return value is OpenUIList ? value : null;
  }
}

class OpenUIDocument {
  const OpenUIDocument({
    required this.definitions,
    required this.errors,
  });

  final Map<String, OpenUIValue> definitions;
  final List<String> errors;

  bool get isEmpty => definitions.isEmpty;

  OpenUICall? get root {
    final resolved = resolveRoot();
    return resolved is OpenUICall ? resolved : null;
  }

  OpenUIValue? resolveRoot() {
    final value = definitions['root'];
    if (value == null) return null;
    return resolve(value, <String>{});
  }

  OpenUIValue resolve(OpenUIValue value, Set<String> visiting) {
    switch (value) {
      case OpenUIReference(:final name):
        if (visiting.contains(name)) return OpenUIString('[循环引用:$name]');
        final target = definitions[name];
        if (target == null) return const OpenUIString('');
        return resolve(target, {...visiting, name});
      case OpenUIList(:final items):
        return OpenUIList([for (final item in items) resolve(item, visiting)]);
      case OpenUIMap(:final entries):
        return OpenUIMap({
          for (final entry in entries.entries)
            entry.key: resolve(entry.value, visiting),
        });
      case OpenUICall(:final name, :final positional, :final named):
        return OpenUICall(
          name,
          [for (final item in positional) resolve(item, visiting)],
          {
            for (final entry in named.entries)
              entry.key: resolve(entry.value, visiting),
          },
        );
      default:
        return value;
    }
  }
}

class OpenUIParser {
  static OpenUIDocument parse(String source) =>
      _parseInternal(source, streaming: false);

  static OpenUIDocument parseStreaming(String source) =>
      _parseInternal(source, streaming: true);

  static OpenUIDocument _parseInternal(String source, {required bool streaming}) {
    final definitions = <String, OpenUIValue>{};
    final errors = <String>[];
    final statements = _scanStatements(source);
    for (var i = 0; i < statements.length; i++) {
      final statement = statements[i];
      final isLast = i == statements.length - 1;
      try {
        final parsed = _StatementParser(statement.text).parse();
        definitions[parsed.$1] = parsed.$2;
      } on FormatException catch (error) {
        if (streaming && isLast) {
          try {
            final parsed = _StatementParser(autoCloseOpenUI(statement.text)).parse();
            definitions[parsed.$1] = parsed.$2;
            continue;
          } on FormatException {
            // Incomplete tail while streaming is ignored.
            continue;
          }
        }
        errors.add('line ${statement.line}: ${error.message}');
      }
    }
    return OpenUIDocument(definitions: definitions, errors: errors);
  }

  static List<({String text, int line})> _scanStatements(String source) {
    final statements = <({String text, int line})>[];
    final buffer = StringBuffer();
    var depthParen = 0;
    var depthBracket = 0;
    var depthBrace = 0;
    String? quote;
    var escaped = false;
    var line = 1;
    var startLine = 1;
    var lineHasContent = false;
    var inComment = false;

    void flush() {
      final text = buffer.toString().trim();
      if (text.isNotEmpty) statements.add((text: text, line: startLine));
      buffer.clear();
      lineHasContent = false;
    }

    for (var i = 0; i < source.length; i++) {
      final c = source[i];
      if (inComment) {
        if (c == '\n') {
          inComment = false;
          line++;
          lineHasContent = false;
        }
        continue;
      }
      if (quote != null) {
        buffer.write(c);
        if (escaped) {
          escaped = false;
        } else if (c == r'\') {
          escaped = true;
        } else if (c == quote) {
          quote = null;
        }
        continue;
      }
      if (c == '"' || c == "'") {
        if (!lineHasContent) startLine = line;
        lineHasContent = true;
        quote = c;
        buffer.write(c);
        continue;
      }
      if (c == '/' && i + 1 < source.length && source[i + 1] == '/') {
        inComment = true;
        i++;
        continue;
      }
      if (c == '#') {
        inComment = true;
        continue;
      }
      if (c == '\n') {
        line++;
        if (depthParen == 0 && depthBracket == 0 && depthBrace == 0) {
          flush();
        } else {
          buffer.write(' ');
        }
        continue;
      }
      if (c.trim().isNotEmpty && !lineHasContent) {
        lineHasContent = true;
        startLine = line;
      }
      buffer.write(c);
      if (c == '(') {
        depthParen++;
      } else if (c == ')' && depthParen > 0) {
        depthParen--;
      } else if (c == '[') {
        depthBracket++;
      } else if (c == ']' && depthBracket > 0) {
        depthBracket--;
      } else if (c == '{') {
        depthBrace++;
      } else if (c == '}' && depthBrace > 0) {
        depthBrace--;
      }
    }
    flush();
    return statements;
  }

  static String autoCloseOpenUI(String source) {
    final stack = <String>[];
    String? quote;
    var inString = false;
    var escaped = false;
    for (var i = 0; i < source.length; i++) {
      final c = source[i];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (c == r'\') {
          escaped = true;
        } else if (c == quote) {
          inString = false;
          quote = null;
        }
        continue;
      }
      if (c == '"' || c == "'") {
        inString = true;
        quote = c;
      } else if (c == '(') {
        stack.add(')');
      } else if (c == '[') {
        stack.add(']');
      } else if (c == '{') {
        stack.add('}');
      } else if (c == ')' || c == ']' || c == '}') {
        if (stack.isNotEmpty && stack.last == c) stack.removeLast();
      }
    }
    final buffer = StringBuffer(source);
    if (inString && quote != null) buffer.write(quote);
    for (final closer in stack.reversed) {
      buffer.write(closer);
    }
    return buffer.toString();
  }
}

class _StatementParser {
  _StatementParser(this.source);

  final String source;
  int pos = 0;

  bool get _eof => pos >= source.length;
  String get _current => _eof ? '' : source[pos];

  void _skipWs() {
    while (!_eof && (_current == ' ' || _current == '\t' || _current == '\r' || _current == '\n')) {
      pos++;
    }
  }

  bool _isIdentStart(String c) => RegExp(r'[A-Za-z_]').hasMatch(c);
  bool _isIdentPart(String c) => RegExp(r'[A-Za-z0-9_]').hasMatch(c);

  String _readIdentifier() {
    _skipWs();
    if (_eof || !_isIdentStart(_current)) {
      throw FormatException('Unexpected char "$_current" at $pos');
    }
    final start = pos;
    pos++;
    while (!_eof && _isIdentPart(_current)) {
      pos++;
    }
    return source.substring(start, pos);
  }

  (String, OpenUIValue) parse() {
    final name = _readIdentifier();
    _skipWs();
    if (_eof || _current != '=') {
      throw FormatException('Expected "=" after $name at $pos');
    }
    pos++;
    final value = _parseValue();
    _skipWs();
    if (!_eof) {
      if (source.startsWith('//', pos) || _current == '#') {
        pos = source.length;
      } else {
        throw FormatException('Unexpected trailing input at $pos');
      }
    }
    return (name, value);
  }

  OpenUIValue _parseValue() {
    _skipWs();
    if (_eof) throw FormatException('Expected value at $pos');
    final ch = _current;
    if (ch == '"' || ch == "'") return OpenUIString(_parseString());
    if (ch == '[') return _parseList();
    if (ch == '{') return _parseMap();
    if (ch == '-' || RegExp(r'[0-9]').hasMatch(ch)) return _parseNumber();
    if (_isIdentStart(ch)) {
      final ident = _readIdentifier();
      switch (ident) {
        case 'true':
          return const OpenUIBool(true);
        case 'false':
          return const OpenUIBool(false);
        case 'null':
          return const OpenUINull();
      }
      if (!_eof && _current == '(') return _parseCall(ident);
      return OpenUIReference(ident);
    }
    throw FormatException('Unexpected "$ch" at $pos');
  }

  String _parseString() {
    final quote = _current;
    pos++;
    final buffer = StringBuffer();
    while (!_eof) {
      final ch = _current;
      pos++;
      if (ch == quote) return buffer.toString();
      if (ch == r'\') {
        if (_eof) throw const FormatException('Bad escape');
        final esc = _current;
        pos++;
        switch (esc) {
          case 'n':
            buffer.write('\n');
          case 't':
            buffer.write('\t');
          case 'r':
            buffer.write('\r');
          case '"':
            buffer.write('"');
          case "'":
            buffer.write("'");
          case r'\':
            buffer.write(r'\');
          default:
            buffer.write(esc);
        }
      } else {
        buffer.write(ch);
      }
    }
    throw const FormatException('Unterminated string');
  }

  OpenUINumber _parseNumber() {
    final start = pos;
    if (_current == '-') pos++;
    while (!_eof && RegExp(r'[0-9.]').hasMatch(_current)) {
      pos++;
    }
    final raw = source.substring(start, pos);
    final value = double.tryParse(raw);
    if (value == null) throw FormatException('Invalid number $raw');
    return OpenUINumber(value);
  }

  OpenUIList _parseList() {
    pos++;
    final items = <OpenUIValue>[];
    while (true) {
      _skipWs();
      if (_eof) throw const FormatException('Unterminated list');
      if (_current == ']') {
        pos++;
        return OpenUIList(items);
      }
      items.add(_parseValue());
      _skipWs();
      if (_eof) throw const FormatException('Unterminated list');
      if (_current == ',') {
        pos++;
        _skipWs();
        if (!_eof && _current == ']') {
          pos++;
          return OpenUIList(items);
        }
      } else if (_current == ']') {
        pos++;
        return OpenUIList(items);
      } else {
        throw FormatException('Expected "," or "]" at $pos');
      }
    }
  }

  OpenUIMap _parseMap() {
    pos++;
    final entries = <String, OpenUIValue>{};
    while (true) {
      _skipWs();
      if (_eof) throw const FormatException('Unterminated object');
      if (_current == '}') {
        pos++;
        return OpenUIMap(entries);
      }
      final String key;
      if (_current == '"' || _current == "'") {
        key = _parseString();
      } else {
        key = _readIdentifier();
      }
      _skipWs();
      if (_eof || _current != ':') throw FormatException('Expected ":" at $pos');
      pos++;
      entries[key] = _parseValue();
      _skipWs();
      if (_eof) throw const FormatException('Unterminated object');
      if (_current == ',') {
        pos++;
        _skipWs();
        if (!_eof && _current == '}') {
          pos++;
          return OpenUIMap(entries);
        }
      } else if (_current == '}') {
        pos++;
        return OpenUIMap(entries);
      } else {
        throw FormatException('Expected "," or "}" at $pos');
      }
    }
  }

  OpenUICall _parseCall(String name) {
    pos++;
    final positional = <OpenUIValue>[];
    final named = <String, OpenUIValue>{};
    while (true) {
      _skipWs();
      if (_eof) throw FormatException('Unterminated call $name');
      if (_current == ')') {
        pos++;
        return OpenUICall(name, positional, named);
      }
      var isNamed = false;
      if (_isIdentStart(_current)) {
        final saved = pos;
        final ident = _readIdentifier();
        _skipWs();
        if (!_eof && _current == ':') {
          pos++;
          named[ident] = _parseValue();
          isNamed = true;
        } else {
          pos = saved;
        }
      }
      if (!isNamed) positional.add(_parseValue());
      _skipWs();
      if (_eof) throw FormatException('Unterminated call $name');
      if (_current == ',') {
        pos++;
        _skipWs();
        if (!_eof && _current == ')') {
          pos++;
          return OpenUICall(name, positional, named);
        }
      } else if (_current == ')') {
        pos++;
        return OpenUICall(name, positional, named);
      } else {
        throw FormatException('Expected "," or ")" in $name at $pos');
      }
    }
  }
}

OpenUIDocument parseOpenUI(String source) => OpenUIParser.parse(source);

OpenUIDocument parseOpenUIStreaming(String source) =>
    OpenUIParser.parseStreaming(source);

String autoCloseOpenUI(String source) => OpenUIParser.autoCloseOpenUI(source);
