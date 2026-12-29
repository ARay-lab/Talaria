import 'package:flutter_test/flutter_test.dart';
import 'package:talaria/core/models.dart';

void main() {
  test('FeedItem.fromJson reads optional topic and stays compatible with untagged items', () {
    final tagged = FeedItem.fromJson({'id': 1, 'title': 'A', 'topic': ' health '});
    expect(tagged.topic, 'health');
    expect(tagged.toJson()['topic'], 'health');

    final legacy = FeedItem.fromJson({'id': 2, 'title': 'B'});
    expect(legacy.topic, isNull);

    final blank = FeedItem.fromJson({'id': 3, 'title': 'C', 'topic': '   '});
    expect(blank.topic, isNull);
  });
}
