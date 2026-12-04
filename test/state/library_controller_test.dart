import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:zi_zai/core/db.dart';
import 'package:zi_zai/state/library_controller.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<(Db, LibraryController, String, String)> make() async {
    final db = await Db.open(inMemoryDatabasePath);
    final nb = await db.createNotebook('书');
    final doc = await db.createDocument(
      nb.id,
      title: '第一章',
      content: '[{"insert":"起点\\n"}]',
    );
    final library = LibraryController(db);
    await library.restore();
    await library.openNotebook(nb.id);
    return (db, library, nb.id, doc.id);
  }

  test('启动只读元数据；ensureContentsLoaded 才补齐正文', () async {
    final (db, library, nbId, _) = await make();
    expect(library.documentsOf(nbId).single.content, isEmpty);

    await library.ensureContentsLoaded();
    expect(library.documentsOf(nbId).single.content, contains('起点'));

    // 结构刷新（改名/移动等）保留已补的正文。
    await library.renameDocument(library.documentsOf(nbId).single.id, '改名');
    expect(library.documentsOf(nbId).single.content, contains('起点'));

    library.dispose();
    await db.close();
  });

  test('自动保存只刷新今日增量，不 notifyListeners', () async {
    final (db, library, _, docId) = await make();
    var notified = 0;
    library.addListener(() => notified++);
    final before = library.todayDelta;

    await library.saveDocument(
      documentId: docId,
      title: '第一章',
      content: '[{"insert":"起点加两个字\\n"}]',
      writtenWords: 2,
    );

    expect(notified, 0, reason: '自动保存不得触发整壳重建');
    expect(library.todayDelta, before + 2);
    expect(library.currentDocument!.content, contains('起点加两个字'));

    library.dispose();
    await db.close();
  });

  test('handleExternalWrite 重读当前章并发出编辑器重载事件', () async {
    final (db, library, _, docId) = await make();
    var events = 0;
    library.externalWrite.addListener(() => events++);

    // 绕过控制器直接写库（模拟 MCP）。
    await db.saveDocument(
      id: docId,
      title: '第一章',
      content: '[{"insert":"外部追加\\n"}]',
    );
    await library.handleExternalWrite(docId);

    expect(library.currentDocument!.content, contains('外部追加'));
    expect(events, 1);

    library.dispose();
    await db.close();
  });
}
