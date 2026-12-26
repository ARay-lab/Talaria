import 'package:flutter_test/flutter_test.dart';
import 'package:talaria/openui/parser.dart';

void main() {
  test('parses nested calls, lists, named args and escaped strings', () {
    const source = '''
# dashboard card
root = Card([title, metric, actions])
title = Title("HomeLab \\"状态\\"")
metric = Metric("CPU", "38%", "正常")
actions = ActionButtons([
  Action("restart", "重启服务", style: "primary"),
  Action("logs", "查看日志")
])
''';
    final doc = parseOpenUI(source);
    expect(doc.errors, isEmpty);
    expect(doc.root?.name, 'Card');
    final children = doc.root!.positional.first as OpenUIList;
    expect(children.values.length, 3);

    final title = doc.definitions['title'] as OpenUICall;
    expect((title.positional.first as OpenUIString).value, 'HomeLab "状态"');
    final metric = doc.definitions['metric'] as OpenUICall;
    expect(metric.positional.map((e) => (e as OpenUIString).value).toList(), ['CPU', '38%', '正常']);

    final actions = doc.definitions['actions'] as OpenUICall;
    final actionList = actions.positional.first as OpenUIList;
    final restart = actionList.values.first as OpenUICall;
    expect(restart.named['style'] as OpenUIString, isA<OpenUIString>());
    expect((restart.named['style'] as OpenUIString).value, 'primary');
  });

  test('parses numbers, booleans, maps and null', () {
    final doc = parseOpenUI('''
root = QuickForm([Field("name", "名称")], submit_label: "保存")
progress = Progress(0.75, label: "完成度")
choice = ChoiceList("decision", [Choice("now", "现在"), Choice("later", "稍后")], multi: false)
obj = {"a": 1, "ok": true, "nothing": null}
''');
    expect(doc.errors, isEmpty);
    final root = doc.root!;
    expect(root.named['submit_label'], isA<OpenUIString>());
    final progress = doc.definitions['progress'] as OpenUICall;
    expect((progress.positional.first as OpenUINumber).value, 0.75);
    final choice = doc.definitions['choice'] as OpenUICall;
    expect((choice.named['multi'] as OpenUIBool).value, false);
    final obj = doc.definitions['obj'] as OpenUIMap;
    expect((obj.values['a'] as OpenUINumber).value, 1);
    expect((obj.values['ok'] as OpenUIBool).value, true);
    expect(obj.values['nothing'], isA<OpenUINull>());
  });

  test('keeps valid earlier statements when a later line is malformed', () {
    final doc = parseOpenUI('''
root = Card([Title("ok")])
broken = Call(
''');
    expect(doc.root, isNotNull);
    expect(doc.errors.length, 1);
  });

  test('streaming parser tolerates incomplete last line and preserves valid cards', () {
    const partial = 'root = Card([Title("Hello"), Text("still typing';
    final doc = parseOpenUIStreaming(partial);
    expect(doc.errors, isEmpty);
    final root = doc.root;
    expect(root, isNotNull);
    final children = root!.positional.first as OpenUIList;
    expect(children.values.length, 2);
    expect(((children.values.first as OpenUICall).positional.first as OpenUIString).value, 'Hello');
    expect(((children.values[1] as OpenUICall).positional.first as OpenUIString).value, 'still typing');
  });

  test('streaming parser keeps only completed statements on trailing broken syntax', () {
    const partial = '''
root = Card([title])
title = Title("完整标题")
next =
''';
    final doc = parseOpenUIStreaming(partial);
    expect(doc.root?.name, 'Card');
    expect((doc.definitions['title'] as OpenUICall).name, 'Title');
  });

  test('autoCloseOpenUI closes strings and brackets', () {
    expect(autoCloseOpenUI('root = Card([Title("hi'), 'root = Card([Title("hi")])');
    expect(autoCloseOpenUI('x = [1, {"a": '), 'x = [1, {"a": }]');
  });
}
