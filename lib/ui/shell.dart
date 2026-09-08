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
import '../core/snapshot_history.dart';
import '../core/update.dart';
import '../state/library_controller.dart';
import '../state/mcp_controller.dart';
import '../state/settings_controller.dart';
import '../util/ime_state.dart';
import '../util/platform.dart';
import 'book_search_dialog.dart';
import 'book_settings.dart';
import 'editor.dart';
import 'glass.dart';
import 'settings_view.dart';
import 'sidebar.dart';
import 'word_distribution_dialog.dart';

/// macOS 标题栏融合（titlebarAppearsTransparent）：侧栏顶部为交通灯
/// 预留的安全区高度，仅 macOS 桌面且侧栏可见时生效。
const double _macOsTitlebarInset = 28;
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

  // ── 侧栏拖拽调宽（仅桌面）──
  /// 拖拽中的实时宽度（null = 非拖拽态；拖拽期间 AnimatedSize 时长置 0）。
  double? _sidebarDragWidth;

  /// 拖拽起点的指针全局 X 与起始宽度（update 换算用）。
  double? _dragStartPointerX;
  double? _dragStartWidth;

  /// 调宽手柄 hover 态（显 hairline 反馈）。
  bool _resizeHandleHover = false;

  bool get _sidebarResizing => _sidebarDragWidth != null;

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
    // ⌥↑/⌥↓（Windows Alt+↑/↓）：按展示序切上一/下一章。仅带 ⌥ 修饰时触发，
    // 编辑器内普通方向键（无修饰）仍由 Quill 消费移动光标，互不冲突；
    // HardwareKeyboard handler 先于焦点系统分发，返回 true 即吞掉事件。
    if ((key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown) &&
        kb.isAltPressed &&
        !mod &&
        !kb.isShiftPressed) {
      // 焦点在普通输入框（重命名/设置表单）时让位，不抢切章。
      if (_plainTextFieldFocused()) return false;
      _stepChapter(key == LogicalKeyboardKey.arrowUp ? -1 : 1);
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

  /// 按展示序切换上一/下一章（⌥↑/⌥↓）。
  ///
  /// 展示序 = 数据序按「章节排序」方向排好（倒序时最新章在上）。
  /// 侧边栏监听 currentDocument 变化后 post-frame 滚动定位选中行（§ensureVisible）。
  void _stepChapter(int step) {
    final nb = widget.library.currentNotebook;
    if (nb == null) return;
    final docs = widget.library.documentsOf(nb.id);
    if (docs.isEmpty) return;
    final ordered = widget.settings.docsAscending(nb.id)
        ? docs
        : docs.reversed.toList();
    final curId = widget.library.currentDocument?.id;
    final index = ordered.indexWhere((d) => d.id == curId);
    // 无当前文档时视作「首章之前」，↑/↓ 都落到第一项；越界 clamp 到端点。
    final nextIndex = (index < 0 ? 0 : index + step)
        .clamp(0, ordered.length - 1);
    if (nextIndex == index) return; // 已在端点：不动
    unawaited(widget.library.switchDocument(ordered[nextIndex].id));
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
              return Material(
                color: Theme.of(context).scaffoldBackgroundColor,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildSidebarSlot(context, sidebar),
                    if (_sidebarVisible && !_focusMode)
                      _buildSidebarResizeHandle(context),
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

  /// 桌面侧栏槽位：宽度跟随设置（settings.sidebarWidth），显隐/宽度变化
  /// 统一走 AnimatedSize（150ms easeOut）——Cmd+B、进出沉浸、拖拽调宽时
  /// 编辑区不再跳变。拖拽调宽期间时长置 0 保证跟手。
  /// Android Drawer 分支不经过此处。
  Widget _buildSidebarSlot(BuildContext context, Widget sidebar) {
    final visible = _sidebarVisible && !_focusMode;
    // 拖拽中用本地实时宽度（每帧跟手）；静止时用持久化设置值。
    final width = _sidebarResizing
        ? _sidebarDragWidth!
        : widget.settings.sidebarWidth;
    return AnimatedSize(
      duration: _sidebarResizing
          ? Duration.zero
          : const Duration(milliseconds: 150),
      curve: Curves.easeOut,
      alignment: Alignment.centerLeft,
      child: !visible
          ? const SizedBox(width: 0)
          : SizedBox(
              width: width,
              child: GlassSurface(
                color: appColorsOf(context).sidebar,
                border: Border(
                  right: BorderSide(
                    color: Theme.of(context).colorScheme.outline,
                  ),
                ),
                child: _wrapMacOsTitlebarInset(sidebar),
              ),
            ),
    );
  }

  /// macOS 标题栏融合：透明标题栏后系统交通灯叠在窗口左上，侧栏可见时
  /// 给侧栏顶部留出安全区（约 28px），正文区域不动；不加自定义标题文字。
  Widget _wrapMacOsTitlebarInset(Widget sidebar) {
    if (!isMacOS) return sidebar;
    return Column(
      children: [
        const SizedBox(height: _macOsTitlebarInset),
        Expanded(child: sidebar),
      ],
    );
  }

  /// 侧栏与编辑区之间的调宽手柄（4px 命中区）：hover/拖拽时显 1px hairline
  /// 反馈，光标变 resize；拖拽实时跟手，松手（drag end）持久化到设置。
  Widget _buildSidebarResizeHandle(BuildContext context) {
    final highlight = _resizeHandleHover || _sidebarResizing;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeLeftRight,
      onEnter: (_) => setState(() => _resizeHandleHover = true),
      onExit: (_) => setState(() => _resizeHandleHover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (details) {
          _dragStartPointerX = details.globalPosition.dx;
          _dragStartWidth = widget.settings.sidebarWidth;
          setState(() => _sidebarDragWidth = _dragStartWidth);
        },
        onHorizontalDragUpdate: (details) {
          final startX = _dragStartPointerX;
          final startW = _dragStartWidth;
          if (startX == null || startW == null) return;
          setState(() {
            _sidebarDragWidth = (startW + details.globalPosition.dx - startX)
                .clamp(200.0, 400.0);
          });
        },
        onHorizontalDragEnd: (_) {
          final finalWidth = _sidebarDragWidth;
          setState(() {
            _sidebarDragWidth = null;
            _dragStartPointerX = null;
            _dragStartWidth = null;
          });
          if (finalWidth != null) {
            unawaited(widget.settings.setSidebarWidth(finalWidth));
          }
        },
        onHorizontalDragCancel: () {
          setState(() {
            _sidebarDragWidth = null;
            _dragStartPointerX = null;
            _dragStartWidth = null;
          });
        },
        child: Align(
          alignment: Alignment.centerLeft,
          child: Container(
            width: 4,
            color: highlight
                ? Theme.of(context).colorScheme.outline
                : Colors.transparent,
          ),
        ),
      ),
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
