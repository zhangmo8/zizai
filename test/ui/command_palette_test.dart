import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zi_zai/app.dart';
import 'package:zi_zai/ui/command_palette.dart';

void main() {
  final calls = <String>[];

  setUp(() {
    calls.clear();
    resetZzRecentCommands();
  });

  List<ZzCommand> commands() => [
    ZzCommand(
      id: 'search',
      label: '搜索全书',
      icon: Icons.search,
      hint: '⌘P',
      onSelect: () => calls.add('search'),
    ),
    ZzCommand(
      id: 'settings',
      label: '全局设置',
      icon: Icons.settings_outlined,
      keywords: const ['theme'],
      onSelect: () => calls.add('settings'),
    ),
    ZzCommand(
      id: 'back',
      label: '回到书架',
      icon: Icons.arrow_back,
      onSelect: () => calls.add('back'),
    ),
  ];

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showCommandPalette(context, commands()),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Finder inDialog(String text) => find.descendant(
    of: find.byType(Dialog),
    matching: find.text(text, findRichText: true),
  );

  testWidgets('输入过滤 → Enter 执行选中项', (tester) async {
    await open(tester);
    expect(inDialog('搜索全书'), findsOneWidget);
    expect(inDialog('全局设置'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '设置');
    await tester.pump();
    expect(inDialog('搜索全书'), findsNothing);
    expect(inDialog('全局设置'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(calls, ['settings']);
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('方向键循环选择 → Esc 关闭不执行', (tester) async {
    await open(tester);
    // 默认选中第一项；上移一次应循环到末项「回到书架」。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(calls, ['back']);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(calls, ['back']);
  });

  testWidgets('无匹配时显示空态，Enter 不执行', (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField), 'zzz');
    await tester.pump();
    expect(find.text('没有匹配的命令'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    expect(find.byType(Dialog), findsOneWidget);
  });
}
