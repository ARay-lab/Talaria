import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:talaria/core/api_client.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/media_cache.dart';

void main() {
  test(
    'multipart upload keeps stream length, name, authorization and progress',
    () async {
      final api = TalariaApi(
        const AppConfig(serverUrl: 'http://example.test', token: 'test'),
        client: MockClient((request) async {
          expect(request.headers['Authorization'], 'Bearer test');
          expect(request.body, contains('filename="file.txt"'));
          expect(request.body, contains('abcdef'));
          return http.Response(
            '{"id":"abc","filename":"file.txt","size":6}',
            201,
          );
        }),
      );
      addTearDown(api.close);
      final progress = <double>[];
      final result = await api.uploadStream(
        'file.txt',
        6,
        Stream.fromIterable(['abc'.codeUnits, 'def'.codeUnits]),
        onProgress: progress.add,
      );
      expect(result.size, 6);
      expect(progress, [.5, 1]);
    },
  );
  test(
    'partial downloads are discarded, successful downloads cached per account',
    () async {
      final root = await Directory.systemTemp.createTemp('talaria-transfer');
      addTearDown(() => root.delete(recursive: true));
      final cache = MediaCache(directory: root);
      expect(cache.budget, 512 * 1024 * 1024);
      const headers = {'Authorization': 'Bearer test'};
      const url = 'http://example.test/api/v1/attachments/a';
      await expectLater(
        cache.download(url, headers, (file) async {
          await file.writeAsString('partial');
          throw const SocketException('offline');
        }),
        throwsA(isA<SocketException>()),
      );
      expect(await root.list().toList(), isEmpty);
      final file = await cache.download(
        url,
        headers,
        (f) => f.writeAsString('complete'),
      );
      expect(await file.readAsString(), 'complete');
      final hit = await cache.download(
        url,
        headers,
        (_) => throw StateError('cache miss'),
      );
      expect(hit.path, file.path);
      final other = await cache.download(url, {
        'Authorization': 'other',
      }, (f) => f.writeAsString('other'));
      expect(other.path, isNot(file.path));
    },
  );
}
