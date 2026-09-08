/// 全书搜索对话框：按章节分组的跨文档搜索，点击命中跳转，
/// 支持全书替换（替换前预览 → 确认 → 执行）。
/// 键盘：↑/↓ 在命中列表移动游标（焦点在输入框时同样生效），Enter 打开
/// 当前游标命中（默认第一条）；替换预览仅由「预览」按钮或替换框 Enter 触发。
///
/// 设计依据：docs/app/ui-sidebar.md §全书搜索、design.md（6px 浮层、
/// 4px 条目、hover 反馈、accent 高亮命中词）。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show KeyDownEvent, KeyRepeatEvent, LogicalKeyboardKey;

import '../app.dart' show appColorsOf;
import '../core/book_search.dart';
import '../core/models.dart' show Notebook;
import '../state/library_controller.dart';
import '../util/debounce.dart';
import 'zz.dart';

/// 打开全书搜索。[onOpen] 收到被点中的命中（对话框已关闭后调用）。
Future<void> showBookSearchDialog(
  BuildContext context, {
  required LibraryController library,
  required void Function(BookSearchHit hit) onOpen,
  String? scopeNotebookId,
}) {
  return showDialog<void>(
    context: context,
    builder: (context) => Dialog(
      alignment: const Alignment(0, -0.4),
      child: _BookSearchPanel(
        library: library,
        onOpen: onOpen,
        scopeNotebookId: scopeNotebookId,
      ),
    ),
  );
}

class _BookSearchPanel extends StatefulWidget {
  const _BookSearchPanel({
    required this.library,
    required this.onOpen,
    this.scopeNotebookId,
  });

  final LibraryController library;
  final void Function(BookSearchHit hit) onOpen;

  /// 非 null 时只搜索该书（单书工作区）；null = 全书搜索。
  final String? scopeNotebookId;

  @override
  State<_BookSearchPanel> createState() => _BookSearchPanelState();
}

class _BookSearchPanelState extends State<_BookSearchPanel> {
  final TextEditingController _query = TextEditingController();
  final TextEditingController _replacement = TextEditingController();
  final Debouncer _debounce = Debouncer(const Duration(milliseconds: 250));

  List<BookSearchGroup> _groups = const [];
  bool _searching = false;

  /// 替换预览面板是否展开。
  bool _showReplace = false;

  /// 替换预览结果。
  List<ReplacePreview> _previews = const [];
  bool _previewing = false;
  bool _replacing = false;

  /// 已出结果的查询（区分「未搜索」与「无结果」）；乱序结果用它丢弃。
  String _searchedQuery = '';
  int _searchSeq = 0;

  /// 键盘 ↑/↓ 在命中列表里的游标（扁平命中序号），Enter 打开当前项。
  int _cursor = 0;

  /// 命中行 GlobalKey（游标移动后滚动定位用），新搜索时重建。
  final Map<int, GlobalKey> _hitKeys = {};

  @override
  void dispose() {
    _query.dispose();
    _replacement.dispose();
    _debounce.cancel();
    super.dispose();
  }

  /// 命中列表扁平化（按分组顺序）。
  List<BookSearchHit> get _flatHits => [for (final g in _groups) ...g.hits];

  GlobalKey _hitKey(int index) => _hitKeys.putIfAbsent(index, GlobalKey.new);

  void _onQueryChanged(String _) {
    _debounce.schedule(_runSearch);
    setState(() {}); // 计数区即时清空观感
  }

  Future<void> _runSearch() async {
    final query = _query.text.trim();
    final seq = ++_searchSeq;
    if (query.isEmpty) {
      setState(() {
        _groups = const [];
        _searchedQuery = '';
        _searching = false;
        _cursor = 0;
        _hitKeys.clear();
      });
      return;
    }
    setState(() => _searching = true);
    final scope = widget.scopeNotebookId;
    final groups = await searchBook(
      notebooks: _scopeNotebooks(),
      documentsOf: (id) => scope != null && id != scope
          ? const []
          : widget.library.documentsOf(id),
      query: query,
    );
    if (!mounted || seq != _searchSeq) return; // 已有更新的查询在跑
    setState(() {
      _groups = groups;
      _searchedQuery = query;
      _searching = false;
      _cursor = 0; // 新结果游标回到第一条
      _hitKeys.clear();
    });
  }

  /// 限定在单书工作区时只搜索当前书。
  List<Notebook> _scopeNotebooks() {
    final scope = widget.scopeNotebookId;
    if (scope == null) return widget.library.notebooks;
    return [
      for (final nb in widget.library.notebooks)
        if (nb.id == scope) nb,
    ];
  }

  void _open(BookSearchHit hit) {
    Navigator.of(context).pop();
    widget.onOpen(hit);
  }

  /// 跳到当前键盘游标（默认第一条）命中的章节：复用点击跳转回调。
  void _openSelected() {
    final hits = _flatHits;
    if (hits.isEmpty) return;
    _open(hits[_cursor.clamp(0, hits.length - 1)]);
  }

  /// ↑/↓ 移动命中游标。挂在面板 Focus 上：焦点在查询/替换输入框时事件
  /// 会沿焦点链冒泡到这里（单行输入框的上下键本就无编辑语义），
  /// 因此「焦点在输入框时也能用」。
  KeyEventResult _handleListKeys(FocusNode node, KeyEvent event) {
    if (_previews.isNotEmpty) return KeyEventResult.ignored; // 预览面板优先
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final hits = _flatHits;
    if (hits.isEmpty) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      setState(() => _cursor = (_cursor + 1).clamp(0, hits.length - 1));
      _ensureCursorVisible();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      setState(() => _cursor = (_cursor - 1).clamp(0, hits.length - 1));
      _ensureCursorVisible();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// 游标行滚动进视口（等布局完成后定位）。
  void _ensureCursorVisible() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final hits = _flatHits;
      if (hits.isEmpty) return;
      final ctx = _hitKeys[_cursor.clamp(0, hits.length - 1)]?.currentContext;
      if (ctx == null || !ctx.mounted) return;
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 100),
        curve: Curves.easeOut,
      );
    });
  }

  /// 生成替换预览。
  Future<void> _runPreview() async {
    final query = _query.text.trim();
    if (query.isEmpty) return;
    setState(() => _previewing = true);
    final scope = widget.scopeNotebookId;
    final previews = await previewReplaceInBook(
      notebooks: _scopeNotebooks(),
      documentsOf: (id) => scope != null && id != scope
          ? const []
          : widget.library.documentsOf(id),
      query: query,
      replacement: _replacement.text,
    );
    if (!mounted) return;
    setState(() {
      _previews = previews;
      _previewing = false;
    });
  }

  /// 执行全书替换。
  Future<void> _executeReplace() async {
    final query = _query.text.trim();
    if (query.isEmpty) return;
    setState(() => _replacing = true);
    final scope = widget.scopeNotebookId;
    try {
      final total = await replaceAllInBook(
        notebooks: _scopeNotebooks(),
        documentsOf: (id) => scope != null && id != scope
            ? const []
            : widget.library.documentsOf(id),
        query: query,
        replacement: _replacement.text,
        saveDocument:
            ({required documentId, required title, required content}) async {
              await widget.library.saveDocument(
                documentId: documentId,
                title: title,
                content: content,
                writtenWords: 0,
              );
            },
      );
      if (!mounted) return;
      showZzToast(
        context,
        total > 0 ? '已替换 $total 处' : '没有找到匹配项',
        error: total == 0,
      );
      Navigator.of(context).pop();
    } catch (e, stackTrace) {
      await widget.library.logger?.error(
        'book.replace.failed',
        e,
        stackTrace,
        data: {'query': _replacement.text},
      );
      if (!mounted) return;
      showZzToast(context, '替换失败，请重试', error: true);
    } finally {
      if (mounted) setState(() => _replacing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final size = zzDialogSize(
      context,
      minW: 320,
      maxW: 640,
      minH: 280,
      maxH: 520,
    );
    return SizedBox(
      width: size.width,
      height: size.height,
      // 面板级 Focus 不抢焦点，只拦截沿焦点链冒泡的 ↑/↓（见 _handleListKeys）。
      child: Focus(
        onKeyEvent: _handleListKeys,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
              child: Column(
                children: [
                  Row(
                    children: [
                      ZzIconButton(
                        icon: _showReplace
                            ? Icons.expand_less
                            : Icons.expand_more,
                        tooltip: _showReplace ? '收起替换' : '展开替换',
                        size: 15,
                        onPressed: () =>
                            setState(() => _showReplace = !_showReplace),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: ZzTextField(
                          controller: _query,
                          hint: '全书搜索：人名、地名、称呼、设定…',
                          autofocus: true,
                          compact: true,
                          onChanged: _onQueryChanged,
                          // Enter = 跳到当前游标命中（默认第一条）；预览仅由
                          // 预览按钮或替换框 Enter 触发（回车不再静默切视图）。
                          onSubmitted: (_) => _openSelected(),
                        ),
                      ),
                    ],
                  ),
                  if (_showReplace) ...[
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        const SizedBox(width: 30),
                        Expanded(
                          child: ZzTextField(
                            controller: _replacement,
                            hint: '替换为',
                            compact: true,
                            onSubmitted: (_) => _runPreview(),
                          ),
                        ),
                        const SizedBox(width: 6),
                        TextButton(
                          onPressed: _query.text.trim().isEmpty || _previewing
                              ? null
                              : _runPreview,
                          style: TextButton.styleFrom(
                            minimumSize: const Size(0, 28),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                          child: Text(
                            _previewing ? '预览中…' : '预览',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            Divider(height: 1, color: colors.outline),
            // 替换预览面板优先显示
            Expanded(
              child: _previews.isNotEmpty
                  ? _replacePreviewList(context)
                  : _results(context),
            ),
            if (_previews.isNotEmpty)
              Container(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: colors.outline)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '将替换 ${_previews.fold<int>(0, (s, p) => s + p.matchCount)} 处',
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => setState(() => _previews = const []),
                      child: const Text('取消', style: TextStyle(fontSize: 12)),
                    ),
                    const SizedBox(width: 4),
                    FilledButton(
                      onPressed: _replacing ? null : _executeReplace,
                      style: FilledButton.styleFrom(
                        backgroundColor: colors.primary,
                        foregroundColor: colors.onPrimary,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        minimumSize: Size.zero,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                      child: Text(
                        _replacing ? '替换中…' : '全部替换',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _replacePreviewList(BuildContext context) {
    final appColors = appColorsOf(context);
    final total = _previews.fold<int>(0, (s, p) => s + p.matchCount);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 2),
          child: Text(
            '替换预览 · $total 处 · ${_previews.length} 章',
            style: TextStyle(fontSize: 11.5, color: appColors.textTertiary),
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
            itemCount: _previews.length,
            itemBuilder: (context, index) =>
                _previewGroup(context, _previews[index]),
          ),
        ),
      ],
    );
  }

  Widget _previewGroup(BuildContext context, ReplacePreview preview) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 10, 8, 4),
          child: Row(
            children: [
              Icon(
                Icons.description_outlined,
                size: 13,
                color: appColors.textTertiary,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  preview.documentTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '${preview.matchCount}',
                style: TextStyle(fontSize: 11, color: appColors.textTertiary),
              ),
            ],
          ),
        ),
        for (final r in preview.replacements)
          _ReplaceTile(before: r.before, after: r.after),
      ],
    );
  }

  Widget _results(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    if (_query.text.trim().isEmpty) {
      return Center(
        child: Text(
          '输入关键词，跨全部章节查找',
          style: TextStyle(fontSize: 12.5, color: appColors.textTertiary),
        ),
      );
    }
    if (_searching && _searchedQuery != _query.text.trim()) {
      return const Center(
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (_groups.isEmpty) {
      return Center(
        child: Text(
          '全书没有找到「${_searchedQuery.length > 20 ? '${_searchedQuery.substring(0, 20)}…' : _searchedQuery}」',
          style: TextStyle(fontSize: 12.5, color: colors.onSurfaceVariant),
        ),
      );
    }
    final shown = _groups.fold<int>(0, (sum, g) => sum + g.hits.length);
    final total = _groups.fold<int>(0, (sum, g) => sum + g.totalMatches);
    // 各分组的扁平命中起始序号（键盘游标用）。
    final baseIndexes = <int>[];
    var running = 0;
    for (final g in _groups) {
      baseIndexes.add(running);
      running += g.hits.length;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 2),
          child: Text(
            total > shown
                ? '$total 处匹配 · ${_groups.length} 章（仅显示前 $shown 处）'
                : '$total 处匹配 · ${_groups.length} 章',
            style: TextStyle(fontSize: 11.5, color: appColors.textTertiary),
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
            itemCount: _groups.length,
            itemBuilder: (context, index) =>
                _group(context, _groups[index], baseIndexes[index]),
          ),
        ),
      ],
    );
  }

  Widget _group(BuildContext context, BookSearchGroup group, int baseIndex) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 10, 8, 4),
          child: Row(
            children: [
              Icon(
                Icons.description_outlined,
                size: 13,
                color: appColors.textTertiary,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  '${group.notebookName} / ${group.documentTitle}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '${group.totalMatches}',
                style: TextStyle(fontSize: 11, color: appColors.textTertiary),
              ),
            ],
          ),
        ),
        for (final (i, hit) in group.hits.indexed)
          _HitTile(
            key: _hitKey(baseIndex + i),
            hit: hit,
            highlighted: baseIndex + i == _cursor,
            onTap: () => _open(hit),
          ),
      ],
    );
  }
}

/// 替换预览行：删除线原文本 → 替换后文本。
class _ReplaceTile extends StatelessWidget {
  const _ReplaceTile({required this.before, required this.after});

  final String before;
  final String after;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      margin: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            before,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.5,
              color: colors.onSurfaceVariant,
              decoration: TextDecoration.lineThrough,
              decorationColor: colors.error,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            after,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.5,
              color: colors.primary,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

/// 命中行：hover/pressed 两态经 [ZzPressable]；[highlighted] 为键盘 ↑/↓
/// 游标所在行（与 hover 同级底色提示当前位置）。
class _HitTile extends StatelessWidget {
  const _HitTile({
    super.key,
    required this.hit,
    required this.onTap,
    this.highlighted = false,
  });

  final BookSearchHit hit;
  final VoidCallback onTap;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    return ZzPressable(
      onTap: onTap,
      builder: (context, hover, pressed) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        margin: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          color: pressed
              ? appColors.rowSelected
              : hover || highlighted
              ? appColors.surfaceHover
              : Colors.transparent,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text.rich(
          TextSpan(
            children: [
              TextSpan(text: hit.preview.substring(0, hit.previewMatchStart)),
              TextSpan(
                text: hit.preview.substring(
                  hit.previewMatchStart,
                  hit.previewMatchEnd,
                ),
                style: TextStyle(
                  color: colors.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              TextSpan(text: hit.preview.substring(hit.previewMatchEnd)),
            ],
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12.5,
            height: 1.5,
            color: colors.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
