/// 主界面壳：侧边栏区域 + 编辑器区，宽度自适应切换形态。
///
/// 设计依据：docs/app/ui-shell.md（Region Layout / Interactions：
/// Ctrl/Cmd+B 切换侧边栏、删除确认条在编辑器区顶部）、
/// docs/app/ui-editor.md（FocusMode：沉浸隐藏侧边栏与状态栏；Esc 收起工具栏）、
/// design.md（Notion token、侧边栏和组件样式）。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app.dart' show appColorsOf;
import '../core/backup/backup.dart';
import '../core/app_logger.dart';
import '../core/book_search.dart';
import '../core/crash_journal.dart';
import '../core/models.dart' show VolumeMode;
import '../core/snapshot_history.dart';
import '../core/update.dart';
import '../state/library_controller.dart';
import '../state/mcp_controller.dart';
import '../state/settings_controller.dart';
import '../util/ime_state.dart';
import '../util/platform.dart';
import 'book_search_dialog.dart';
import 'book_settings.dart';
import 'command_palette.dart';
import 'editor.dart';
import 'glass.dart';
import 'motion.dart';
import 'settings_view.dart';
import 'sidebar.dart';
import 'word_distribution_dialog.dart';

const double _desktopSidebarWidth = 260;
const double _androidDrawerWidth = 340;
const double _desktopBreakpoint = 800;

class Shell extends StatefulWidget {
  const Shell({
    super.key,
    required this.library,
    required this.settings,
    this.journal,
    this.logger,
    this.backup,
    this.updateChecker,
    this.snapshots,
    this.mcp,
  });

  final LibraryController library;
  final SettingsController settings;

  /// 崩溃日志（null = 未接线，如测试）。
  final CrashJournal? journal;

  /// 本地诊断日志（null = 未接线，如测试）。
  final AppLogger? logger;

  /// 同步引擎（null = 未接线，如测试）。
  final BackupManager? backup;

  /// 更新检查（null = 未接线，如测试）。
  final UpdateChecker? updateChecker;

  /// 单文档版本历史（null = 未接线，如测试）。
  final SnapshotHistory? snapshots;

  /// 本地 MCP 服务控制器（null = 未接线，如测试）。
  final McpController? mcp;

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  bool _sidebarVisible = true;
  bool _focusMode = false;

  /// Android Drawer 的 Scaffold（顶栏按钮打开 Drawer 用）。
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  /// 通知编辑器收起上下文工具栏（Esc 全局处理，与焦点无关）。
  final ValueNotifier<int> _toolbarDismissTick = ValueNotifier(0);

  /// 通知编辑器立即保存（Ctrl/Cmd+S 全局处理：Windows 下 flutter_quill
  /// 内置 Ctrl+S=codeBlock 会遮蔽编辑器层快捷键，全局 handler 先于其分发）。
  final ValueNotifier<int> _saveTick = ValueNotifier(0);
  final ValueNotifier<int> _findTick = ValueNotifier(0);

  /// 全书搜索命中 → 编辑器定位请求（editor 消费后清空）。
  final ValueNotifier<EditorJumpRequest?> _jumpRequest = ValueNotifier(null);
  bool _bookSearchOpen = false;
  bool _paletteOpen = false;
  WidgetsBindingObserver? _lifecycleObserver;

  @override
  void initState() {
    super.initState();
    // 全局快捷键走 HardwareKeyboard：不依赖焦点子树，测试与真实环境一致。
    HardwareKeyboard.instance.addHandler(_onGlobalKey);
    // App 退到后台立即保存（自动保存优先，防丢）。
    _lifecycleObserver = _SaveOnPauseObserver(widget.library);
    WidgetsBinding.instance.addObserver(_lifecycleObserver!);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onGlobalKey);
    _toolbarDismissTick.dispose();
    _saveTick.dispose();
    _findTick.dispose();
    _jumpRequest.dispose();
    if (_lifecycleObserver != null) {
      WidgetsBinding.instance.removeObserver(_lifecycleObserver!);
    }
    super.dispose();
  }

  bool _onGlobalKey(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    // IME 组合阶段（拼音未确认）不处理任何快捷键，避免误触保存/查找/侧栏。
    if (isImeComposing) return false;
    final key = event.logicalKey;
    final kb = HardwareKeyboard.instance;
    final mod = kb.isControlPressed || kb.isMetaPressed;
    if (key == LogicalKeyboardKey.keyS && mod) {
      // 焦点在普通输入框（侧边栏重命名、设置表单等）时让位给输入框，
      // 不触发全局保存（自动保存防抖仍兜底）。Quill 编辑器不是 TextField
      // 子树，不受此判定影响。
      if (_plainTextFieldFocused()) return false;
      _saveTick.value++; // 立即保存（UI 自动保存防抖照常）
      return true;
    }
    if (key == LogicalKeyboardKey.keyB && mod) {
      setState(() => _sidebarVisible = !_sidebarVisible);
      return true;
    }
    if (key == LogicalKeyboardKey.keyF && mod && kb.isShiftPressed) {
      setState(() => _focusMode = !_focusMode);
      return true;
    }
    if (key == LogicalKeyboardKey.keyF && mod) {
      // 必须在此层拦截：焦点在 Quill 编辑器内时，flutter_quill 内置的
      // Ctrl/Cmd+F 会抢先弹出其自带搜索对话框（未接本地化 → 空白遮罩）。
      _findTick.value++;
      return true;
    }
    if (key == LogicalKeyboardKey.keyP && mod) {
      // 沉浸模式保持无打扰：吞掉但不弹（Cmd+P 无系统默认行为）。
      if (!_focusMode) _openBookSearch();
      return true;
    }
    if (key == LogicalKeyboardKey.keyK && mod) {
      if (!_focusMode) unawaited(_openCommandPalette());
      return true;
    }
    if (key == LogicalKeyboardKey.escape) {
      if (_focusMode) {
        setState(() => _focusMode = false);
        return true;
      }
      // 非沉浸：收起工具栏；不消费事件，让框架继续（对话框 Esc 关闭等）。
      _toolbarDismissTick.value++;
      return false;
    }
    return false;
  }

  /// 焦点是否在普通文本输入框（TextField 子树，如侧边栏重命名、设置表单）内。
  ///
  /// 这类场景全局快捷键应让位给输入框自身；Quill 编辑器用自绘 RawEditor，
  /// 不在 TextField 子树中，因此焦点在编辑器内时返回 false（快捷键照常生效）。
  bool _plainTextFieldFocused() {
    final focus = FocusManager.instance.primaryFocus;
    return focus?.context?.findAncestorWidgetOfExactType<TextField>() != null;
  }

  /// 全书搜索：命中点击 → 下发跳转请求，必要时切换文档。
  ///
  /// 切换文档会因 EditorView 的 key 换新编辑器实例，请求须在切换前就位，
  /// 由新实例 initState 消费；同文档跳转则由现编辑器的 listener 消费。
  /// 单书工作区只搜索当前书（scopeNotebookId）。
  Future<void> _openBookSearch() async {
    if (_bookSearchOpen) return;
    _bookSearchOpen = true;
    try {
      await showBookSearchDialog(
        context,
        library: widget.library,
        scopeNotebookId: widget.library.currentNotebook?.id,
        onOpen: (BookSearchHit hit) async {
          _jumpRequest.value = EditorJumpRequest(
            documentId: hit.documentId,
            offset: hit.offset,
            length: hit.length,
          );
          if (widget.library.currentDocument?.id != hit.documentId) {
            await widget.library.switchDocument(hit.documentId);
          }
        },
      );
    } finally {
      _bookSearchOpen = false;
    }
  }

  /// 命令面板：按当前上下文列出可用操作（Cmd/Ctrl+K）。
  Future<void> _openCommandPalette() async {
    if (_paletteOpen) return;
    _paletteOpen = true;
    try {
      final nb = widget.library.currentNotebook;
      final mod = isMacOS ? '⌘' : 'Ctrl+';
      await showCommandPalette(context, [
        if (nb != null)
          ZzCommand(
            id: 'new-chapter',
            label: '新建章节',
            icon: Icons.add,
            keywords: const ['chapter', 'xinjian', 'zhangjie'],
            onSelect: () => unawaited(_createChapter()),
          ),
        ZzCommand(
          id: 'book-search',
          label: '搜索全书',
          icon: Icons.search,
          hint: '${mod}P',
          keywords: const ['search', 'sousuo'],
          onSelect: () => unawaited(_openBookSearch()),
        ),
        ZzCommand(
          id: 'word-dist',
          label: '章节字数分布',
          icon: Icons.bar_chart,
          keywords: const ['pace', '节奏', 'dist'],
          onSelect: () => unawaited(_openWordDist()),
        ),
        if (nb != null)
          ZzCommand(
            id: 'book-settings',
            label: '写作设置',
            icon: Icons.tune,
            keywords: const ['goal', '目标', 'daily'],
            onSelect: _openBookSettings,
          ),
        ZzCommand(
          id: 'global-settings',
          label: '全局设置',
          icon: Icons.settings_outlined,
          keywords: const ['theme', 'accent', '外观', '强调色'],
          onSelect: () => _openSettings(),
        ),
        if (isDesktopPlatform)
          ZzCommand(
            id: 'toggle-sidebar',
            label: _sidebarVisible ? '隐藏侧边栏' : '显示侧边栏',
            icon: Icons.view_sidebar_outlined,
            hint: '${mod}B',
            keywords: const ['sidebar', '侧栏'],
            onSelect: () => setState(() => _sidebarVisible = !_sidebarVisible),
          ),
        ZzCommand(
          id: 'focus-mode',
          label: _focusMode ? '退出沉浸模式' : '进入沉浸模式',
          icon: Icons.fullscreen,
          hint: '$mod⇧F',
          keywords: const ['focus', 'immersive', '全屏'],
          onSelect: () => setState(() => _focusMode = !_focusMode),
        ),
        ZzCommand(
          id: 'back',
          label: '回到书架',
          icon: Icons.arrow_back,
          keywords: const ['back', 'library', '书架'],
          onSelect: () => unawaited(_goBack()),
        ),
        // 章节跳转：标题直接参与检索，命令面板兼职「快速切章」。
        if (nb != null)
          for (final doc in widget.library.documentsOf(nb.id))
            ZzCommand(
              id: 'doc-${doc.id}',
              label: doc.title,
              icon: Icons.article_outlined,
              section: '章节',
              keywords: const ['chapter', 'zhangjie', '章节'],
              onSelect: () => unawaited(widget.library.switchDocument(doc.id)),
            ),
      ]);
    } finally {
      _paletteOpen = false;
    }
  }

  /// 命令面板「新建章节」：与侧边栏 + 新建同规则（自动编号、手动分卷归卷），
  /// 区别是创建后直接进入新章节。
  Future<void> _createChapter() async {
    final nb = widget.library.currentNotebook;
    if (nb == null) return;
    final title = suggestedChapterTitle(widget.library.documentsOf(nb.id));
    final cfg = widget.settings.volumeForNotebook(nb.id);
    String? volumeId;
    if (cfg.enabled &&
        widget.settings.volumeViewGrouped &&
        cfg.mode == VolumeMode.manual) {
      final cur = widget.library.currentDocument;
      final volumes = widget.library.volumesOf(nb.id);
      if (cur != null &&
          cur.notebookId == nb.id &&
          cur.volumeId != null &&
          volumes.any((v) => v.id == cur.volumeId)) {
        volumeId = cur.volumeId;
      } else if (volumes.isNotEmpty) {
        volumeId = volumes.last.id;
      } else {
        volumeId = (await widget.library.createVolume(nb.id, name: '第一卷')).id;
      }
    }
    final doc = await widget.library.createDocument(
      nb.id,
      title: title,
      volumeId: volumeId,
    );
    await widget.library.switchDocument(doc.id);
  }

  void _openBookSettings() {
    final nb = widget.library.currentNotebook;
    if (nb == null) return;
    showDialog<void>(
      context: context,
      builder: (_) => BookSettingsDialog(
        notebook: nb,
        library: widget.library,
        settings: widget.settings,
      ),
    );
  }

  /// 章节字数分布（节奏图）：点击某章跳转。
  Future<void> _openWordDist() async {
    await showWordDistributionDialog(
      context,
      library: widget.library,
      onOpen: (documentId) async {
        if (widget.library.currentDocument?.id != documentId) {
          await widget.library.switchDocument(documentId);
        }
      },
    );
  }

  /// 返回笔记本管理页：先落盘当前缓冲，再关闭当前书；门控据此切回 LibraryHome。
  Future<void> _goBack() async {
    await widget.library.closeNotebook();
  }

  /// Android 系统返回键（PopScope 拦截后回调；路由无法 pop，didPop 恒为 false）。
  ///
  /// 优先级：沉浸模式 → 交给 FocusView 自己的 PopScope 退出沉浸（这里不重复动作）；
  /// Drawer 开着 → 先关 Drawer；否则 → 关当前笔记本回书架（手机习惯，
  /// 不直接退 App）。桌面分支不挂 PopScope，Esc/按钮行为不变。
  void _onAndroidBack(bool didPop, Object? result) {
    if (didPop) return;
    if (_focusMode) return; // FocusView 的 PopScope 处理退出沉浸
    final scaffold = _scaffoldKey.currentState;
    if (scaffold != null && scaffold.isDrawerOpen) {
      scaffold.closeDrawer();
      return;
    }
    unawaited(_goBack());
  }

  /// 全局设置的打开出口：笔记本管理页顶栏（侧边栏不再常驻设置入口）。
  /// 状态栏「今日进度」点击（focusDailyGoal）→ 打开「写作设置」（写作目标已迁入）；
  /// 状态栏备份指示点击（focusBackup）→ 直达设置页备份区。
  void _openSettings({bool focusDailyGoal = false, bool focusBackup = false}) {
    if (focusDailyGoal) {
      final nb = widget.library.currentNotebook;
      if (nb != null) {
        showDialog<void>(
          context: context,
          builder: (_) => BookSettingsDialog(
            notebook: nb,
            library: widget.library,
            settings: widget.settings,
            autoFocusGoal: true,
          ),
        );
      }
      return;
    }
    unawaited(
      showGlobalSettings(
        context,
        settings: widget.settings,
        library: widget.library,
        backup: widget.backup,
        logger: widget.logger,
        updateChecker: widget.updateChecker,
        mcp: widget.mcp,
        autoFocusBackup: focusBackup,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.library, widget.settings]),
      builder: (context, _) {
        return LayoutBuilder(
          builder: (context, constraints) {
            final desktop = constraints.maxWidth >= _desktopBreakpoint;
            final editor = EditorView(
              key: ValueKey(
                widget.library.currentDocument?.id ?? 'no-document',
              ),
              library: widget.library,
              settings: widget.settings,
              focusMode: _focusMode,
              onToggleFocusMode: () => setState(() => _focusMode = !_focusMode),
              onOpenSettings: _openSettings,
              backup: widget.backup,
              toolbarDismissTick: _toolbarDismissTick,
              saveTick: _saveTick,
              findTick: _findTick,
              journal: widget.journal,
              logger: widget.logger,
              snapshots: widget.snapshots,
              jumpRequest: _jumpRequest,
              // 顶栏侧边栏按钮：桌面切换显隐（active 态跟随），Android 打开 Drawer。
              sidebarVisible: desktop ? _sidebarVisible : false,
              onToggleSidebar: desktop
                  ? () => setState(() => _sidebarVisible = !_sidebarVisible)
                  : () => _scaffoldKey.currentState?.openDrawer(),
            );
            final sidebar = Sidebar(
              library: widget.library,
              settings: widget.settings,
              onBack: _goBack,
              onOpenBookSearch: _openBookSearch,
              onOpenWordDist: _openWordDist,
            );
            if (desktop) {
              // 桌面形态无 Scaffold，需显式 Material 祖先；Notion 风格为固定
              // 低对比侧栏 + 干净纸张编辑区，不使用渐变/毛玻璃。
              final appColors = appColorsOf(context);
              return Material(
                color: Theme.of(context).scaffoldBackgroundColor,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 显隐用宽度过渡（不硬切）；收起后整体移出树，避免隐藏内容
                    // 仍被焦点/读屏/测试命中。
                    AnimatedSize(
                      duration: ZzMotion.slow,
                      curve: ZzMotion.curve,
                      alignment: Alignment.centerLeft,
                      clipBehavior: Clip.hardEdge,
                      child: _sidebarVisible && !_focusMode
                          ? SizedBox(
                              width: _desktopSidebarWidth,
                              child: GlassSurface(
                                color: appColors.sidebar,
                                border: Border(
                                  right: BorderSide(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.outline,
                                  ),
                                ),
                                child: sidebar,
                              ),
                            )
                          : const SizedBox(width: 0),
                    ),
                    Expanded(child: editor),
                  ],
                ),
              );
            }
            // Android 形态：Drawer 左滑入（含遮罩），编辑器全宽。
            // PopScope 只挂移动端：返回键关 Drawer / 退沉浸 / 回书架，不退出 App。
            return PopScope(
              canPop: false,
              onPopInvokedWithResult: _onAndroidBack,
              child: Scaffold(
                key: _scaffoldKey,
                drawer: _focusMode
                    ? null
                    : Drawer(width: _androidDrawerWidth, child: sidebar),
                // SafeArea：内容避开系统状态栏与手势导航条（edge-to-edge 下
                // 顶栏会被状态栏盖住点不到、底部会被导航条遮住）。
                body: SafeArea(child: editor),
              ),
            );
          },
        );
      },
    );
  }
}

/// App 退到后台立即保存当前缓冲。
class _SaveOnPauseObserver with WidgetsBindingObserver {
  _SaveOnPauseObserver(this.library);

  final LibraryController library;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      library.beforeSwitchSave?.call();
    }
  }
}
