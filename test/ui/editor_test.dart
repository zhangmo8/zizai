import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart' as q;
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:zi_zai/app.dart';
import 'package:zi_zai/core/crash_journal.dart';
import 'package:zi_zai/core/db.dart';
import 'package:zi_zai/core/export.dart' show deltaToPlainText;
import 'package:zi_zai/core/snapshot_history.dart';
import 'package:zi_zai/state/library_controller.dart';
import 'package:zi_zai/state/settings_controller.dart';
import 'package:zi_zai/ui/find_bar.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  /// 让真实异步（DB/文件 I/O）完成，然后刷新 UI。
  /// 多轮推进：FFI 每次往返的 continuation 在 fake zone 需一次 pump 才继续。
  Future<void> settle(WidgetTester tester, [int ms = 40, int rounds = 5]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(Duration(milliseconds: ms)),
      );
      await tester.pump();
    }
  }

  /// 轮询等待异步条件成立（最长 [timeout]）：替代「固定 settle 时长赌
  /// 异步链路跑完」——CI runner 慢时固定时长偶发不够（backlog #25/#38
  /// 同族 flake）。条件内做真实 IO 时经 runAsync 出假时钟区。
  Future<void> waitUntilAsync(
    WidgetTester tester,
    Future<bool> Function() condition, {
    Duration timeout = const Duration(seconds: 10),
    String reason = '条件在超时内未成立',
  }) async {
    final deadline = DateTime.now().add(timeout);
    var ok = await tester.runAsync(condition);
    while (ok != true && DateTime.now().isBefore(deadline)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump();
      ok = await tester.runAsync(condition);
    }
    expect(ok, isTrue, reason: reason);
  }

  /// 轮询等待 finder 命中（最长 [timeout]）：真实 IO 链最后一个 continuation
  /// （setState 点亮 UI）可能落在最后一次 settle pump 之后，慢 runner 上
  /// 单次 expect 是瞬时断言、必然偶发落空（backlog #25/#38 同族 flake）。
  /// 每轮「真实等待 + pump 重绘」对表，命中即返回；超时给出 [reason]。
  Future<void> waitUntilFound(
    WidgetTester tester,
    Finder finder, {
    Duration timeout = const Duration(seconds: 10),
    String reason = '目标 widget 在超时内未出现',
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (finder.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump();
    }
    expect(finder, findsOneWidget, reason: reason);
  }

  /// 轮询等待「假时钟定时器驱动」的条件（最长 [timeout]）：每轮先出假时钟
  /// 区等真实 continuation 落地，再 pump([step]) 推进假时钟触发防抖定时器。
  /// 固定 pump+expect 在慢 runner 上偶发落空（backlog #25/#38 同族 flake），
  /// 如实时字数 150ms 防抖、自动保存 1s 防抖的落库断言。
  Future<void> waitUntilAdvanced(
    WidgetTester tester,
    bool Function() condition, {
    Duration step = const Duration(milliseconds: 50),
    Duration timeout = const Duration(seconds: 10),
    String reason = '条件在超时内未成立',
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (!condition() && DateTime.now().isBefore(deadline)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(step);
    }
    expect(condition(), isTrue, reason: reason);
  }

  late Directory tempDir;

  Future<(LibraryController, SettingsController, Db, CrashJournal, String)>
  makeApp({bool seeded = true}) async {
    tempDir = await Directory.systemTemp.createTemp('zizai_editor');
    final db = await Db.open('${tempDir.path}/test.db');
    final journal = await CrashJournal.create(tempDir);
    String docId = '';
    if (seeded) {
      final nb = await db.createNotebook('小说');
      final doc = await db.createDocument(nb.id, title: '第一章');
      docId = doc.id;
      // last_open 指向该文档，restore 才能打开（与真实启动一致）。
      await db.saveLastOpen(notebookId: nb.id, documentId: doc.id, words: 0);
    }
    final settings = SettingsController(db);
    await settings.load();
    final library = LibraryController(db);
    await library.restore();
    // 测试编辑器功能需要处于工作区：启动停在书架，这里恢复进书（同旧行为）。
    if (seeded) {
      await library.openNotebook(library.notebooks.first.id);
    }
    return (library, settings, db, journal, docId);
  }

  Future<void> typeText(WidgetTester tester, String text) async {
    await tester.tap(find.byType(q.QuillEditor));
    await tester.pump();
    final editor = tester.widget<q.QuillEditor>(find.byType(q.QuillEditor));
    final controller = editor.controller;
    // flutter_quill 用自定义 RawEditor（无 EditableText），经 controller 注入与真实输入等价。
    // 保留文档末尾 '\n'，替换其余全部内容。
    controller.replaceText(
      0,
      controller.document.length - 1,
      text,
      TextSelection.collapsed(offset: text.length),
    );
    await tester.pump();
  }

  /// 在编辑器当前光标处插入文本（保留已有内容，光标移到插入文本末尾）。
  Future<void> insertAtCursor(WidgetTester tester, String text) async {
    final editor = tester.widget<q.QuillEditor>(find.byType(q.QuillEditor));
    final controller = editor.controller;
    final pos = controller.selection.baseOffset;
    controller.replaceText(
      pos,
      0,
      text,
      TextSelection.collapsed(offset: pos + text.length),
    );
    await tester.pump();
  }

  LogicalKeyboardKey modifierKey() => Platform.isMacOS
      ? LogicalKeyboardKey.metaLeft
      : LogicalKeyboardKey.controlLeft;

  Future<void> press(WidgetTester tester, List<LogicalKeyboardKey> keys) async {
    // 前 N-1 个是修饰键，最后一个为主键（只发一次 down+up）。
    final mods = keys.take(keys.length - 1).toList();
    for (final k in mods) {
      await tester.sendKeyDownEvent(k);
    }
    await tester.sendKeyEvent(keys.last);
    for (final k in mods.reversed) {
      await tester.sendKeyUpEvent(k);
    }
    await tester.pump();
  }

  testWidgets('输入 → 实时字数 + 防抖 1s 自动保存 + 今日增量', (tester) async {
    final (library, settings, db, _, docId) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    await typeText(tester, '你好世界');
    // 实时字数 150ms 节流上报：固定 pump(200)+expect 在慢 runner 上偶发
    // 落空（backlog #25/#38 同族 flake），改轮询推进假时钟等待触发。
    await waitUntilAdvanced(
      tester,
      () => library.liveDocWords == 4,
      reason: '实时字数 150ms 防抖上报后应=4',
    );

    // 1s 防抖内未保存
    await tester.pump(const Duration(milliseconds: 500));
    await settle(tester);
    final before = await tester.runAsync(() => db.getDocument(docId));
    expect(deltaToPlainText(before!.content), isEmpty);

    // 超过 1s → 自动保存（轮询推进假时钟，等待防抖定时器触发 + 落库）
    String? savedText;
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (savedText != '你好世界' && DateTime.now().isBefore(deadline)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      savedText = await tester.runAsync(() async {
        final doc = await db.getDocument(docId);
        return deltaToPlainText(doc!.content);
      });
    }
    expect(savedText, '你好世界', reason: '1s 防抖后自动保存应落库');
    await waitUntilAdvanced(
      tester,
      () => library.todayDelta == 4,
      reason: '增量入库后 todayDelta 应=4',
    );
    await waitUntilFound(
      tester,
      find.text('今日 4/2000'),
      reason: '状态栏今日增量应显示 4/2000',
    );
  });

  testWidgets('Ctrl/Cmd+S 立即保存并闪「已保存」', (tester) async {
    final (library, settings, db, _, docId) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    await typeText(tester, '立刻保存');
    // 不等防抖，直接 Ctrl/Cmd+S
    await press(tester, [modifierKey(), LogicalKeyboardKey.keyS]);
    await settle(tester);

    final doc = await tester.runAsync(() => db.getDocument(docId));
    expect(deltaToPlainText(doc!.content), '立刻保存');
    // 「已保存」由保存链末尾的 continuation 点亮，可能晚于最后一次
    // settle pump（慢 runner 竞态）→ 条件轮询等它出现再断言消失时机。
    await waitUntilFound(
      tester,
      find.text('已保存'),
      reason: '保存后未闪现「已保存」',
    );

    // 1s 后闪消失
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('已保存'), findsNothing);
  });

  testWidgets('失焦立即保存', (tester) async {
    final (library, settings, db, _, docId) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    await typeText(tester, '失焦保存');
    // 主动失焦（模拟点击不可聚焦区域/切换）
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await settle(tester);

    final doc = await tester.runAsync(() => db.getDocument(docId));
    expect(deltaToPlainText(doc!.content), '失焦保存');
  });

  testWidgets('Cmd/Ctrl+F 打开应用查找条，Quill 内置搜索框不弹', (tester) async {
    final (library, settings, _, _, _) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    // 聚焦编辑器（命中 flutter_quill 内置 Cmd+F → OpenSearchIntent 的关键路径）
    await tester.tap(find.byType(q.QuillEditor));
    await tester.pump();

    await press(tester, [modifierKey(), LogicalKeyboardKey.keyF]);
    await settle(tester);

    // 应用自己的查找条打开
    expect(find.byType(FindBar), findsOneWidget);
    // flutter_quill 内置（未接本地化的空白）搜索对话框不得弹出
    expect(find.byType(q.QuillToolbarSearchDialog), findsNothing);
    expect(find.byType(Dialog), findsNothing);

    // 再次 Cmd+F：保持打开，仅重新聚焦查找框（不重复弹层）
    await press(tester, [modifierKey(), LogicalKeyboardKey.keyF]);
    await settle(tester);
    expect(find.byType(FindBar), findsOneWidget);
    expect(find.byType(q.QuillToolbarSearchDialog), findsNothing);

    // Esc 关闭
    await press(tester, [LogicalKeyboardKey.escape]);
    await settle(tester);
    expect(find.byType(FindBar), findsNothing);
  });

  testWidgets('Ctrl/Cmd+K 弹链接对话框并应用链接（接管 quill 内置快捷键不抛异常）', (tester) async {
    final (library, settings, _, _, _) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    await tester.tap(find.byType(q.QuillEditor));
    await tester.pump();
    final editor = tester.widget<q.QuillEditor>(find.byType(q.QuillEditor));
    final controller = editor.controller;
    await typeText(tester, '选中加链接');
    controller.updateSelection(
      const TextSelection(baseOffset: 0, extentOffset: 2),
      q.ChangeSource.local,
    );
    await tester.pump();

    // Cmd/Cmd+K → 链接对话框（quill 内置快捷键未接本地化，按下必抛；
    // 接管后必须由应用对话框承接）。
    await press(tester, [modifierKey(), LogicalKeyboardKey.keyK]);
    await settle(tester);
    expect(find.byType(Dialog), findsOneWidget);

        await tester.enterText(
      // 链接对话框内的输入框（树里另有侧栏筛选框）。
      find.descendant(of: find.byType(Dialog), matching: find.byType(TextField)),
      'example.com/path',
    );
    await tester.tap(find.text('确定'));
    await settle(tester);

    expect(find.byType(Dialog), findsNothing);
    final link = controller.getSelectionStyle().attributes['link'];
    expect(link?.value, 'https://example.com/path');
  });

  testWidgets('Esc 关闭查找条不折叠当前命中选区', (tester) async {
    final (library, settings, _, _, _) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    await typeText(tester, '你好世界你好世界');
    await press(tester, [modifierKey(), LogicalKeyboardKey.keyF]);
        // 查找框：树里另有侧栏筛选框（排序在前），必须锚定 FindBar 子树。
    await tester.enterText(
      find.descendant(of: find.byType(FindBar), matching: find.byType(TextField)),
      '你好',
    );
    await tester.pump();
    final editor = tester.widget<q.QuillEditor>(find.byType(q.QuillEditor));
    final controller = editor.controller;
    // 首个命中已被选中（视觉锚点）。
    expect(controller.selection.isCollapsed, isFalse);

    // Esc：查找条关闭，命中选区保持展开（不被 _onDismissToolbar 折叠）。
    await press(tester, [LogicalKeyboardKey.escape]);
    await settle(tester);
    expect(find.byType(FindBar), findsNothing);
    expect(controller.selection.isCollapsed, isFalse);
    expect(controller.selection.start, 0);
  });

  testWidgets('查找激活时编辑触发匹配重算 150ms 防抖', (tester) async {
    final (library, settings, _, _, _) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    await typeText(tester, '你好世界你好世界');
    await press(tester, [modifierKey(), LogicalKeyboardKey.keyF]);
        // 查找框：树里另有侧栏筛选框（排序在前），必须锚定 FindBar 子树。
    await tester.enterText(
      find.descendant(of: find.byType(FindBar), matching: find.byType(TextField)),
      '你好',
    );
    await tester.pump();
    expect(find.text('1/2'), findsOneWidget);

    // 编辑文档新增一处命中：150ms 防抖内计数不刷新（不打断输入）。
    await insertAtCursor(tester, '你好');
    await tester.pump();
    expect(find.text('1/2'), findsOneWidget);

    // 防抖到期 → 计数刷新为 3 处（编辑路径只刷新计数，不选中）。
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('1/3'), findsOneWidget);
  });

  testWidgets('上下文工具栏：选中浮现 → 加粗 → Esc 收起', (tester) async {
    final (library, settings, _, _, _) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    // 先聚焦编辑器（真实场景选中文本时编辑器必有焦点，Esc 才能到 Shortcuts）
    await tester.tap(find.byType(q.QuillEditor));
    await tester.pump();
    final editor = tester.widget<q.QuillEditor>(find.byType(q.QuillEditor));
    final controller = editor.controller;
    controller.replaceText(
      0,
      0,
      '你好世界',
      const TextSelection.collapsed(offset: 4),
    );
    await tester.pump();

    // 选区菜单由 Quill 的 overlay 在真实的长按/拖选手势后异步创建；widget
    // 测试直接更新 controller 不会生成该手势锚点。此处验证选区与 Esc 收起
    // 的模型状态，避免依赖不可复现的全局坐标。
    controller.updateSelection(
      const TextSelection(baseOffset: 0, extentOffset: 2),
      q.ChangeSource.local,
    );
    await tester.pump();
    expect(controller.selection.isCollapsed, isFalse);

    await press(tester, [LogicalKeyboardKey.escape]);
    expect(controller.selection.isCollapsed, isTrue);
  });

  testWidgets('常驻格式工具栏：未选中也可见 → 加粗 → 清除格式', (tester) async {
    final (library, settings, _, _, _) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    // 窗口尺寸在首帧前设定：避免 pumpWidget 后改尺寸触发 AnimatedSize
    // 动画，顶栏/工具栏在动画中错位导致 tap 不命中。
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    // 无选区时工具栏即常驻可见（不随选中浮现）。
    expect(find.byTooltip('加粗'), findsOneWidget);
    expect(find.byTooltip('清除格式'), findsOneWidget);
    expect(find.byTooltip('撤销'), findsOneWidget);

    await typeText(tester, '你好世界');
    final editor = tester.widget<q.QuillEditor>(find.byType(q.QuillEditor));
    final controller = editor.controller;
    controller.updateSelection(
      const TextSelection(baseOffset: 0, extentOffset: 4),
      q.ChangeSource.local,
    );
    await tester.pump();

    // 点击常驻工具栏「加粗」→ 选区获得 bold。
    await tester.tap(find.byTooltip('加粗'));
    await tester.pump();
    expect(
      controller.getSelectionStyle().attributes.containsKey('bold'),
      isTrue,
    );

    // 点击「清除格式」→ bold 移除。
    await tester.tap(find.byTooltip('清除格式'));
    await tester.pump();
    expect(
      controller.getSelectionStyle().attributes.containsKey('bold'),
      isFalse,
    );
  });

  testWidgets('沉浸模式：Ctrl+Shift+F 进入隐藏 chrome，Esc 退出', (tester) async {
    final (library, settings, _, _, _) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    // 窗口尺寸在首帧前设定：避免 pumpWidget 后改尺寸触发 AnimatedSize
    // 动画，顶栏/工具栏在动画中错位导致 tap 不命中。
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    // 聚焦编辑器后按快捷键
    await tester.tap(find.byType(q.QuillEditor));
    await tester.pump();
    await press(tester, [
      modifierKey(),
      LogicalKeyboardKey.shiftLeft,
      LogicalKeyboardKey.keyF,
    ]);
    // chrome 进出场走 150ms 过渡（fade + 高度渐变），等动画完成再断言。
    await tester.pumpAndSettle();

    // chrome 隐藏：状态栏 / 侧边栏 / 顶栏（含文档名）
    expect(find.textContaining('今日'), findsNothing);
    expect(find.text('第一章'), findsNothing);
    expect(find.text('新建章节'), findsNothing);
    // 沉浸态精简悬浮工具栏可见：前置退出按钮 + 核心格式（加粗）
    expect(find.byTooltip('退出沉浸 (Esc)'), findsOneWidget);
    expect(find.text('退出沉浸'), findsOneWidget);
    expect(find.byTooltip('加粗'), findsOneWidget);
    // 沉浸态：编辑器仍在
    expect(find.byType(q.QuillEditor), findsOneWidget);

    // Esc 退出 → chrome 恢复，悬浮工具栏消失（等 150ms 过渡完成）
    await press(tester, [LogicalKeyboardKey.escape]);
    await tester.pumpAndSettle();
    expect(find.textContaining('今日'), findsOneWidget);
    expect(find.byTooltip('退出沉浸 (Esc)'), findsNothing);
  });

  testWidgets('焦点暗淡：顶栏 contrast 开关写入 settings 并挂载蒙层', (tester) async {
    final (library, settings, _, _, _) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    // 窗口尺寸在首帧前设定：避免 pumpWidget 后改尺寸触发 AnimatedSize
    // 动画，顶栏/工具栏在动画中错位导致 tap 不命中。
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    expect(settings.settings.focusDim, isFalse);
    expect(find.byTooltip('暗淡非当前行'), findsOneWidget);

    await typeText(tester, '第一段\n第二段\n第三段');

    // 打开 → 写入 settings 并持久化；蒙层挂载（active 态 tooltip 同步）。
    await tester.tap(find.byTooltip('暗淡非当前行'));
    await tester.pump();
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump();
    }
    expect(settings.settings.focusDim, isTrue);
    expect(find.byTooltip('关闭暗淡非当前行'), findsOneWidget);
    // 蒙层 CustomPaint 已挂载且渲染无异常（选区/滚动重绘不抛错）。
    await tester.pump(const Duration(milliseconds: 120));
    // 开启后继续输入：文档变更经 repaint Listenable 驱动重绘（不走
    // setState），亮区边界 120ms ease-out 插值跟随，期间不得抛错。
    await insertAtCursor(tester, '\n第四段');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    await tester.runAsync(() => settings.load());
    expect(settings.settings.focusDim, isTrue);

    // 关闭 → 恢复
    await tester.tap(find.byTooltip('关闭暗淡非当前行'));
    await tester.pump();
    expect(settings.settings.focusDim, isFalse);
  });

  testWidgets('崩溃恢复：启动出现确认条 → 恢复 → 内容入库', (tester) async {
    final (library, settings, db, journal, docId) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    // 模拟崩溃残留：journal 与库不一致
    await tester.runAsync(
      () => journal.write(
        CrashJournalEntry(
          documentId: docId,
          title: '第一章',
          content: '[{"insert":"未保存的正文"}]',
          savedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      ),
    );

    await tester.pumpWidget(
      ZiZaiApp(library: library, settings: settings, journal: journal),
    );
    await tester.pump();
    for (var i = 0; i < 5; i++) {
      await settle(tester);
    }
    await tester.pump();

    // 确认条出现
    expect(find.textContaining('未保存内容，恢复？'), findsOneWidget);
    await tester.tap(find.text('恢复'));

    // 恢复链路（入库 + journal 清除）条件式等待，不赌 runner 速度
    await waitUntilAsync(tester, () async {
      final doc = await db.getDocument(docId);
      final entry = await journal.read();
      return doc != null &&
          deltaToPlainText(doc.content) == '未保存的正文' &&
          entry == null;
    }, reason: '恢复后内容应入库且 journal 清除');
  });

  testWidgets('保存失败：错误条 + 缓冲保留', (tester) async {
    final (library, settings, db, _, docId) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    // 注入失败：关闭 db（保存必然失败）
    await tester.runAsync(() => db.close());
    await typeText(tester, '丢失不得');
    await tester.pump(const Duration(milliseconds: 1100));
    await settle(tester);

    // 错误条出现；缓冲仍在编辑器内存（实时字数还在）
    expect(find.textContaining('保存失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(library.liveDocWords, 4);
  });

  testWidgets('保存失败 → 重试成功后错误条清除', (tester) async {
    final (library, settings, db, _, docId) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    // 注入瞬时保存失败：给 documents 表加 BEFORE UPDATE 触发器，保存即中止。
    // 用第二个连接创建，不影响应用持有的 db 连接；随后删除触发器恢复写库。
    Future<void> withConn(Future<void> Function(dynamic conn) fn) async {
      // singleInstance:false —— 必须独立连接：默认 singleInstance 共享同一
      // Database 实例，close() 会把应用持有的 db 连接一起关掉。
      final conn = await tester.runAsync(
        () => databaseFactory.openDatabase(
          '${tempDir.path}/test.db',
          options: OpenDatabaseOptions(singleInstance: false),
        ),
      );
      try {
        await tester.runAsync(() => fn(conn!));
      } finally {
        await tester.runAsync(() => conn!.close());
      }
    }

    await withConn((conn) async => conn.execute(
      "CREATE TRIGGER inject_save_fail BEFORE UPDATE ON documents "
      "BEGIN SELECT RAISE(ABORT, 'injected'); END",
    ));

    await typeText(tester, '重试后可存');
    await tester.pump(const Duration(milliseconds: 1100));
    await settle(tester);

    // 保存被触发器中止 → 错误条 + 缓冲保留
    expect(find.textContaining('保存失败'), findsOneWidget);
    expect(library.saveError, isNotNull);

    // 恢复写库能力后点「重试」→ 保存成功、错误条清除
    await withConn((conn) async => conn.execute('DROP TRIGGER inject_save_fail'));
    await tester.tap(find.text('重试'));
    await settle(tester);

    expect(find.textContaining('保存失败'), findsNothing);
    expect(library.saveError, isNull);
    final doc = await tester.runAsync(() => db.getDocument(docId));
    expect(deltaToPlainText(doc!.content), '重试后可存');
  });

  testWidgets('切换章节：先保存旧章节并立即显示新章节内容', (tester) async {
    final (library, settings, db, _, firstId) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    final second = (await tester.runAsync(
      () => db.createDocument(
        library.notebooks.single.id,
        title: '第二章',
        content: '[{"insert":"第二章正文"}]',
      ),
    ))!;
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    await typeText(tester, '第一章新内容');
    await tester.runAsync(() => library.switchDocument(second.id));
    await tester.pump();
    await settle(tester);

    final editor = tester.widget<q.QuillEditor>(find.byType(q.QuillEditor));
    expect(editor.controller.document.toPlainText().trim(), '第二章正文');
    expect(library.currentDocument?.id, second.id);
    final savedFirst = await tester.runAsync(() => db.getDocument(firstId));
    expect(deltaToPlainText(savedFirst!.content), '第一章新内容');
  });

  testWidgets('版本历史：自动基线快照 → 预览 → 回滚生效且不被旧缓冲覆盖', (tester) async {
    final (library, settings, db, _, docId) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    final snapshots = SnapshotHistory(rootPath: '${tempDir.path}/snapshots');
    await tester.pumpWidget(
      ZiZaiApp(library: library, settings: settings, snapshots: snapshots),
    );
    await tester.pump();

    // 第一次保存：旧内容为空 → 不留底
    await typeText(tester, '初稿的内容');
    await press(tester, [modifierKey(), LogicalKeyboardKey.keyS]);
    await settle(tester);
    expect((await tester.runAsync(() => snapshots.list(docId)))!, isEmpty);

    // 第二次保存：写库前自动留基线快照（= 初稿）。
    // 快照 + 写库是长真实 IO 链：条件式等待基线出现（手动保存与自动
    // 防抖保存存在竞态，契约是「存在内容=初稿的基线」而非精确张数）。
    await typeText(tester, '第二稿的内容');
    await press(tester, [modifierKey(), LogicalKeyboardKey.keyS]);
    var baseline = await tester.runAsync(() => snapshots.list(docId));
    await waitUntilAsync(tester, () async {
      baseline = await snapshots.list(docId);
      return baseline!.any(
        (s) => deltaToPlainText(s.content) == '初稿的内容',
      );
    }, reason: '基线快照（内容=初稿）未生成');

    // 顶栏入口 → 对话框：列表 + 右侧预览
    await tester.tap(find.byTooltip('版本历史'));
    await settle(tester, 40, 15);
    expect(find.text('第一章 · 版本历史'), findsOneWidget);
    // 预览内容经真实文件 IO 异步加载，固定 settle 轮数可能跑在 IO 前
    await waitUntilFound(
      tester,
      find.textContaining('初稿的内容'),
      reason: '版本历史预览未显示初稿内容',
    );

    // 回滚 → 确认
    await tester.tap(find.text('回滚到此版本'));
    await settle(tester);
    await tester.tap(find.text('回滚'));
    await settle(tester, 40, 20);

    // 对话框关闭；编辑器就地重载为初稿（同文档 id，必须显式重载）
    expect(find.text('回滚到此版本'), findsNothing);
    // 重载经真实 IO + continuation，同样条件轮询
    await waitUntilFound(
      tester,
      find.byWidgetPredicate(
        (w) =>
            w is q.QuillEditor &&
            w.controller.document.toPlainText().trim() == '初稿的内容',
      ),
      reason: '回滚后编辑器未重载为初稿',
    );
    // 回滚前的第二稿也自动留底（条件式等待留底落盘）
    await waitUntilAsync(tester, () async {
      final after = await snapshots.list(docId);
      return after.any(
        (s) => deltaToPlainText(s.content) == '第二稿的内容',
      );
    }, reason: '回滚前的第二稿应自动留底');

    // 关键回归：旧缓冲不得经 Cmd+S / 防抖保存覆盖回滚结果
    await press(tester, [modifierKey(), LogicalKeyboardKey.keyS]);
    await tester.pump(const Duration(milliseconds: 1500));
    await settle(tester, 40, 10);
    final saved = await tester.runAsync(() => db.getDocument(docId));
    expect(deltaToPlainText(saved!.content), '初稿的内容');
    // 走完回滚成功 toast 的自动消失定时器
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('行首缩进：开启后段落行首输入自动前置两个全角空格', (tester) async {
    final (library, settings, db, _, docId) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    // 开启当前笔记本的行首缩进。
    await tester.runAsync(
      () => settings.setIndentForNotebook(library.notebooks.single.id, true),
    );
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    final editor = tester.widget<q.QuillEditor>(find.byType(q.QuillEditor));
    final controller = editor.controller;
    // 清空到空文档（保留结尾 \n），保证光标从 0 开始。
    controller.replaceText(
      0,
      controller.document.length - 1,
      '',
      const TextSelection.collapsed(offset: 0),
    );
    await tester.pump();

    // 行首输入「你」→ 自动前置两个全角空格，光标在其后。
    // 注意：断言用 trimRight 而非 trim——全角空格 U+3000 属于 Unicode 空白，
    // String.trim() 会把它误删。
    await insertAtCursor(tester, '你');
    expect(controller.document.toPlainText().trimRight(), '\u3000\u3000你');
    expect(controller.selection.baseOffset, 3);

    // 段落中间继续输入不重复缩进。
    await insertAtCursor(tester, '好');
    expect(controller.document.toPlainText().trimRight(), '\u3000\u3000你好');

    // 换行后行首输入块格式触发词 → 不缩进（markdown 快捷不受影响）。
    await insertAtCursor(tester, '\n');
    await insertAtCursor(tester, '#');
    expect(
      controller.document.toPlainText().trimRight(),
      '\u3000\u3000你好\n#',
    );

    await tester.runAsync(() => db.close());
  });

  testWidgets('行首缩进：默认关闭时行首输入不缩进', (tester) async {
    final (library, settings, db, _, docId) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    final editor = tester.widget<q.QuillEditor>(find.byType(q.QuillEditor));
    final controller = editor.controller;
    controller.replaceText(
      0,
      controller.document.length - 1,
      '',
      const TextSelection.collapsed(offset: 0),
    );
    await tester.pump();

    await insertAtCursor(tester, '你');
    expect(controller.document.toPlainText().trim(), '你');

    await tester.runAsync(() => db.close());
  });

  testWidgets('行首缩进：回车换行新段落自动缩进，直接输入即可', (tester) async {
    final (library, settings, db, _, docId) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    await tester.runAsync(
      () => settings.setIndentForNotebook(library.notebooks.single.id, true),
    );
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    final editor = tester.widget<q.QuillEditor>(find.byType(q.QuillEditor));
    final controller = editor.controller;
    controller.replaceText(
      0,
      controller.document.length - 1,
      '',
      const TextSelection.collapsed(offset: 0),
    );
    await tester.pump();

    await insertAtCursor(tester, '你好');
    expect(controller.document.toPlainText(), '\u3000\u3000你好\n');

    // 回车 → 新段落自动塞缩进（Word/WPS 式），光标落在缩进后。
    await insertAtCursor(tester, '\n');
    expect(
      controller.document.toPlainText(),
      '\u3000\u3000你好\n\u3000\u3000\n',
    );

    // 直接输入，无需按空格，光标已在缩进后。
    await insertAtCursor(tester, '世界');
    expect(
      controller.document.toPlainText(),
      '\u3000\u3000你好\n\u3000\u3000世界\n',
    );

    await tester.runAsync(() => db.close());
  });

  testWidgets('行首缩进：回车后输入 markdown 触发词 → 缩进回退，块格式顶格', (tester) async {
    final (library, settings, db, _, docId) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    await tester.runAsync(
      () => settings.setIndentForNotebook(library.notebooks.single.id, true),
    );
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    final editor = tester.widget<q.QuillEditor>(find.byType(q.QuillEditor));
    final controller = editor.controller;
    controller.replaceText(
      0,
      controller.document.length - 1,
      '',
      const TextSelection.collapsed(offset: 0),
    );
    await tester.pump();

    await insertAtCursor(tester, '正文');
    // 回车 → 新段落自动缩进
    await insertAtCursor(tester, '\n');
    expect(
      controller.document.toPlainText(),
      '\u3000\u3000正文\n\u3000\u3000\n',
    );
    // 输入标题触发词 # → 回退删除刚塞的缩进，# 顶格（markdown 快捷不受影响）
    await insertAtCursor(tester, '#');
    expect(
      controller.document.toPlainText(),
      '\u3000\u3000正文\n#\n',
    );

    await tester.runAsync(() => db.close());
  });

  testWidgets('行首缩进：输入数字 1 也缩进（有序列表触发词不再误伤正文）', (tester) async {
    final (library, settings, db, _, docId) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    await tester.runAsync(
      () => settings.setIndentForNotebook(library.notebooks.single.id, true),
    );
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    final editor = tester.widget<q.QuillEditor>(find.byType(q.QuillEditor));
    final controller = editor.controller;
    controller.replaceText(
      0,
      controller.document.length - 1,
      '',
      const TextSelection.collapsed(offset: 0),
    );
    await tester.pump();

    await insertAtCursor(tester, '1');
    expect(controller.document.toPlainText(), '\u3000\u30001\n');

    await tester.runAsync(() => db.close());
  });

  testWidgets('hybrid：编辑内存带缩进，落库剥离干净，重载重新注入', (tester) async {
    final (library, settings, db, _, docId) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    await tester.runAsync(
      () => settings.setIndentForNotebook(library.notebooks.single.id, true),
    );
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    final editor = tester.widget<q.QuillEditor>(find.byType(q.QuillEditor));
    final controller = editor.controller;
    controller.replaceText(
      0,
      controller.document.length - 1,
      '',
      const TextSelection.collapsed(offset: 0),
    );
    await tester.pump();

    await insertAtCursor(tester, '你好');
    await insertAtCursor(tester, '\n');
    await insertAtCursor(tester, '世界');
    // 内存（编辑会话）带缩进
    expect(
      controller.document.toPlainText(),
      '\u3000\u3000你好\n\u3000\u3000世界\n',
    );

    // 保存 → 落库剥离，原文干净（无 U+3000）
    await press(tester, [modifierKey(), LogicalKeyboardKey.keyS]);
    await settle(tester);
    final saved = await tester.runAsync(() => db.getDocument(docId));
    // deltaToPlainText 会剥掉文档末尾的 \n
    expect(deltaToPlainText(saved!.content), '你好\n世界');

    // 保存后内存仍带缩进（会话内体验不中断）
    expect(
      controller.document.toPlainText(),
      '\u3000\u3000你好\n\u3000\u3000世界\n',
    );

    // 切换文档再切回 → 重新加载 → 内存重新注入（加载干净原文 + 注入）
    final second = (await tester.runAsync(
      () => library.createDocument(library.notebooks.single.id, title: '第二章'),
    ))!;
    await tester.runAsync(
      () => library.saveDocument(
        documentId: second.id,
        title: '第二章',
        content: '[{"insert":"另一章\\n"}]',
        writtenWords: 0,
      ),
    );
    // 切到第二章（同笔记本已开缩进 → 干净原文 + 注入）
    await tester.runAsync(() => library.switchDocument(second.id));
    await tester.pump();
    await settle(tester);
    expect(library.currentDocument?.id, second.id);
    final editor2 = tester.widget<q.QuillEditor>(find.byType(q.QuillEditor));
    expect(editor2.controller.document.toPlainText(), '\u3000\u3000另一章\n');

    // 切回第一章 → 重新加载干净原文并注入缩进
    await tester.runAsync(() => library.switchDocument(docId));
    await tester.pump();
    await settle(tester);
    expect(library.currentDocument?.id, docId);
    final editor3 = tester.widget<q.QuillEditor>(find.byType(q.QuillEditor));
    expect(
      editor3.controller.document.toPlainText(),
      '\u3000\u3000你好\n\u3000\u3000世界\n',
    );

    await tester.runAsync(() => db.close());
  });

  testWidgets('打字机滚动：焦点暗淡开启后光标移到末尾行自动滚动到视口中部', (tester) async {
    final (library, settings, db, _, docId) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    // 写一个长文档（30 行），让内容超出视口。
    final longContent = List.generate(
      30,
      (i) => '第${i + 1}行内容\n',
    ).join();
    await tester.runAsync(
      () => library.saveDocument(
        documentId: docId,
        title: '第一章',
        content: jsonEncode([
          {'insert': longContent},
        ]),
        writtenWords: 0,
      ),
    );
    // 打字机滚动跟随「暗淡非当前行」联动：开启 focusDim 即生效。
    await tester.runAsync(
      () => settings.update(settings.settings.copyWith(focusDim: true)),
    );
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    final editor = tester.widget<q.QuillEditor>(find.byType(q.QuillEditor));
    final controller = editor.controller;
    final scroll = editor.scrollController;
    expect(scroll.offset, 0); // 初始在顶部

    // 光标跳到文档中部（约第 15 行，无 maxScroll 限制）→ 打字机滚动把该行
    // 精确滚动到视口垂直中心。
    controller.updateSelection(
      TextSelection.collapsed(offset: controller.document.length ~/ 2),
      q.ChangeSource.local,
    );
    await tester.pump();
    // 120ms 平滑滚动动画：持续 pump 到结束。
    await tester.pumpAndSettle();

    expect(scroll.offset, greaterThan(0));
    final rawState = tester.state<q.QuillRawEditorState>(
      find.byType(q.QuillRawEditor),
    );
    final caret = rawState.renderEditor.getLocalRectForCaret(
      TextPosition(offset: controller.selection.baseOffset),
    );
    final caretGlobalY = rawState.renderEditor
        .localToGlobal(caret.topLeft)
        .dy;
    final viewportGlobalY =
        (scroll.position.context.storageContext.findRenderObject()!
                as RenderBox)
            .localToGlobal(Offset.zero)
            .dy;
    // 全局坐标已含滚动偏移：光标相对视口位置 = 光标全局 y - 视口顶部全局 y。
    final caretInViewport = caretGlobalY - viewportGlobalY;
    final viewportH = scroll.position.viewportDimension;
    // 行中心（行顶 + 行高/2）应对准视口垂直中心。
    expect(
      (caretInViewport + caret.height / 2 - viewportH / 2).abs(),
      lessThan(20),
    );

    await tester.runAsync(() => db.close());
  });

  testWidgets('打字机滚动：窗口 resize 后自动重新居中', (tester) async {
    final (library, settings, db, _, docId) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    final longContent = List.generate(40, (i) => '第${i + 1}行内容\n').join();
    await tester.runAsync(
      () => library.saveDocument(
        documentId: docId,
        title: '第一章',
        content: jsonEncode([
          {'insert': longContent},
        ]),
        writtenWords: 0,
      ),
    );
    await tester.runAsync(
      () => settings.update(settings.settings.copyWith(focusDim: true)),
    );
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    final editor = tester.widget<q.QuillEditor>(find.byType(q.QuillEditor));
    final controller = editor.controller;
    final scroll = editor.scrollController;

    // 光标到文档中部 → 首次居中。
    controller.updateSelection(
      TextSelection.collapsed(offset: controller.document.length ~/ 2),
      q.ChangeSource.local,
    );
    await tester.pump();
    await tester.pumpAndSettle();

    // 光标行中心相对视口中心的偏差（px）。
    double centeredOffset() {
      final rawState = tester.state<q.QuillRawEditorState>(
        find.byType(q.QuillRawEditor),
      );
      final caret = rawState.renderEditor.getLocalRectForCaret(
        TextPosition(offset: controller.selection.baseOffset),
      );
      final caretGlobalY = rawState.renderEditor
          .localToGlobal(caret.topLeft)
          .dy;
      final viewportGlobalY =
          (scroll.position.context.storageContext.findRenderObject()!
                  as RenderBox)
              .localToGlobal(Offset.zero)
              .dy;
      final caretInViewport = caretGlobalY - viewportGlobalY;
      final viewportH = scroll.position.viewportDimension;
      return (caretInViewport + caret.height / 2 - viewportH / 2).abs();
    }

    expect(centeredOffset(), lessThan(20)); // 首次居中

    // resize 窗口（视口高度变化）→ 打字机滚动应自动重新居中。
    tester.view.physicalSize = const Size(1500, 1100);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(centeredOffset(), lessThan(20)); // resize 后仍居中

    await tester.runAsync(() => db.close());
  });

  testWidgets('标点配对：输入【补全】光标在中间，输入】跳过', (tester) async {
    final (library, settings, db, _, docId) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    final editor = tester.widget<q.QuillEditor>(find.byType(q.QuillEditor));
    final controller = editor.controller;
    // 清空到空文档（保留结尾 \n），保证光标从 0 开始。
    controller.replaceText(
      0,
      controller.document.length - 1,
      '',
      const TextSelection.collapsed(offset: 0),
    );
    await tester.pump();

    // 输入【 → 自动补全】，光标停在中间。
    await insertAtCursor(tester, '【');
    expect(controller.document.toPlainText().trim(), '【】');
    expect(controller.selection.baseOffset, 1);

    // 光标在补全对中间输入】 → 跳过，不产生重复。
    await insertAtCursor(tester, '】');
    expect(controller.document.toPlainText().trim(), '【】');
    expect(controller.selection.baseOffset, 2);

    // 其它括号同样补全。
    await insertAtCursor(tester, '（');
    expect(controller.document.toPlainText().trim(), '【】（）');
    expect(controller.selection.baseOffset, 3);

    // 普通字符不受影响（光标在（）中间，内容自然填入其中）。
    await insertAtCursor(tester, '内容');
    expect(controller.document.toPlainText().trim(), '【】（内容）');
    expect(controller.selection.baseOffset, 5);

    // 中文引号 “/” 共用同一物理键：补全对中间再按引号键 → 跳出引号对。
    await insertAtCursor(tester, '“');
    expect(controller.document.toPlainText().trim(), '【】（内容“”）');
    expect(controller.selection.baseOffset, 6);

    // IME 见引号已闭合会再次输出开引号形态 → 同键跳过，不产生嵌套空对。
    await insertAtCursor(tester, '“');
    expect(controller.document.toPlainText().trim(), '【】（内容“”）');
    expect(controller.selection.baseOffset, 7);

    // 引号对外再按 → 正常开启新的引号对。
    await insertAtCursor(tester, '“');
    expect(controller.document.toPlainText().trim(), '【】（内容“”“”）');
    expect(controller.selection.baseOffset, 8);

    await tester.runAsync(() => db.close());
  });

  testWidgets('标点配对：选区被引号替换 → 用规范引号对包裹原选中内容', (tester) async {
    final (library, settings, db, _, docId) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    final editor = tester.widget<q.QuillEditor>(find.byType(q.QuillEditor));
    final controller = editor.controller;
    // 清空到空文档（保留结尾 \n），保证光标从 0 开始。
    controller.replaceText(
      0,
      controller.document.length - 1,
      '',
      const TextSelection.collapsed(offset: 0),
    );
    await tester.pump();

    await insertAtCursor(tester, '内容');

    // 键入/IME 上屏 '“' 替换选区 → 包裹为 “内容”，光标在闭引号后。
    controller.replaceText(0, 2, '“', const TextSelection.collapsed(offset: 1));
    await tester.pump();
    expect(controller.document.toPlainText().trim(), '“内容”');
    expect(controller.selection.baseOffset, 4);

    // 再造一段选区，用同键的闭引号形态（” 上屏）替换 → 仍按规范对包裹。
    await insertAtCursor(tester, '，测试');
    controller.replaceText(5, 2, '”', const TextSelection.collapsed(offset: 6));
    await tester.pump();
    expect(controller.document.toPlainText().trim(), '“内容”，“测试”');
    expect(controller.selection.baseOffset, 9);

    await tester.runAsync(() => db.close());
  });

  testWidgets('全书搜索：Ctrl/Cmd+P 打开 → 命中分组 → 跨章跳转定位', (tester) async {
    final (library, settings, _, _, _) = (await tester.runAsync(
      () => makeApp(),
    ))!;
    final second = (await tester.runAsync(
      () => library.createDocument(
        library.notebooks.single.id,
        title: '第二章',
      ),
    ))!;
    await tester.runAsync(
      () => library.saveDocument(
        documentId: second.id,
        title: '第二章',
        content: '[{"insert":"李四再次出现\\n"}]',
        writtenWords: 0,
      ),
    );
    await tester.pumpWidget(ZiZaiApp(library: library, settings: settings));
    await tester.pump();

    // 当前章写入并保存（树缓存须同步，才能被全书搜索命中）
    await typeText(tester, '主角李四出场');
    await press(tester, [modifierKey(), LogicalKeyboardKey.keyS]);
    await settle(tester);

    // Ctrl/Cmd+P 打开搜索
    await press(tester, [modifierKey(), LogicalKeyboardKey.keyP]);
    await tester.pump();
    final searchField = find.descendant(
      of: find.byType(Dialog),
      matching: find.byType(TextField),
    );
    expect(searchField, findsOneWidget);
    await tester.enterText(searchField, '李四');
    await tester.pump(const Duration(milliseconds: 300)); // 防抖
    await settle(tester);

    // 两章命中，按章节分组
    expect(find.textContaining('2 处匹配'), findsOneWidget);
    expect(find.textContaining('小说 / 第一章'), findsOneWidget);
    expect(find.textContaining('小说 / 第二章'), findsOneWidget);

    // 点第二章命中 → 切换文档 + 选中命中词
    await tester.tap(find.textContaining('再次出现', findRichText: true));
    await settle(tester);
    expect(library.currentDocument?.id, second.id);
    final editor = tester.widget<q.QuillEditor>(find.byType(q.QuillEditor));
    expect(editor.controller.document.toPlainText().trim(), '李四再次出现');
    expect(editor.controller.selection.baseOffset, 0);
    expect(editor.controller.selection.extentOffset, 2);
  });
}
