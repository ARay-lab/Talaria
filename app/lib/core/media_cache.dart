import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// One file per URL and credential. The OS may reclaim this entire directory.
class MediaCache {
  MediaCache({this.directory, this.budget = 512 * 1024 * 1024});

  static final shared = MediaCache();
  final Directory? directory;
  final int budget;
  final _pending = <String, Future<Uint8List>>{};
  Future<void> _writes = Future.value();
  int? _size;

  static String key(String url, Map<String, String>? headers) => sha256
      .convert(utf8.encode(jsonEncode([url, headers?['Authorization']])))
      .toString();

  Future<Directory> _root() async =>
      directory ??
      Directory('${(await getApplicationCacheDirectory()).path}/talaria-media');

  Future<Uint8List> get(
    String url,
    Map<String, String>? headers,
    Future<Uint8List> Function() fetch,
  ) {
    final id = key(url, headers);
    return _pending.putIfAbsent(
      id,
      () => _load(id, url, fetch).whenComplete(() {
        _pending.remove(id);
      }),
    );
  }

  Future<Uint8List> _load(
    String id,
    String url,
    Future<Uint8List> Function() fetch,
  ) async {
    File? file;
    try {
      file = File('${(await _root()).path}/$id');
      final stat = await file.stat();
      final ttl = _isAttachment(url)
          ? const Duration(days: 30)
          : const Duration(days: 1);
      if (stat.size > 0 && DateTime.now().difference(stat.modified) < ttl) {
        return await file.readAsBytes();
      }
    } catch (_) {
      // Cache storage can be unavailable, e.g. during startup.
    }
    final bytes = await fetch();
    if (file != null && bytes.isNotEmpty && bytes.length <= budget) {
      final target = file;
      _writes = _writes.then((_) => _store(target, bytes)).catchError((_) {
        _size = null;
      });
      await _writes;
    }
    return bytes;
  }

  bool _isAttachment(String url) =>
      Uri.tryParse(url)?.path.contains('/api/v1/attachments/') == true;

  final _downloads = <String, Future<File>>{};

  Future<File> download(String url, Map<String, String> headers,
      Future<void> Function(File) fetch) {
    final id = key(url, headers);
    return _downloads.putIfAbsent(id, () async {
      try {
        final root = await (await _root()).create(recursive: true);
        final file = File('${root.path}/$id');
        final stat = await file.stat();
        if (stat.size > 0 && DateTime.now().difference(stat.modified) < const Duration(days: 30)) {
          return file;
        }
        final tmp = File('${file.path}.download');
        try {
          await fetch(tmp);
          final write = _writes.then((_) async {
            await tmp.rename(file.path);
            _size = null;
            await _trim(root, file);
          });
          _writes = write.catchError((_) {});
          await write;
          return file;
        } finally {
          if (await tmp.exists()) await tmp.delete();
        }
      } finally {
        _downloads.remove(id);
      }
    });
  }

  Future<void> _store(File file, Uint8List bytes) async {
    final root = await file.parent.create(recursive: true);
    final tmp = File('${file.path}.part');
    final previous = await file.stat();
    await tmp.writeAsBytes(bytes);
    await tmp.rename(file.path);
    if (_size != null) {
      _size = _size! + bytes.length - (previous.size > 0 ? previous.size : 0);
      if (_size! <= budget) return;
    }
    await _trim(root, file);
  }

  Future<void> _trim(Directory root, File keep) async {
    final entries = <(File, FileStat)>[];
    var size = 0;
    await for (final entry in root.list(followLinks: false)) {
      if (entry is! File || entry.path.endsWith('.download') || entry.path.endsWith('.part')) continue;
      final stat = await entry.stat();
      entries.add((entry, stat));
      size += stat.size;
    }
    if (size > budget) {
      entries.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
      for (final (entry, stat) in entries) {
        if (size <= budget) break;
        if (entry.path == keep.path) continue;
        await entry.delete();
        size -= stat.size;
      }
    }
    _size = size;
  }

  Future<void> evict(String url, Map<String, String>? headers) async {
    try {
      await File('${(await _root()).path}/${key(url, headers)}').delete();
      _size = null;
    } catch (_) {}
  }
}

/// Also scope Flutter's decoded image cache by the authorization header.
class DiskNetworkImage extends ImageProvider<NetworkImage>
    implements NetworkImage {
  DiskNetworkImage(this.url, {this.headers});

  @override
  final String url;
  @override
  final Map<String, String>? headers;
  @override
  double get scale => 1;
  @override
  WebHtmlElementStrategy get webHtmlElementStrategy =>
      WebHtmlElementStrategy.never;

  @override
  Future<NetworkImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    NetworkImage key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(codec: _decode(decode), scale: scale);

  Future<ui.Codec> _decode(ImageDecoderCallback decode) async {
    final cache = MediaCache.shared;
    final bytes = await cache.get(url, headers, () async {
      final response = await http
          .get(Uri.parse(url), headers: headers)
          .timeout(const Duration(seconds: 30));
      if (response.statusCode != 200) {
        throw NetworkImageLoadException(
          statusCode: response.statusCode,
          uri: Uri.parse(url),
        );
      }
      return response.bodyBytes;
    });
    try {
      return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    } catch (_) {
      await cache.evict(url, headers);
      rethrow;
    }
  }

  @override
  int get hashCode => Object.hash(url, headers?['Authorization']);

  @override
  bool operator ==(Object other) =>
      other is DiskNetworkImage &&
      other.url == url &&
      other.headers?['Authorization'] == headers?['Authorization'];
}
