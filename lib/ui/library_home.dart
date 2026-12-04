/// 笔记本管理层（应用入口）：网格/列表展示全部笔记本，点书进入单书工作区。
///
/// 设计依据：需求「笔记本管理单独提出来作为一个层面」——卡片不显示封面，
/// 显示书名 + 章节数 + 总字数；右上角 grid/list 视图切换；全局设置入口在此。
/// 进入工作区由 app 层门控驱动（currentNotebook != null → Shell），本页点书
/// 只调 [LibraryController.openNotebook]，不直接导航。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../app.dart' show appColorsOf;
import '../core/app_logger.dart';
import '../core/backup/backup.dart';
import '../core/crash_journal.dart';
import '../core/models.dart';
import '../core/update.dart';
import '../state/library_controller.dart';
import '../state/mcp_controller.dart';
import '../state/settings_controller.dart';
import 'book_flight.dart';
import 'motion.dart';
import 'settings_view.dart';
import 'typography.dart';
import 'zz.dart';

/// 笔记本管理页。
class LibraryHome extends StatelessWidget {
  const LibraryHome({
    super.key,
    required this.library,
    required this.settings,
    this.journal,
    this.logger,
    this.backup,
    this.updateChecker,
    this.mcp,
  });

  final LibraryController library;
  final SettingsController settings;

  /// 全局设置（SettingsView）所需依赖。
  final CrashJournal? journal;
  final AppLogger? logger;
  final BackupManager? backup;
  final UpdateChecker? updateChecker;

  /// 本地 MCP 服务控制器（null = 未接线，如测试）。
  final McpController? mcp;

  void _openNotebook(String notebookId) {
    library.openNotebook(notebookId);
  }

  void _openSettings(BuildContext context) {
    unawaited(
      showGlobalSettings(
        context,
        settings: settings,
        library: library,
        backup: backup,
        logger: logger,
        updateChecker: updateChecker,
        mcp: mcp,
      ),
    );
  }

  Future<void> _createNotebook(BuildContext context) async {
    final name = await _promptName(context, '新建笔记本', '新笔记本');
    if (name == null || name.trim().isEmpty) return;
    await library.createNotebook(name.trim());
  }

  Future<void> _renameNotebook(BuildContext context, Notebook nb) async {
    final name = await _promptName(context, '重命名笔记本', nb.name);
    if (name == null || name.trim().isEmpty) return;
    await library.renameNotebook(nb.id, name.trim());
  }

  Future<String?> _promptName(
    BuildContext context,
    String title,
    String initial,
  ) async {
    final ok = await showDialog<String>(
      context: context,
      builder: (ctx) => _NameDialog(title: title, initial: initial),
    );
    return ok;
  }

  Future<void> _deleteNotebook(BuildContext context, Notebook nb) async {
    final confirmed = await zzConfirm(
      context,
      title: '删除笔记本「${nb.name}」？',
      message: '将删除该笔记本及其全部章节，此操作不可恢复。',
      confirmLabel: '删除',
      danger: true,
    );
    if (confirmed) await library.deleteNotebook(nb.id);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      // 角标随更新状态联动（启动自动检查发现新版 → 设置图标亮角标）。
      listenable: Listenable.merge([
        library,
        if (updateChecker != null) updateChecker!.status,
      ]),
      builder: (context, _) => _Home(
        library: library,
        settings: settings,
        onOpenNotebook: _openNotebook,
        onNewNotebook: () => _createNotebook(context),
        onRename: (nb) => _renameNotebook(context, nb),
        onDelete: (nb) => _deleteNotebook(context, nb),
        onOpenSettings: () => _openSettings(context),
        showUpdateBadge: updateChecker?.hasPendingUpdate ?? false,
      ),
    );
  }
}

enum _HomeView { grid, list }

class _Home extends StatefulWidget {
  const _Home({
    required this.library,
    required this.settings,
    required this.onOpenNotebook,
    required this.onNewNotebook,
    required this.onRename,
    required this.onDelete,
    required this.onOpenSettings,
    required this.showUpdateBadge,
  });

  final LibraryController library;
  final SettingsController settings;
  final ValueChanged<String> onOpenNotebook;
  final VoidCallback onNewNotebook;
  final ValueChanged<Notebook> onRename;
  final ValueChanged<Notebook> onDelete;
  final VoidCallback onOpenSettings;

  /// 有待处理的新版本 → 设置图标右上亮 accent 角标（自动检查结果可见化）。
  final bool showUpdateBadge;

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  /// 初始值来自持久化设置（library.homeView），切换时回写（视图切换持久化）。
  late _HomeView _view = widget.settings.homeView == 'list'
      ? _HomeView.list
      : _HomeView.grid;

  void _setView(_HomeView v) {
    if (_view == v) return;
    setState(() => _view = v);
    widget.settings.setHomeView(v == _HomeView.list ? 'list' : 'grid');
  }

  int _totalWords() {
    var total = 0;
    for (final nb in widget.library.notebooks) {
      total += widget.library.wordsOf(nb.id);
    }
    return total;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    final notebooks = widget.library.notebooks;
    final loading = widget.library.loading;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 顶栏：安静的页面标题 + 分页统计 + 视图切换/新建/设置。
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 14, 16, 12),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 980),
                  child: Row(
                    children: [
                      Expanded(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            Text(
                              '笔记本',
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w600,
                                color: colors.onSurface,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Text(
                              '${notebooks.length} 本 · ${_fmtWords(_totalWords())} 字',
                              style: TextStyle(
                                fontSize: 12,
                                color: appColors.textTertiary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      _ViewToggle(
                        view: _view,
                        onChanged: _setView,
                      ),
                      const SizedBox(width: 4),
                      ZzIconButton(
                        tooltip: '新建笔记本',
                        icon: Icons.add,
                        onPressed: widget.onNewNotebook,
                      ),
                      ZzIconButton(
                        tooltip: '设置',
                        icon: Icons.settings_outlined,
                        onPressed: widget.onOpenSettings,
                        badge: widget.showUpdateBadge,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: loading
                  ? const Center(child: CircularProgressIndicator())
                  : notebooks.isEmpty
                  ? _EmptyHome(
                      onCreate: widget.onNewNotebook,
                    )
                  : _view == _HomeView.grid
                  ? _GridHome(
                      notebooks: notebooks,
                      library: widget.library,
                      onOpen: widget.onOpenNotebook,
                      onRename: widget.onRename,
                      onDelete: widget.onDelete,
                    )
                  : _ListHome(
                      notebooks: notebooks,
                      library: widget.library,
                      onOpen: widget.onOpenNotebook,
                      onRename: widget.onRename,
                      onDelete: widget.onDelete,
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 右上角视图切换（grid / list）：单图标，点击切换并带过渡动画；
/// 当前视图网格 → 图标 grid_view（点击去列表），反之亦然。tooltip 提示目标视图。
class _ViewToggle extends StatelessWidget {
  const _ViewToggle({required this.view, required this.onChanged});

  final _HomeView view;
  final ValueChanged<_HomeView> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final gridActive = view == _HomeView.grid;
    return Tooltip(
      message: gridActive ? '列表视图' : '网格视图',
      child: InkWell(
        mouseCursor: SystemMouseCursors.click,
        onTap: () => onChanged(gridActive ? _HomeView.list : _HomeView.grid),
        borderRadius: BorderRadius.circular(4),
        child: Container(
          width: 36,
          height: 30,
          decoration: BoxDecoration(
            border: Border.all(color: colors.outline),
            borderRadius: BorderRadius.circular(4),
          ),
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            switchInCurve: Curves.easeOut,
            switchOutCurve: Curves.easeIn,
            transitionBuilder: (child, animation) => ScaleTransition(
              scale: animation,
              child: FadeTransition(opacity: animation, child: child),
            ),
            child: Icon(
              gridActive ? Icons.grid_view : Icons.view_list,
              key: ValueKey(gridActive),
              size: 16,
              color: colors.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

/// 卡片网格：书名 + 章节数/总字数，无封面。
class _GridHome extends StatelessWidget {
  const _GridHome({
    required this.notebooks,
    required this.library,
    required this.onOpen,
    required this.onRename,
    required this.onDelete,
  });

  final List<Notebook> notebooks;
  final LibraryController library;
  final ValueChanged<String> onOpen;
  final ValueChanged<Notebook> onRename;
  final ValueChanged<Notebook> onDelete;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 980),
        child: GridView.builder(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 40),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 240,
            mainAxisSpacing: 20,
            crossAxisSpacing: 20,
            childAspectRatio: 0.78,
          ),
          itemCount: notebooks.length,
          itemBuilder: (context, index) {
            final nb = notebooks[index];
            final docs = library.documentsOf(nb.id);
            return _NotebookCard(
              notebook: nb,
              documentCount: docs.length,
              words: library.wordsOf(nb.id),
              latestTitle: docs.isEmpty
                  ? null
                  : docs
                        .reduce(
                          (a, b) => a.updatedAt >= b.updatedAt ? a : b,
                        )
                        .title,
              onTap: () => onOpen(nb.id),
              onRename: () => onRename(nb),
              onDelete: () => onDelete(nb),
            );
          },
        ),
      ),
    );
  }
}

/// 列表行：书名 + 章节数/总字数。
class _ListHome extends StatelessWidget {
  const _ListHome({
    required this.notebooks,
    required this.library,
    required this.onOpen,
    required this.onRename,
    required this.onDelete,
  });

  final List<Notebook> notebooks;
  final LibraryController library;
  final ValueChanged<String> onOpen;
  final ValueChanged<Notebook> onRename;
  final ValueChanged<Notebook> onDelete;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 980),
        child: ListView.separated(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
          itemCount: notebooks.length,
          separatorBuilder: (_, _) => const Divider(height: 1),
          itemBuilder: (context, index) {
            final nb = notebooks[index];
            return _NotebookRow(
              notebook: nb,
              documentCount: library.documentsOf(nb.id).length,
              words: library.wordsOf(nb.id),
              onTap: () => onOpen(nb.id),
              onRename: () => onRename(nb),
              onDelete: () => onDelete(nb),
            );
          },
        ),
      ),
    );
  }
}

/// 新建/重命名笔记本的命名对话框（Notion 弹层：6px 圆角、14 semibold 标题、
/// 右对齐文字按钮；自身持有 controller，随退场动画安全销毁）。
class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.title, required this.initial});

  final String title;
  final String initial;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initial);
  final FocusNode _focus = FocusNode();

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(24),
      child: Container(
        width: 320,
        decoration: BoxDecoration(
          color: appColorsOf(context).surfaceRaised,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: colors.outline),
          boxShadow: const [
            BoxShadow(
              color: Color(0x1A000000),
              blurRadius: 12,
              offset: Offset(0, 4),
            ),
          ],
        ),
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.title,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 14),
            ZzTextField(
              controller: _controller,
              focusNode: _focus,
              hint: '笔记本名称',
              autofocus: true,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => Navigator.of(context).pop(_controller.text),
            ),
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerRight,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ZzButton.link(
                    label: '取消',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 4),
                  ZzButton.primary(
                    label: '确定',
                    onPressed: () => Navigator.of(context).pop(_controller.text),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 网格卡片：书脊封面 + 衬线书名 + 章节/字数。
class _NotebookCard extends StatefulWidget {
  const _NotebookCard({
    required this.notebook,
    required this.documentCount,
    required this.words,
    required this.latestTitle,
    required this.onTap,
    required this.onRename,
    required this.onDelete,
  });

  final Notebook notebook;
  final int documentCount;
  final int words;
  final String? latestTitle;
  final VoidCallback onTap;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  @override
  State<_NotebookCard> createState() => _NotebookCardState();
}

class _NotebookCardState extends State<_NotebookCard> {
  final GlobalKey _titleKey = GlobalKey();

  void _open() {
    zzOpenNotebookWithFlight(
      context: context,
      titleKey: _titleKey,
      title: widget.notebook.name,
      onOpen: widget.onTap,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    return _HoverCard(
      onTap: _open,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 一页素封面：只有书名和底部计数，靠版式而不是色块/阴影。
          Text(
            widget.notebook.name,
            key: _titleKey,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: zzSerifText(
              18,
              weight: FontWeight.w600,
              height: 1.45,
              color: colors.onSurface,
            ),
          ),
          if (widget.latestTitle != null) ...[
            const SizedBox(height: 8),
            Text(
              '最近 · ${widget.latestTitle}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                color: appColors.textTertiary,
              ),
            ),
          ],
          const Spacer(),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Text(
                  '${widget.documentCount} 章 · ${_fmtWords(widget.words)} 字',
                  style: TextStyle(
                    fontSize: 10.5,
                    letterSpacing: 0.3,
                    color: appColors.textTertiary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              _CardMenu(
                onRename: widget.onRename,
                onDelete: widget.onDelete,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 列表行：小书脊 + 衬线书名 + 章节/字数。
class _NotebookRow extends StatefulWidget {
  const _NotebookRow({
    required this.notebook,
    required this.documentCount,
    required this.words,
    required this.onTap,
    required this.onRename,
    required this.onDelete,
  });

  final Notebook notebook;
  final int documentCount;
  final int words;
  final VoidCallback onTap;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  @override
  State<_NotebookRow> createState() => _NotebookRowState();
}

class _NotebookRowState extends State<_NotebookRow> {
  final GlobalKey _titleKey = GlobalKey();

  void _open() {
    zzOpenNotebookWithFlight(
      context: context,
      titleKey: _titleKey,
      title: widget.notebook.name,
      startFontSize: 15.5,
      onOpen: widget.onTap,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    return _HoverRow(
      onTap: _open,
      child: Row(
        children: [
          Expanded(
            child: Text(
              widget.notebook.name,
              key: _titleKey,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: zzSerifText(
                15.5,
                weight: FontWeight.w500,
                height: 1.3,
                color: colors.onSurface,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Text(
            '${widget.documentCount} 章 · ${_fmtWords(widget.words)} 字',
            style: TextStyle(
              fontSize: 11,
              letterSpacing: 0.3,
              color: appColors.textTertiary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: 2),
          _CardMenu(
            onRename: widget.onRename,
            onDelete: widget.onDelete,
          ),
        ],
      ),
    );
  }
}

class _CardMenu extends StatelessWidget {
  const _CardMenu({required this.onRename, required this.onDelete});

  final VoidCallback onRename;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return PopupMenuButton<String>(
      tooltip: '更多',
      icon: Icon(Icons.more_horiz, size: 16, color: colors.onSurfaceVariant),
      padding: EdgeInsets.zero,
      splashRadius: 12,
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'rename', child: Text('重命名')),
        const PopupMenuItem(value: 'delete', child: Text('删除')),
      ],
      onSelected: (v) => v == 'rename' ? onRename() : onDelete(),
    );
  }
}

/// 卡片容器：hover 阴影 + 边框，点击反馈。
class _HoverCard extends StatefulWidget {
  const _HoverCard({required this.onTap, required this.child});

  final VoidCallback onTap;
  final Widget child;

  @override
  State<_HoverCard> createState() => _HoverCardState();
}

class _HoverCardState extends State<_HoverCard> {
  bool _hover = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        // 平面纸张，不做位移/缩放/阴影：卡片在指针下移动会让「底边 2px
        // 内」的悬停反复 enter/exit 抖动；层级交给底色和描边深浅。
        child: AnimatedContainer(
          duration: ZzMotion.fast,
          curve: ZzMotion.curve,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: _pressed
                ? appColors.rowSelected
                : _hover
                ? appColors.surfaceHover
                : appColors.page,
            borderRadius: BorderRadius.circular(4),
            border: Border.all(
              color: _hover
                  ? colors.onSurfaceVariant.withValues(alpha: 0.45)
                  : colors.outline,
            ),
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

/// 列表行容器。
class _HoverRow extends StatefulWidget {
  const _HoverRow({required this.onTap, required this.child});

  final VoidCallback onTap;
  final Widget child;

  @override
  State<_HoverRow> createState() => _HoverRowState();
}

class _HoverRowState extends State<_HoverRow> {
  bool _hover = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final appColors = appColorsOf(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: ZzMotion.fast,
          curve: ZzMotion.curve,
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          decoration: BoxDecoration(
            color: _pressed
                ? appColors.rowSelected
                : _hover
                ? appColors.surfaceHover
                : Colors.transparent,
            borderRadius: BorderRadius.circular(4),
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

class _EmptyHome extends StatelessWidget {
  const _EmptyHome({required this.onCreate});

  final VoidCallback onCreate;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.menu_book_outlined,
              size: 40, color: appColors.textTertiary),
          const SizedBox(height: 10),
          Text(
            '还没有笔记本',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w500,
              color: colors.onSurface,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '新建一本开始写作',
            style: TextStyle(fontSize: 13, color: appColors.textTertiary),
          ),
          const SizedBox(height: 16),
          ZzButton.primary(label: '新建笔记本', onPressed: onCreate),
        ],
      ),
    );
  }
}


/// 字数格式化：≥10000 → 1.2万。
String _fmtWords(int words) {
  if (words >= 10000) {
    final w = words / 10000;
    return '${w.toStringAsFixed(w >= 100 ? 0 : 1)}万';
  }
  return '$words';
}
