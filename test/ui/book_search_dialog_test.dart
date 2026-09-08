/// 全书搜索对话框交互测试：查询框 Enter 跳转到命中（不再静默切替换预览）、
/// ↑/↓ 键盘游标 + Enter 打开当前命中、替换框 Enter 触发预览。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:zi_zai/core/book_search.dart';
import 'package:zi_zai/core/db.dart';
import 'package:zi_zai/state/library_controller.dart';
import 'package:zi_zai/state/settings_controller.dart';
import 'package:zi_zai/ui/book_search_dialog.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  /// 建库：一本「小说」，第一章含两处「林凡」（offset 0 / 6）。
  Future<(Db, LibraryController)> makeLibrary(WidgetTester tester) async {
    // 全部真实 IO 都须包 runAsync：裸 await 的真实 IO（如 createTemp）在
    // fake-async zone 内会挂死测试（见 backlog #25 同类模式）。
    final (dir, db) = (await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('zizai_search_dlg');
      final db = await Db.open('${dir.path}/t.db');
      return (dir, db);
    }))!;
    final nb = (await tester.runAsync(() => db.createNotebook('小说')))!;
    await tester.runAsync(
      () => db.createDocument(
        nb.id,
        title: '第一章',
        content: '[{"insert":"林凡甲乙丙丁林凡"}]',
      ),
    );
    final settings = SettingsController(db);
    await tester.runAsync(() => settings.load());
    final library = LibraryController(db);
    await tester.runAsync(() => library.restore());
    return (db, library);
  }

  Future<void> openDialog(
    WidgetTester tester,
    LibraryController library,
    void Function(BookSearchHit hit) onOpen,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showBookSearchDialog(
                context,
                library: library,
                onOpen: onOpen,
              ),
              child: const Text('打开搜索'),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('打开搜索'));
    await tester.pumpAndSettle();
  }

  testWidgets('查询框 Enter → 跳到第一条命中（不再静默切替换预览）', (tester) async {
    final (db, library) = await makeLibrary(tester);
    BookSearchHit? opened;
    await openDialog(tester, library, (hit) => opened = hit);

    await tester.enterText(find.byType(TextField).first, '林凡');
    // 防抖 250ms 到点才会真正搜索；pumpAndSettle 不等 timer，须显式推进。
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.textContaining('林凡甲乙丙丁'), findsWidgets);

    // 回车：查询框 Enter = 跳到当前游标命中（默认第一条）并关闭对话框。
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(opened, isNotNull);
    expect(opened!.offset, 0);
    await tester.runAsync(() => db.close());
  });

  testWidgets('结果列表 ↑/↓ 移动游标（焦点在输入框时也生效），Enter 打开当前命中', (tester) async {
    final (db, library) = await makeLibrary(tester);
    BookSearchHit? opened;
    await openDialog(tester, library, (hit) => opened = hit);

    await tester.enterText(find.byType(TextField).first, '林凡');
    await tester.pump(const Duration(milliseconds: 300)); // 防抖到点
    await tester.pumpAndSettle();

    // ↓ 一次：游标移到第二条命中（offset 6）；Enter 打开它。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(opened, isNotNull);
    expect(opened!.offset, 6);
    await tester.runAsync(() => db.close());
  });

  testWidgets('替换预览仅由替换框 Enter 触发（预览列表出现）', (tester) async {
    final (db, library) = await makeLibrary(tester);
    var opened = 0;
    await openDialog(tester, library, (_) => opened++);

    // 展开替换面板（顶栏 chevron）。
    await tester.tap(find.byTooltip('展开替换'));
    await tester.pumpAndSettle();

    // 输入查询并等搜索完成；不动回车。
    await tester.enterText(find.byType(TextField).first, '林凡');
    await tester.pump(const Duration(milliseconds: 300)); // 防抖到点
    await tester.pumpAndSettle();

    // 替换框 Enter → 触发预览。
    await tester.enterText(find.byType(TextField).at(1), '林零');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.textContaining('替换预览 ·'), findsOneWidget);
    expect(opened, 0); // 未发生跳转
    await tester.runAsync(() => db.close());
  });
}
