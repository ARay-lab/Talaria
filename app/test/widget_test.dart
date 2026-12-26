import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:talaria/app.dart';
import 'package:talaria/core/config.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('unconfigured app opens Chat with drawer navigation and settings', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: const TalariaApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('和 Hermes 聊聊吧'), findsOneWidget);
    expect(find.textContaining('尚未连接服务器'), findsOneWidget);
    expect(find.text('发消息给 Hermes…'), findsNothing);
    expect(find.text('先配置服务器，再开始对话'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.menu_rounded));
    await tester.pumpAndSettle();
    expect(find.text('对话'), findsOneWidget);
    expect(find.text('动态'), findsOneWidget);
    expect(find.text('点子'), findsOneWidget);
    expect(find.text('目标'), findsOneWidget);
    expect(find.text('我的空间'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);

    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();
    expect(find.text('连接'), findsOneWidget);
    expect(find.text('测试连接'), findsOneWidget);
    expect(find.text('保存并连接'), findsOneWidget);
    await tester.drag(find.byType(ListView).last, const Offset(0, -520));
    await tester.pumpAndSettle();
    expect(find.text('后台保活与原生通知'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.menu_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('动态').last);
    await tester.pumpAndSettle();
    expect(find.text('暂无动态'), findsOneWidget);
    expect(find.textContaining('想让助手多关注哪些动态'), findsOneWidget);
  });
}
