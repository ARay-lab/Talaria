import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:talaria/openui/parser.dart';
import 'package:talaria/openui/renderer.dart';

Widget harness(String dsl, OpenUIActionCallback onSubmit) {
  return MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: OpenUIRenderer(
          document: parseOpenUI(dsl),
          cardId: 'card-test',
          onSubmit: onSubmit,
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('renders metric, link card, callout and list', (tester) async {
    const dsl = '''
root = Card([Title("HomeLab"), Metric("CPU", "38%", "正常"), LinkCard("监控面板", "https://example.com", "点击打开"), Callout("info", "运行正常"), List([ListItem("Jellyfin", "4K 转码"), "备份任务"])])
''';
    await tester.pumpWidget(harness(dsl, (_, __) async {}));
    expect(find.text('HomeLab'), findsOneWidget);
    expect(find.text('CPU'), findsOneWidget);
    expect(find.text('38%'), findsOneWidget);
    expect(find.text('监控面板'), findsOneWidget);
    expect(find.text('运行正常'), findsOneWidget);
    expect(find.text('Jellyfin'), findsOneWidget);
    expect(find.text('备份任务'), findsOneWidget);
  });

  testWidgets('action buttons report action and show selected state', (tester) async {
    const dsl = 'root = Card([Title("确认重启？"), ActionButtons([Action("restart", "重启服务", style: "primary"), Action("ignore", "忽略")])])';
    final calls = <(String, Map<String, dynamic>)>[];
    await tester.pumpWidget(harness(dsl, (id, payload) async {
      calls.add((id, payload));
    }));
    await tester.tap(find.text('重启服务'));
    await tester.pumpAndSettle();
    expect(calls.map((c) => c.$1).toList(), ['restart']);
    expect(calls.single.$2['action_label'], '重启服务');
    expect(calls.single.$2['card_title'], '确认重启？');
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    expect(tester.widget<FilledButton>(find.ancestor(of: find.text('重启服务'), matching: find.byType(FilledButton))).onPressed, isNull);
  });

  testWidgets('single choice list waits for submit', (tester) async {
    const dsl =
        'root = Card([Title("选择"), ChoiceList("decision", [Choice("now", "立即重启"), Choice("later", "稍后提醒")], multi: false)])';
    final calls = <(String, Map<String, dynamic>)>[];
    await tester.pumpWidget(harness(dsl, (id, payload) async {
      calls.add((id, payload));
    }));
    await tester.tap(find.text('立即重启'));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();
    expect(calls.length, 1);
    expect(calls.first.$1, 'submit');
    expect(calls.first.$2['choices']['decision'], ['now']);
    expect(calls.first.$2['card_title'], '选择');
    expect(calls.first.$2['action_label'], '提交');
    expect(calls.first.$2['choice_details'], [
      {
        'id': 'decision',
        'multi': false,
        'selected': [
          {'value': 'now', 'label': '立即重启'},
        ],
        'values': ['now'],
        'labels': ['立即重启'],
      },
    ]);
    expect(
      tester
          .widget<OpenUIChoiceRow>(
            find.ancestor(of: find.text('立即重启'), matching: find.byType(OpenUIChoiceRow)),
          )
          .selected,
      isTrue,
    );
  });

  testWidgets('multi choice list toggles choices', (tester) async {
    const dsl = 'root = ChoiceList("tags", [Choice("a", "A"), Choice("b", "B")], multi: true)';
    final calls = <(String, Map<String, dynamic>)>[];
    await tester.pumpWidget(harness(dsl, (id, payload) async {
      calls.add((id, payload));
    }));
    await tester.tap(find.ancestor(of: find.text('A'), matching: find.byType(OpenUIChoiceRow)));
    await tester.pumpAndSettle();
    await tester.tap(find.ancestor(of: find.text('B'), matching: find.byType(OpenUIChoiceRow)));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    await tester.tap(find.ancestor(of: find.text('A'), matching: find.byType(OpenUIChoiceRow)));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();
    expect(calls.single.$2['choices']['tags'], ['b']);
    expect(calls.single.$2['choice_details'][0]['labels'], ['B']);
  });

  testWidgets('quick form collects typed values and submits', (tester) async {
    const dsl = 'root = Card([Title("反馈"), QuickForm([Field("name", "名称"), Field("note", "备注")], submit_label: "发送")])';
    final calls = <(String, Map<String, dynamic>)>[];
    await tester.pumpWidget(harness(dsl, (id, payload) async {
      calls.add((id, payload));
    }));
    await tester.enterText(find.byKey(const Key('openui-field-name')), 'Jellyfin');
    await tester.enterText(find.byKey(const Key('openui-field-note')), '重启一下');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();
    expect(calls.single.$1, 'submit');
    expect(calls.single.$2['values'], {'name': 'Jellyfin', 'note': '重启一下'});
    expect(calls.single.$2['action_label'], '发送');
    expect(calls.single.$2['card_title'], '反馈');
    expect(calls.single.$2['form_fields'], [
      {'name': 'name', 'label': '名称', 'value': 'Jellyfin'},
      {'name': 'note', 'label': '备注', 'value': '重启一下'},
    ]);
  });

  testWidgets('unknown component falls back to callout and missing root is safe', (tester) async {
    await tester.pumpWidget(harness('root = MysteryThing("x")', (_, __) async {}));
    expect(find.text('不支持的 OpenUI 组件：MysteryThing'), findsOneWidget);

    await tester.pumpWidget(harness('api = Card([Title("x")])', (_, __) async {}));
    expect(find.text('OpenUI 卡片暂时没有可渲染内容'), findsOneWidget);
  });

  testWidgets('combined action submits all selected fields once', (tester) async {
    const dsl =
        'root = Card([Title("午餐"), Text("主食："), ChoiceList("main",[Choice("rice","米饭")]), ChoiceList("side",[Choice("egg","鸡蛋"), Choice("soup","例汤")],multi:true,title:"配菜"), ActionButtons([Action("submit_all","确认下单")])])';
    final calls = <Map<String, dynamic>>[];
    await tester.pumpWidget(
      harness(dsl, (action, body) async {
        calls.add(body);
      }),
    );
    for (final value in ['米饭', '鸡蛋', '例汤']) {
      await tester.tap(find.text(value));
      await tester.pump();
    }
    expect(calls, isEmpty);
    await tester.tap(find.text('确认下单'));
    await tester.pumpAndSettle();
    expect(calls.single['choices'], {
      'main': ['rice'],
      'side': ['egg', 'soup'],
    });
    expect(calls.single['card_title'], '午餐');
    expect(calls.single['action_label'], '确认下单');
    expect(calls.single['choice_details'], [
      {
        'id': 'main',
        'title': '主食',
        'multi': false,
        'selected': [
          {'value': 'rice', 'label': '米饭'},
        ],
        'values': ['rice'],
        'labels': ['米饭'],
      },
      {
        'id': 'side',
        'title': '配菜',
        'multi': true,
        'selected': [
          {'value': 'egg', 'label': '鸡蛋'},
          {'value': 'soup', 'label': '例汤'},
        ],
        'values': ['egg', 'soup'],
        'labels': ['鸡蛋', '例汤'],
      },
    ]);
    expect(find.text('已提交'), findsOneWidget);
  });
}
