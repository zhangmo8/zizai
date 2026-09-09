/// 所见即所得编辑器：可编辑顶栏标题 + 斜杠命令菜单 +
/// Markdown 快捷语法 + 常驻格式工具栏 + 选区浮动工具栏 + 自动保存 + 字数。
///
/// 设计依据：docs/app/ui-editor.md（Region Layout / Interactions /
/// Word Count / State Variants）、design.md（Notion token / 光标 /
/// icon 优先）、docs/app/README.md §7（自动保存优先、无模态打断）。
/// 视觉方向：Notion-inspired —— 页面即纸张、块级排版、低打扰 chrome。
library;

// flutter_quill 的输入快捷事件 API 标注 @experimental（11.x 起稳定提供，
// AppFlowy 同源实现）；markdown 快捷语法依赖它，按版本锁定使用。
// ignore_for_file: experimental_member_use

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart' as q;
// flutter_quill 未公开导出 QuillControllerConfig/QuillClipboardConfig，
// 但 Windows 富文本粘贴崩溃必须在此配置关闭，故直接引用内部文件。
// ignore: implementation_imports
import 'package:flutter_quill/src/controller/quill_controller_config.dart'
    as quill_config;

import '../app.dart' show appColorsOf;
import '../core/app_logger.dart';
import '../core/backup/backup.dart';
import '../core/crash_journal.dart';
import '../core/export.dart' show parseDeltaOpsLenient;
import '../core/find.dart';
import '../core/models.dart' as m;
import '../core/outline.dart';
import '../core/snapshot_history.dart';
import '../core/word_count.dart';
import '../state/library_controller.dart';
import '../state/settings_controller.dart';
import '../util/debounce.dart';
import '../util/ime_state.dart';
import '../util/platform.dart';
import 'find_bar.dart';
import 'focus_view.dart';
import 'glass.dart';
import 'notes_panel.dart';
import 'outline_panel.dart';
import 'slash_menu.dart';
import 'snapshot_panel.dart';
import 'status_bar.dart';
import 'zz.dart';

const int _autoSaveDebounceMs = 1000;
const int _journalThrottleMs = 500;
const int _outlineDebounceMs = 300;
const double _maxContentWidth = 760;

// ── 标点自动配对 ──────────────────────────────────────────────

/// 开括号 → 对应闭括号。输入开括号时自动补全闭括号，光标停在中间。
const Map<String, String> _bracketPairs = {
  '(': ')',
  '（': '）',
  '【': '】',
  '“': '”',
  '"': '"',
  '「': '」',
  '{': '}',
};

/// 闭括号集合：补全对中间输入时跳过（避免重复），`"` 开闭同字符。
const Set<String> _bracketClosing = {'）', '】', '”', '"', '」', '}'};

/// 配对字符（开/闭）→ 规范括号对：选区被替换时按规范对包裹。
/// `“`/`”` 在中文 IME 是同一物理键，选区上屏可能得到闭引号形态，闭字符
/// 也要能映射回规范对。
final Map<String, (String, String)> _bracketByChar = {
  for (final entry in _bracketPairs.entries) ...{
    entry.key: (entry.key, entry.value),
    if (entry.value != entry.key) entry.value: (entry.key, entry.value),
  },
};

final Set<String> _bracketChars = {..._bracketPairs.keys, ..._bracketClosing};

/// 行首输入这些字符时不自动缩进：它们是 markdown 块格式触发词
/// （`#`/`##`/`###`、`-`、`*`、`>`、`[]`/`[x]`、`` ``` ``），
/// 前置缩进会让快捷语法失效。`1`（有序列表 `1.`）不在此列——网文正文
/// 经常以数字开头，输入 `1` 也应缩进，为此牺牲 `1.` 列表快捷。
const Set<String> _blockTriggerChars = {'#', '-', '*', '>', '[', '`'};

/// 标点配对修正（纯函数，便于单测）：把 [typed] 插入 [before] 的 [pos] 处后
/// 应得到的 (文本, 光标位置)；无需修正返回 null。
///
/// - 光标紧邻同名闭括号（补全对中间）→ 跳过：文本不变，光标右移 1
/// - `“`/`”` 在中文 IME 是同一物理键：补全对中间再按引号键时，IME 可能
///   输出开引号形态（自动插入的 `”` 已让 IME 认为引号闭合），故输入 `“`
///   且光标后紧邻 `”` 同样跳过——同一按键不应产生嵌套空对
/// - 输入开括号 → 补全对应闭括号，光标停在中间（[pos] + 1）
///
/// [pos] 为插入前光标位置（0..before.length）；仅处理 [_bracketChars] 字符。
(String, int)? bracketPairCorrection(String before, int pos, String typed) {
  if (pos < 0 || pos > before.length) return null;
  if (pos < before.length) {
    final next = before[pos];
    final skipOver = (next == typed && _bracketClosing.contains(typed)) ||
        (typed == '“' && next == '”');
    if (skipOver) return (before, pos + 1);
  }
  final close = _bracketPairs[typed];
  if (close == null) return null;
  return (
    before.substring(0, pos) + typed + close + before.substring(pos),
    pos + 1,
  );
}

/// 窄窗强制收起大纲常驻面板的窗口宽度阈值（ui-editor.md §大纲面板）。
const double _outlineMinWindowWidth = 960;

/// 全书搜索点击命中后的跳转请求（Shell 下发；编辑器装载目标文档后消费）。
class EditorJumpRequest {
  const EditorJumpRequest({
    required this.documentId,
    required this.offset,
    required this.length,
  });

  final String documentId;
  final int offset;
  final int length;
}

class EditorView extends StatefulWidget {
  const EditorView({
    super.key,
    required this.library,
    required this.settings,
    required this.focusMode,
    required this.onToggleFocusMode,
    required this.onOpenSettings,
    this.backup,
    this.toolbarDismissTick,
    this.saveTick,
    this.findTick,
    this.journal,
    this.logger,
    this.snapshots,
    this.jumpRequest,
    this.sidebarVisible = false,
    this.onToggleSidebar,
  });

  final LibraryController library;
  final SettingsController settings;
  final bool focusMode;
  final VoidCallback onToggleFocusMode;
  final void Function({bool focusDailyGoal, bool focusBackup}) onOpenSettings;

  /// 侧边栏当前可见（桌面端按钮 active 态；Android Drawer 形态忽略）。
  final bool sidebarVisible;

  /// 切换侧边栏：桌面 = 显隐切换；Android = 打开 Drawer。null = 不显示按钮。
  final VoidCallback? onToggleSidebar;

  /// Esc 收起工具栏通知（Shell 全局处理，与焦点无关）。
  final ValueNotifier<int>? toolbarDismissTick;

  /// Ctrl/Cmd+S 立即保存通知（Shell 全局处理）。
  final ValueNotifier<int>? saveTick;

  /// Ctrl/Cmd+F 打开查找通知（Shell 全局拦截，避免落入 Quill 内置搜索框）。
  final ValueNotifier<int>? findTick;

  /// 同步引擎（null = 未接线，如单测）。
  final BackupManager? backup;

  /// 崩溃日志（null = 未接线，如测试）。
  final CrashJournal? journal;

  /// 本地诊断日志（null = 未接线，如测试）。
  final AppLogger? logger;

  /// 单文档版本历史（null = 未接线，如测试；顶栏隐藏入口且不自动留底）。
  final SnapshotHistory? snapshots;

  /// 全书搜索跳转请求（null = 未接线）。编辑器消费后置回 null。
  final ValueNotifier<EditorJumpRequest?>? jumpRequest;

  @override
  State<EditorView> createState() => _EditorViewState();
}

class _EditorViewState extends State<EditorView> {
  late final q.QuillController _quill;
  final GlobalKey<q.QuillRawEditorState> _editorKey = GlobalKey<q.QuillRawEditorState>();
  final FocusNode _focusNode = FocusNode();
  final ScrollController _scroll = ScrollController();

  /// 焦点暗淡蒙层宿主 Stack 的 key（painter 用它做坐标换算锚点）。
  final GlobalKey _dimStackKey = GlobalKey();
  final Debouncer _saveDebounce = Debouncer(
    const Duration(milliseconds: _autoSaveDebounceMs),
  );
  final Debouncer _journalDebounce = Debouncer(
    const Duration(milliseconds: _journalThrottleMs),
  );

  StreamSubscription<q.DocChange>? _changesSub;

  /// 标点配对修正的防递归闸：修正动作（补插/删除）会再次触发 change。
  bool _bracketBusy = false;

  /// 行首缩进的防递归闸（前置「　　」会再次触发 change）。
  bool _indentBusy = false;

  /// 上次观察到的「当前笔记本行首缩进」开关值（hybrid 开关切换用）。
  bool _indentSetting = false;

  /// 上次成功保存的内容（Delta JSON），避免空保存。
  String _lastSavedContent = '';

  /// 从上次保存起实际新增的字数；删除不倒扣今日产出。
  int _pendingWrittenWords = 0;
  int _lastObservedWords = 0;

  /// 实时字数节流：长章节下每键 toPlainText + 全文正则的代价可感知，
  /// 150ms 防抖后统计（IME 组合结束的那次变更立即补算，见 _onDocChange）。
  final Debouncer _wordsDebounce = Debouncer(
    const Duration(milliseconds: 150),
  );
  bool _wasImeComposing = false;

  /// 保存串行化，防止自动保存与切换前保存竞态。
  Future<void>? _saveInFlight;

  /// 崩溃恢复待确认项。
  CrashJournalEntry? _pendingRecover;

  // ── 斜杠命令菜单状态（overlay 承载，锚定光标）─────────────
  OverlayEntry? _slashOverlay;
  int _slashAnchor = -1;
  List<SlashCommand> _slashMatches = kSlashCommands;
  int _slashIndex = 0;
  Offset _slashPosition = Offset.zero;

  /// 菜单位置是否已就绪（首帧未就绪时透明占位，防 (0,0) 闪跳）。
  bool _slashPositionReady = false;
  bool _slashKeyHandlerAdded = false;

  /// 编辑器当前已装载的文档 id（切换检测不能比较 widget.library ——
  /// 前后是同一个 controller 实例，currentDocument 永远相等）。
  String? _loadedDocumentId;

  // ── 大纲面板状态 ──────────────────────────────────────────
  final Debouncer _outlineDebounce = Debouncer(
    const Duration(milliseconds: _outlineDebounceMs),
  );
  List<OutlineEntry> _outlineEntries = const [];
  int _outlineActive = -1;

  /// 收起态右缘热区 hover 唤出的浮层是否可见（仅桌面）。
  bool _outlineHoverVisible = false;

  // ── 查找/替换状态（当前文档范围）──────────────────────────
  final GlobalKey<FindBarState> _findBarKey = GlobalKey<FindBarState>();
  bool _findOpen = false;
  String _findQuery = '';
  List<FindMatch> _findMatches = const [];
  int _findIndex = -1;

  /// 编辑触发的匹配重算防抖（150ms）：查找条输入路径不经此，保持即时。
  final Debouncer _findRecomputeDebounce = Debouncer(
    const Duration(milliseconds: 150),
  );

  /// 当前选区是否来自查找命中（Esc 收起工具栏时不得折叠，见 _onDismissToolbar）。
  bool _selectionFromFind = false;

  @override
  void initState() {
    super.initState();
    _quill = q.QuillController(
      document: _documentFromCurrent(),
      selection: const TextSelection.collapsed(offset: 0),
      config: quill_config.QuillControllerConfig(
        // Windows 富文本粘贴会调 quill_native_bridge_windows 读剪贴板 HTML，
        // 该实现遇 nullptr 直接抛「Unsupported operation: toDartString not
        // allowed on a 'nullptr'」，导致每次 Ctrl+V 静默失败（日志已证实）。
        // 写作应用按纯文本粘贴即可（与 fleather fork 默认行为一致）：
        // 关闭外部富文本粘贴后走系统剪贴板纯文本路径，规避崩溃；macOS 不受影响。
        clipboardConfig: quill_config.QuillClipboardConfig(
          enableExternalRichPaste: !isWindows,
        ),
      ),
    );
    _loadedDocumentId = widget.library.currentDocument?.id;
    _lastSavedContent = widget.library.currentDocument?.content ?? '';
    _lastObservedWords = _countWords();
    // 选区被括号字符替换时包裹原文（见 _wrapSelectionOnReplaceText）。
    _quill.onReplaceText = _wrapSelectionOnReplaceText;
    _changesSub = _quill.document.changes.listen(_onDocChange);
    _quill.addListener(_onQuillChanged);
    _scroll.addListener(_onEditorScrolled);
    _focusNode.addListener(_onFocusChanged);
    widget.library.addListener(_onLibraryChanged);
    widget.settings.addListener(_onSettingsChanged);
    _indentSetting = _indentEnabled();
    widget.toolbarDismissTick?.addListener(_onDismissToolbar);
    widget.saveTick?.addListener(_onSaveTick);
    widget.findTick?.addListener(_onFindTick);
    widget.jumpRequest?.addListener(_onJumpRequest);
    // 切换/退出前先保存（防丢）。
    widget.library.beforeSwitchSave = _saveNow;
    _checkRecovery();
    _refreshOutline();
    // 监听 IME 组合状态：组合阶段不触发保存/字数刷新。
    WidgetsBinding.instance.addPostFrameCallback((_) => _attachComposingListener());
    // 全书搜索切换文档后：新编辑器实例装载完成，消费待跳转（需等首帧布局）。
    if (widget.jumpRequest?.value != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _consumeJump());
    }
  }

  /// 库状态变化 → 当前文档 id 与已装载不一致时重载编辑器内容。
  void _onLibraryChanged() {
    final doc = widget.library.currentDocument;
    _indentSetting = _indentEnabled();
    if (doc?.id == _loadedDocumentId) return;
    if (doc != null) {
      _loadDocument(doc);
    } else {
      _loadedDocumentId = null;
      _saveDebounce.cancel();
      _journalDebounce.cancel();
      _notesDebounce.cancel();
      _closeSlash();
      _swapDocument(q.Document());
      _lastSavedContent = '';
      _pendingWrittenWords = 0;
      _lastObservedWords = 0;
      _closeFind(refocusEditor: false);
      _refreshOutline();
    }
  }

  /// 设置变化：行首缩进开关翻转时，内存文档整体注入/剥离缩进。
  ///
  /// 直接替换 document（不经 compose），不进 undo 栈；替换后重新订阅
  /// changes 并尽量恢复光标位置。
  void _onSettingsChanged() {
    final enabled = _indentEnabled();
    if (enabled == _indentSetting) return;
    _indentSetting = enabled;
    final rawOps = _quill.document.toDelta().toJson();
    final ops = _transformIndentOps(rawOps, inject: enabled);
    _swapDocument(
      q.Document.fromJson(ops),
      restoreSelection: _quill.selection.isValid ? _quill.selection : null,
    );
    _refreshOutline();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final size = MediaQuery.sizeOf(context);
    if (_lastLayoutSize != null && size != _lastLayoutSize) {
      // 窗口尺寸变化（resize）→ 布局稳定后重新执行打字机滚动。
      _scheduleTypewriterRecenter();
    }
    _lastLayoutSize = size;
  }

  /// 布局/视口变化（resize、沉浸模式进出）后一帧重新居中光标行。
  ///
  /// 不经过 [_typewriterScroll] 的双重 post-frame：那是为输入时与
  /// flutter_quill 的 showCaretOnScreen 自动滚动协调设计的；这里没有
  /// 自动滚动竞争，一帧后直接居中即可。
  void _scheduleTypewriterRecenter() {
    if (!widget.settings.settings.focusDim) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _typewriterScrollPostFrame();
    });
  }

  @override
  void didUpdateWidget(covariant EditorView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 沉浸模式进出（视口尺寸变化）→ 重新居中光标行。
    if (oldWidget.focusMode != widget.focusMode) {
      _scheduleTypewriterRecenter();
    }
    // 从沉浸退出（Esc / 悬浮工具栏 / Android 返回）后把焦点交还编辑器。
    if (oldWidget.focusMode && !widget.focusMode) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusNode.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _closeSlash();
    _changesSub?.cancel();
    _detachComposingListener();
    _quill.removeListener(_onQuillChanged);
    _quill.dispose();
    _focusNode.dispose();
    if (_typewriterArmed) {
      _scroll.position.isScrollingNotifier
          .removeListener(_onTypewriterScrollStopped);
    }
    _scroll.dispose();
    widget.library.removeListener(_onLibraryChanged);
    widget.settings.removeListener(_onSettingsChanged);
    _saveDebounce.cancel();
    _journalDebounce.cancel();
    _outlineDebounce.cancel();
    _notesDebounce.cancel();
    _wordsDebounce.cancel();
    widget.toolbarDismissTick?.removeListener(_onDismissToolbar);
    widget.saveTick?.removeListener(_onSaveTick);
    widget.findTick?.removeListener(_onFindTick);
    widget.jumpRequest?.removeListener(_onJumpRequest);
    if (widget.library.beforeSwitchSave == _saveNow) {
      widget.library.beforeSwitchSave = null;
    }
    super.dispose();
  }

  /// Esc（Shell 全局）→ 收起 Quill 的选区菜单并折叠选区。
  ///
  /// 例外：查找激活产生的选区（当前命中词）不折叠——否则 Esc 关查找条时
  /// 会先折叠掉视觉锚点，再关条，命中位置丢失。折叠语义在查找条关闭后
  /// 恢复（见 _closeFind）。
  void _onDismissToolbar() {
    if (_findOpen && _selectionFromFind) return;
    final selection = _quill.selection;
    if (selection.isValid && !selection.isCollapsed) {
      _quill.updateSelection(
        TextSelection.collapsed(offset: selection.extentOffset),
        q.ChangeSource.local,
      );
    }
  }

  /// Ctrl/Cmd+S（Shell 全局）→ 立即保存并闪「已保存」。
  void _onSaveTick() {
    _saveNow();
  }

  // ── IME 组合状态追踪 ────────────────────────────────────────

  /// 监听编辑器的 composingRange，更新全局 [imeComposing] 状态。
  void _attachComposingListener() {
    final state = _editorKey.currentState;
    if (state == null) return;
    state.composingRange.addListener(_onComposingChanged);
    _onComposingChanged();
  }

  void _detachComposingListener() {
    final state = _editorKey.currentState;
    state?.composingRange.removeListener(_onComposingChanged);
    imeComposing.value = false;
  }

  void _onComposingChanged() {
    final state = _editorKey.currentState;
    final range = state?.composingRange.value;
    // 只在组合阶段更新状态，绝不在此改 document——组合结束（IME 确认）时
    // flutter_quill 的提交流程仍在进行，插入/删除会破坏提交（如拼音残留
    // 「没有ou」）。确认后的缩进由 _handleParagraphIndent 在 document 变更
    // 稳定后处理；行首已在回车时自动塞好缩进。
    imeComposing.value = range != null && range.isValid && !range.isCollapsed;
  }

  // ── 文档装载 ──────────────────────────────────────────────

  q.Document _documentFromCurrent() {
    final doc = widget.library.currentDocument;
    if (doc == null) return q.Document();
    return _loadContent(doc.content);
  }

  /// 当前笔记本是否开启「行首自动缩进」。
  bool _indentEnabled() {
    final nb = widget.library.currentDocument?.notebookId;
    return nb != null && widget.settings.indentForNotebook(nb);
  }

  /// 换内存文档（不经 compose，不进 undo 栈）：
  /// 取消变更订阅 → 替换 → 重新订阅；[restoreSelection] 非空时恢复光标。
  void _swapDocument(q.Document doc, {TextSelection? restoreSelection}) {
    _changesSub?.cancel();
    _quill.document = doc;
    _changesSub = _quill.document.changes.listen(_onDocChange);
    if (restoreSelection != null) {
      _quill.updateSelection(restoreSelection, q.ChangeSource.local);
    }
  }

  /// 把干净 Delta JSON 装载进编辑器内存文档（hybrid）：
  /// 笔记本开启缩进时注入行首全角空格，否则原样装载。
  /// 注入的是真实字符（渲染/光标与文档一致），但落库/导出时由
  /// [_stripIndentOps] 剥离，磁盘原文保持干净。
  /// 空文档、坏 JSON 一律回退空文档，不让单个脏条目拖垮装载。
  q.Document _loadContent(String json) {
    try {
      final ops = parseDeltaOpsLenient(json);
      if (ops.isEmpty) return q.Document();
      final effective = _indentEnabled()
          ? _transformIndentOps(ops, inject: true)
          : ops;
      return q.Document.fromJson(effective);
    } on FormatException {
      return q.Document();
    }
  }

  /// 行首缩进的注入/剥离互为镜像（hybrid 缩进方案的两半）：
  /// 注入在行首补两个全角空格（跳过已有缩进/空行/markdown 触发词）；
  /// 剥离在行首吞掉全角空格，还原干净原文（落库/导出用）。
  /// 两半必须对「行首」的判定保持一致，故合并为一个变换。
  static List<Map<String, dynamic>> _transformIndentOps(
    List<Map<String, dynamic>> ops, {
    required bool inject,
  }) {
    final result = <Map<String, dynamic>>[];
    for (final op in ops) {
      final insert = op['insert'];
      if (insert is! String || insert.isEmpty) {
        result.add(op);
        continue;
      }
      final sb = StringBuffer();
      var atLineStart = true;
      for (final rune in insert.runes) {
        final ch = String.fromCharCode(rune);
        if (atLineStart) {
          if (inject) {
            if (ch != '\u3000' && ch != '\n' && !_blockTriggerChars.contains(ch)) {
              sb.write('\u3000\u3000');
            }
            sb.write(ch);
          } else {
            if (ch == '\u3000') continue; // 行首全角空格（缩进）不写入干净文本
            sb.write(ch);
          }
          atLineStart = ch == '\n';
        } else {
          sb.write(ch);
          if (ch == '\n') atLineStart = true;
        }
      }
      result.add({...op, 'insert': sb.toString()});
    }
    return result;
  }

  void _loadDocument(m.Document doc) {
    _loadedDocumentId = doc.id;
    _saveDebounce.cancel();
    _journalDebounce.cancel();
    _notesDebounce.cancel();
    // 切章前把挂起的字数计算补算完——flush 必须发生在 _quill 换文档前，
    // 否则会把新章字数当旧章差值累计。
    _wordsDebounce.flush(_recomputeWords);
    _closeSlash();
    _swapDocument(
      _loadContent(doc.content),
      restoreSelection: const TextSelection.collapsed(offset: 0),
    );
    _lastSavedContent = doc.content;
    _pendingWrittenWords = 0;
    _lastObservedWords = _countWords();
    widget.library.reportLiveWords(doc.words);
    _closeFind(refocusEditor: false);
    _refreshOutline();
  }

  // ── 变更 → 字数 / 自动保存 / 崩溃日志 / 斜杠菜单 ────────────

  /// 当前字数（按设置决定是否计入标点）。
  int _countWords() =>
      wordCount(_quill.document.toPlainText(),
          countPunctuation: widget.settings.settings.countPunctuation);

  /// 节流后的字数重算：差值累计、实时上报。
  void _recomputeWords() {
    final words = _countWords();
    final delta = words > _lastObservedWords ? words - _lastObservedWords : 0;
    if (delta > 0) {
      _pendingWrittenWords += delta;
      widget.library.session.onWordsWritten(delta);
    }
    _lastObservedWords = words;
    widget.library.reportLiveWords(words);
  }

  void _onDocChange(q.DocChange change) {
    // IME 组合阶段（拼音未确认）的变更不触发保存/字数/大纲刷新，
    // 避免中间态写入崩溃日志或触发自动保存。组合结束后会再触发一次变更。
    if (isImeComposing) {
      _wasImeComposing = true;
      _handleSlashTrigger(change);
      return;
    }
    _handleParagraphIndent(change);
    _handleBracketPair(change);
    // 组合结束（上屏）的那次变更立即补算，保证上屏字数即时；
    // 其余变更 150ms 节流（差值基于上次观察值，节流不损正确性）。
    if (_wasImeComposing) {
      _wasImeComposing = false;
      _wordsDebounce.flush(_recomputeWords);
    } else {
      _wordsDebounce.schedule(_recomputeWords);
    }
    _saveDebounce.schedule(_saveNow);
    _journalDebounce.schedule(_writeJournal);
    _outlineDebounce.schedule(_refreshOutline);
    // 编辑触发的匹配重算 150ms 防抖（长文每键全文重算可感知）；
    // 查找条输入路径走 _onFindQueryChanged，保持即时。
    if (_findOpen) _findRecomputeDebounce.schedule(_recomputeMatchesForEdit);
    _handleSlashTrigger(change);
  }

  /// 编辑触发的匹配重算（防抖回调）：只刷新计数，不打断输入。
  void _recomputeMatchesForEdit() {
    if (_findOpen) _recomputeMatches(select: false);
  }

  void _onFocusChanged() {
    if (!_focusNode.hasFocus) {
      _saveDebounce.flush(_saveNow); // 失焦立即保存
    }
  }

  /// 保存当前缓冲：成功清崩溃日志 + 闪「已保存」；失败保留缓冲 + 错误条。
  ///
  /// 入口到 `_saveInFlight` 赋值之间不得有 await：Cmd+S 会经全局 handler
  /// 与编辑器 Shortcuts 两条路径各触发一次，靠该同步窗口串行化去重。
  /// 落库/崩溃日志共用的干净文本 JSON。
  /// hybrid：内存含注入的缩进，序列化前剥离行首全角空格，原文保持干净。
  /// 保存与日志必须用同一序列化，否则恢复条目会和落库内容对不上。
  String get _cleanContentJson => _indentEnabled()
      ? jsonEncode(_transformIndentOps(_quill.document.toDelta().toJson(), inject: false))
      : jsonEncode(_quill.document.toDelta().toJson());

  Future<void> _saveNow() async {
    final activeSave = _saveInFlight;
    if (activeSave != null) await activeSave;

    // 字数快照必须精确：失焦/Cmd+S 保存可能落在 150ms 节流窗内，
    // 不补算会永久少计窗口内的输入（之后没有更多保存来纠正）。
    _wordsDebounce.flush(_recomputeWords);

    final cur = widget.library.currentDocument;
    final documentId = _loadedDocumentId;
    if (cur == null || documentId == null || cur.id != documentId) return;
    final content = _cleanContentJson;
    final writtenWords = _pendingWrittenWords;
    if (content == _lastSavedContent && writtenWords == 0) return;

    final operation = _performSave(
      previous: cur,
      content: content,
      writtenWords: writtenWords,
      nextWords: _lastObservedWords,
    );
    _saveInFlight = operation;
    try {
      await operation;
    } finally {
      if (identical(_saveInFlight, operation)) _saveInFlight = null;
    }
  }

  Future<void> _performSave({
    required m.Document previous,
    required String content,
    required int writtenWords,
    required int nextWords,
  }) async {
    final documentId = previous.id;
    // 写库前自动留底（基线/大删除/超时间隔，见 SnapshotPolicy）：快照的是
    // 库中旧内容，大段误删后可从版本历史找回。失败只记日志，不阻塞保存。
    final snapshots = widget.snapshots;
    if (snapshots != null && content != previous.content) {
      try {
        await snapshots.maybeAutoSnapshot(previous, nextWords: nextWords);
      } catch (error, stackTrace) {
        await widget.logger?.warning(
          'snapshot.auto.failed',
          message: error.toString(),
          data: {'stackTrace': stackTrace.toString()},
        );
      }
    }
    try {
      await widget.library.saveDocument(
        documentId: documentId,
        title: previous.title,
        content: content,
        writtenWords: writtenWords,
      );
      // 保存期间可能已切换文档；旧结果不得污染新文档的基线。
      if (_loadedDocumentId != documentId) return;
      _lastSavedContent = content;
      _pendingWrittenWords = math.max(0, _pendingWrittenWords - writtenWords);
      widget.library.savedAt.value = DateTime.now();
      widget.library.clearSaveError();
      await widget.journal?.clear();
    } catch (error, stackTrace) {
      await widget.logger?.error('document.save.failed', error, stackTrace);
      widget.library.reportSaveError('保存失败，请重试');
    }
  }

  /// 崩溃日志：变更节流写入，保存成功后清除。
  Future<void> _writeJournal() async {
    final journal = widget.journal;
    final cur = widget.library.currentDocument;
    if (journal == null || cur == null) return;
    // 与落库一致：崩溃日志也存干净文本，恢复时经 _loadContent 重新注入。
    final content = _cleanContentJson;
    await journal.write(
      CrashJournalEntry(
        documentId: cur.id,
        title: cur.title,
        content: content,
        savedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  Future<void> _checkRecovery() async {
    final journal = widget.journal;
    final cur = widget.library.currentDocument;
    if (journal == null || cur == null) return;
    final entry = await journal.read();
    if (entry == null) return;
    final content = entry.content;
    // 缓冲与库一致（已保存过）则无需恢复。
    if (entry.documentId == cur.id && content != _lastSavedContent) {
      if (mounted) setState(() => _pendingRecover = entry);
    } else {
      await journal.clear();
    }
  }

  void _restoreRecovery() {
    final entry = _pendingRecover;
    if (entry == null) return;
    _swapDocument(_loadContent(entry.content));
    _lastSavedContent = entry.content; // 已是最新缓冲
    setState(() => _pendingRecover = null);
    _saveNow(); // 立即落库
  }

  void _dismissRecovery() {
    setState(() => _pendingRecover = null);
    widget.journal?.clear();
  }

  // ── 版本历史（ui-editor.md §版本历史）─────────────────────

  /// 顶栏入口：先 flush 缓冲，保证历史列表与预览基于屏幕所见内容。
  Future<void> _showHistory() async {
    final snapshots = widget.snapshots;
    if (snapshots == null) return;
    await _saveNow();
    final doc = widget.library.currentDocument;
    if (doc == null || doc.id != _loadedDocumentId || !mounted) return;
    await showSnapshotHistory(
      context,
      history: snapshots,
      document: doc,
      onRestore: _restoreSnapshot,
    );
  }

  /// 回滚：当前内容先留底，再写库并就地重载编辑器。
  ///
  /// 必须显式重载：文档 id 未变，`_onLibraryChanged` 不会触发装载，
  /// 否则编辑器旧缓冲会在下次自动保存时把回滚结果覆盖回去。
  Future<bool> _restoreSnapshot(DocumentSnapshot snapshot) async {
    final snapshots = widget.snapshots;
    final documentId = _loadedDocumentId;
    final cur = widget.library.currentDocument;
    if (snapshots == null ||
        cur == null ||
        documentId == null ||
        cur.id != documentId ||
        snapshot.documentId != documentId) {
      return false;
    }
    try {
      await snapshots.create(cur);
      await widget.library.saveDocument(
        documentId: documentId,
        title: cur.title,
        content: snapshot.content,
        writtenWords: 0,
      );
      final restored = widget.library.currentDocument;
      if (!mounted || restored == null || restored.id != documentId) {
        return true;
      }
      _loadDocument(restored);
      showZzToast(context, '已回滚，之前的内容仍在版本历史里');
      return true;
    } catch (error, stackTrace) {
      await widget.logger?.error('snapshot.restore.failed', error, stackTrace);
      if (mounted) showZzToast(context, '回滚失败，请重试', error: true);
      return false;
    }
  }

  // ── 全书搜索跳转（ui-sidebar.md §全书搜索）────────────────

  void _onJumpRequest() => _consumeJump();

  /// 目标文档已装载时选中命中词并滚动定位；消费后清空请求。
  void _consumeJump() {
    final notifier = widget.jumpRequest;
    final request = notifier?.value;
    if (notifier == null || request == null || !mounted) return;
    if (request.documentId != _loadedDocumentId) return;
    notifier.value = null;
    final length = _quill.document.length;
    // hybrid：全书搜索基于干净文本（DB），编辑器内存注入缩进后偏移已变化，
    // 需把干净 offset 映射到内存 offset。
    final start = _mapSearchOffsetToMemory(request.offset)
        .clamp(0, math.max(0, length - 1))
        .toInt();
    final end = (start + request.length)
        .clamp(start, math.max(start, length - 1))
        .toInt();
    _quill.updateSelection(
      TextSelection(baseOffset: start, extentOffset: end),
      q.ChangeSource.local,
    );
    _revealOffset(start);
    _focusNode.requestFocus();
  }

  /// 把基于干净文本的 offset 映射到编辑器内存（注入缩进后）的 offset。
  ///
  /// 干净文本 = 内存文本去掉每行行首的全角空格；映射时行首全角空格不计数。
  /// 未开缩进时内存即干净文本，本函数自然退化为恒等。
  int _mapSearchOffsetToMemory(int cleanOffset) {
    final text = _quill.document.toPlainText();
    if (cleanOffset <= 0 || text.isEmpty) return cleanOffset;
    var mem = 0;
    var clean = 0;
    var atLineStart = true;
    final n = text.length;
    while (mem < n && clean < cleanOffset) {
      final ch = text.codeUnitAt(mem);
      if (atLineStart && ch == 0x3000) {
        mem++; // 行首全角空格在干净文本中不存在，不计数
        continue;
      }
      clean++;
      mem++;
      atLineStart = ch == 0x0A;
    }
    return mem;
  }

  // ── Markdown 快捷语法（行首触发词 + 空格 → 块格式）──────────

  /// 触发词整行匹配时：删除触发词并格式化当前行。
  ///
  /// 不用 flutter_quill 内置 handler 的「插入 \n 占位再删除」技巧——
  /// 该技巧在文档末尾会被 EnsureLastLineBreak 删除规则拦截，
  /// 留下一个多余空行。
  static bool _formatLinePrefix(
    q.QuillController controller,
    q.QuillText node,
    String phrase,
    q.Attribute attribute,
  ) {
    final lineStart = node.documentOffset;
    // 仅当光标恰好位于触发词之后（行首输入场景）才转换。
    if (controller.selection.baseOffset != lineStart + phrase.length) {
      return false;
    }
    controller
      ..replaceText(
        lineStart,
        phrase.length,
        '',
        TextSelection.collapsed(offset: lineStart),
      )
      ..formatSelection(attribute);
    return true;
  }

  /// 行首「触发词 + 空格」→ 块格式（Notion/markdown 惯例）。
  static final List<q.SpaceShortcutEvent> _spaceShortcuts = [
    for (final (phrase, attr) in <(String, q.Attribute)>[
      ('#', q.Attribute.h1),
      ('##', q.Attribute.h2),
      ('###', q.Attribute.h3),
      ('-', q.Attribute.ul),
      ('*', q.Attribute.ul),
      ('1.', q.Attribute.ol),
      ('>', q.Attribute.blockQuote),
      ('[]', q.Attribute.unchecked),
      ('[x]', q.Attribute.checked),
      ('```', q.Attribute.codeBlock),
    ])
      q.SpaceShortcutEvent(
        character: phrase,
        handler: (node, controller) =>
            _formatLinePrefix(controller, node, phrase, attr),
      ),
  ];

  // ── 斜杠命令菜单 ──────────────────────────────────────────

  /// 单次插入的纯文本（多段插入/删除返回 null）。
  String? _insertedText(q.DocChange change) {
    String? inserted;
    for (final op in change.change.toList()) {
      if (op.isInsert) {
        if (inserted != null) return null;
        final data = op.data;
        if (data is! String) return null;
        inserted = data;
      } else if (op.isDelete) {
        return null;
      }
    }
    return inserted;
  }

  /// 标点自动配对：change 插入的末字符是括号时修正（补全闭括号 / 跳过）。
  ///
  /// 用 document.changes 而非字符事件：中文标点经 IME 提交，字符事件只覆盖
  /// 物理键输入。修正动作（补插/删除）会再次触发 change，用 [_bracketBusy]
  /// 防递归；修正结果再走一次字数/自动保存等常规流程。
  /// 选区被括号替换的包裹走 [_wrapSelectionOnReplaceText] 前置拦截，不会
  /// 进入这里（见该函数注释）。
  void _handleBracketPair(q.DocChange change) {
    if (_bracketBusy) return;
    final inserted = _insertedText(change);
    if (inserted == null || inserted.isEmpty) return;
    final typed = inserted[inserted.length - 1];
    if (!_bracketChars.contains(typed)) return;
    final sel = _quill.selection;
    if (!sel.isValid || !sel.isCollapsed) return;
    final pos = sel.baseOffset - 1; // typed 的插入位置
    if (pos < 0) return;
    final text = _quill.document.toPlainText();
    if (pos >= text.length || text[pos] != typed) return;
    // 还原插入前状态做判定（bracketPairCorrection 以插入前文本为输入）。
    final before = text.substring(0, pos) + text.substring(pos + 1);
    final correction = bracketPairCorrection(before, pos, typed);
    if (correction == null) return;
    final (corrected, cursor) = correction;
    _bracketBusy = true;
    try {
      if (corrected == before) {
        // 跳过：删除刚输入的字符，光标越过紧邻的闭括号（含同键引号再按）。
        _quill.replaceText(pos, 1, '', TextSelection.collapsed(offset: cursor));
      } else {
        // 补全：插入对应闭括号，光标停在中间。
        _quill.replaceText(
          pos + 1,
          0,
          _bracketPairs[typed]!,
          TextSelection.collapsed(offset: cursor),
        );
      }
    } finally {
      _bracketBusy = false;
    }
  }

  /// 选区被单个括号字符替换（键入/IME 上屏覆盖选区）→ 否决本次替换，改为
  /// 用规范括号对包裹原选中文本，光标落在闭括号后（IntelliJ/VS Code 惯例）。
  ///
  /// 必须前置拦截而非事后修复：quill 的 replaceText 对选区替换会拆成两条
  /// 变更（先在替换区末尾插入、再删除原选区），事后看不到完整替换意图，
  /// 且自动补全会抢先把选中文字变成 `“”`。此处在 replaceText 落地前拿到
  /// 完整的 (index, len, data)，原文直接按文档切片还原。
  ///
  /// 放行（走默认替换）的情况：非括号字符、多字符插入（粘贴/词上屏）、
  /// 跨块选区（含换行/嵌入对象，块属性合并复杂）、IME 组合阶段（组合区
  /// 提交形态不定，避免干扰 IME）。
  bool _wrapSelectionOnReplaceText(int index, int len, Object? data) {
    if (_bracketBusy || isImeComposing || len <= 0) return true;
    if (data is! String || data.length != 1) return true;
    if (!_bracketChars.contains(data)) return true;
    final plain = _quill.document.toPlainText();
    if (index < 0 || index + len > plain.length) return true;
    final selected = plain.substring(index, index + len);
    if (selected.contains('\n') || selected.contains('\uFFFC')) return true;
    final (open, close) = _bracketByChar[data]!;
    _bracketBusy = true;
    try {
      _quill.replaceText(
        index,
        len,
        open + selected + close,
        TextSelection.collapsed(offset: index + selected.length + 2),
      );
    } finally {
      _bracketBusy = false;
    }
    return false;
  }

  /// 行首自动缩进（中文排版首行空两格）：开启的笔记本里，自动给段落行首
  /// 前置两个全角空格，光标保持在输入字符之后。
  ///
  /// 经 document.changes 监听（兼容 IME）。规则：
  /// - 回车换行 → 新段落自动塞缩进（Word/WPS 式体验，光标直接落在缩进后）；
  /// - 行首输入普通字符 → 塞缩进；
  /// - 行首输入 markdown 触发词（`#`/`-`/`*`/`>` 等）→ 不塞，且若回车刚塞过
  ///   的缩进会被回退删除，保证块格式快捷照常生效；
  /// - Backspace 在行首可逐个删掉全角空格（手动去缩进）。
  ///
  /// 为什么用文本插入而非纯样式：Flutter 的 RenderParagraph 不支持 CSS
  /// text-indent，任何加到 InlineSpan 的额外内容（WidgetSpan→\uFFFC、
  /// 空格字符）都会让渲染扁平文本与文档偏移不一致，导致光标错位。全角空格
  /// U+3000 在文档中与渲染中一致，光标定位正确；字数统计已排除 U+3000，
  /// hybrid 方案下落库/导出时会剥离行首全角空格，原文保持干净。
  void _handleParagraphIndent(q.DocChange change) {
    if (_indentBusy) return;
    final doc = widget.library.currentDocument;
    if (doc == null || !widget.settings.indentForNotebook(doc.notebookId)) {
      return;
    }
    final inserted = _insertedText(change);
    if (inserted == null || inserted.isEmpty) return;
    final sel = _quill.selection;
    if (!sel.isValid || !sel.isCollapsed) return;
    final beforePos = sel.baseOffset - inserted.length;
    if (beforePos < 0) return;
    final text = _quill.document.toPlainText();

    // 回车换行：给新段落自动塞缩进（Word/WPS 式，新段落哪怕当前是空行也
    // 先塞，光标直接落在缩进后，不用等输入）。已有缩进/超出文档则不塞。
    if (inserted == '\n') {
      final newLineStart = beforePos + 1;
      if (newLineStart < text.length && text[newLineStart] != '\u3000') {
        _insertIndent(newLineStart, sel.baseOffset + 2);
      }
      return;
    }

    // 输入 markdown 触发词：不缩进，且回退删除回车刚塞的缩进。
    if (_blockTriggerChars.contains(inserted[0])) {
      final lineStart = _lineStart(text, beforePos);
      if (text.startsWith('\u3000\u3000', lineStart)) {
        _removeIndent(lineStart, sel.baseOffset - 2);
      }
      return;
    }

    // 普通字符行首输入 → 塞缩进。
    final isLineStart =
        beforePos == 0 || (beforePos > 0 && text[beforePos - 1] == '\n');
    if (isLineStart && _shouldIndentLine(text, beforePos)) {
      _insertIndent(beforePos, sel.baseOffset + 2);
    }
  }

  /// [pos] 所在段落行首（`\n` 之后的字符位置）。
  static int _lineStart(String text, int pos) {
    var i = pos;
    while (i > 0 && text[i - 1] != '\n') {
      i--;
    }
    return i;
  }

  /// 该行行首是否应塞缩进：非已有全角空格、非空行、非 markdown 触发词。
  static bool _shouldIndentLine(String text, int lineStart) {
    if (lineStart < 0 || lineStart >= text.length) return false;
    if (text[lineStart] == '\u3000' || text[lineStart] == '\n') return false;
    if (_blockTriggerChars.contains(text[lineStart])) return false;
    return true;
  }

  /// 在 [pos] 插入两个全角空格，光标移到 [cursor]。
  void _insertIndent(int pos, int cursor) {
    _indentBusy = true;
    try {
      _quill.replaceText(
        pos,
        0,
        '\u3000\u3000', // 两个全角空格
        TextSelection.collapsed(offset: cursor),
      );
    } finally {
      _indentBusy = false;
    }
  }

  /// 删除 [lineStart] 处行首的两个全角空格（回车自动缩进的回退），光标到 [cursor]。
  void _removeIndent(int lineStart, int cursor) {
    _indentBusy = true;
    try {
      _quill.replaceText(
        lineStart,
        2,
        '',
        TextSelection.collapsed(offset: cursor),
      );
    } finally {
      _indentBusy = false;
    }
  }

  void _handleSlashTrigger(q.DocChange change) {
    if (_slashOverlay != null) {
      _refreshSlash();
      return;
    }
    if (change.source != q.ChangeSource.local) return;
    if (_insertedText(change) != '/') return;
    final sel = _quill.selection;
    if (!sel.isValid || !sel.isCollapsed) return;
    _slashAnchor = sel.baseOffset - 1;
    if (_slashAnchor < 0) return;
    _slashMatches = kSlashCommands;
    _slashIndex = 0;
    _openSlashOverlay();
  }

  /// 控制器任何通知（选区/文档）时校验菜单有效性并刷新过滤。
  void _onQuillChanged() {
    if (_slashOverlay != null) _refreshSlash();
    // 用户自行改动选区（点击/拖选/键入移动）后不再受「来自查找」保护。
    if (_selectionFromFind && !_selectionIsFindMatch()) {
      _selectionFromFind = false;
    }
    _typewriterScroll();
  }

  /// 当前选区是否仍是某条查找命中的精确范围（或替换后落在命中尾部的光标）。
  bool _selectionIsFindMatch() {
    if (_findMatches.isEmpty) return false;
    final sel = _quill.selection;
    if (!sel.isValid) return false;
    for (final match in _findMatches) {
      if (sel.start == match.offset && sel.end == match.end) return true;
    }
    return false;
  }

  /// 打字机滚动（跟随「焦点暗淡」联动，无独立开关）：光标所在行平滑
  /// 滚动到视口中部，写长文时视线始终跟随光标。
  ///
  /// flutter_quill 在选区变化时会自动滚动（showCaretOnScreen）把光标带到
  /// 可见位置；若直接居中会与之竞争。这里监听滚动状态：自动滚动进行中则
  /// 等其结束（isScrollingNotifier 变 false）再居中，否则 post-frame 后
  /// 居中——保证光标行居中总是最终状态。120ms easeOut 平滑跟随。
  bool _typewriterArmed = false;

  /// 上一次布局的窗口逻辑尺寸（resize 检测用；null = 尚未布局）。
  ///
  /// 窗口尺寸变化（resize / 沉浸模式进出）时 ScrollController 不会通知
  /// listeners（applyViewportDimension 只置标志），因此走 didChangeDependencies
  /// 的 MediaQuery 尺寸比对来触发重新居中。
  Size? _lastLayoutSize;

  void _typewriterScroll() {
    if (!widget.settings.settings.focusDim || _typewriterArmed) return;
    // 双重 post-frame：flutter_quill 的 showCaretOnScreen 在本帧 post-frame
    // 才启动自动滚动（animateTo），第一帧注册的第二帧回调晚于它，此时才能
    // 看到真实滚动状态——进行中则等结束再居中，未滚动则直接居中。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final pos = _scroll.position;
        if (pos.isScrollingNotifier.value) {
          _typewriterArmed = true;
          pos.isScrollingNotifier.addListener(_onTypewriterScrollStopped);
        } else {
          _typewriterScrollPostFrame();
        }
      });
    });
  }

  void _onTypewriterScrollStopped() {
    if (_scroll.position.isScrollingNotifier.value) return;
    _scroll.position.isScrollingNotifier
        .removeListener(_onTypewriterScrollStopped);
    _typewriterArmed = false;
    _typewriterScrollPostFrame();
  }

  void _typewriterScrollPostFrame() {
    final state = _editorKey.currentState;
    final scroll = _scroll;
    if (state == null || !scroll.hasClients) return;
    final sel = _quill.selection;
    if (!sel.isValid || !sel.isCollapsed) return;
    final caret = state.renderEditor.getLocalRectForCaret(
      TextPosition(offset: sel.baseOffset),
    );
    final viewportH = scroll.position.viewportDimension;
    // 用全局坐标算光标中心相对滚动视口的真实偏差：不依赖
    // getLocalRectForCaret 与滚动坐标的内部换算假设（该假设在部分布局下
    // 会让光标停在视口中心偏下，沉浸模式更明显）。
    final viewport = scroll.position.context.storageContext.findRenderObject()!
        as RenderBox;
    final caretCenterY = state.renderEditor
        .localToGlobal(Offset(caret.center.dx, caret.center.dy))
        .dy;
    final viewportTopY = viewport.localToGlobal(Offset.zero).dy;
    final delta = caretCenterY - viewportTopY - viewportH / 2;
    if (delta.abs() < 1) return;
    final target =
        (scroll.offset + delta).clamp(0.0, scroll.position.maxScrollExtent);
    scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOut,
    );
  }

  void _onEditorScrolled() {
    if (_slashOverlay != null) _positionSlash();
    _updateOutlineActive();
  }

  void _refreshSlash() {
    final sel = _quill.selection;
    if (!sel.isValid || !sel.isCollapsed) return _closeSlash();
    final caret = sel.baseOffset;
    final plain = _quill.document.toPlainText();
    if (_slashAnchor < 0 ||
        _slashAnchor >= plain.length ||
        plain[_slashAnchor] != '/' ||
        caret <= _slashAnchor) {
      return _closeSlash();
    }
    final query = plain.substring(
      _slashAnchor + 1,
      math.min(caret, plain.length),
    );
    if (query.contains('\n') || query.length > 16) return _closeSlash();
    // 无匹配不再直接关菜单（闪烁）：保留菜单显示「无结果」空态，删字有
    // 匹配后自然恢复（ui-editor.md §斜杠菜单）。
    final matches = filterSlashCommands(query);
    _slashMatches = matches;
    if (matches.isEmpty) {
      _slashIndex = -1; // 空态无选中项
    } else if (_slashIndex < 0 || _slashIndex >= matches.length) {
      _slashIndex = 0;
    }
    _slashOverlay?.markNeedsBuild();
    _positionSlash();
  }

  void _openSlashOverlay() {
    // 首帧防闪跳：挂载前同步预估位置。触发时「/」刚插入，锚点（/ 之前）
    // 的文本未变，当前渲染树的 caret rect 即准确；渲染树未就绪（极端时机）
    // 时返回 false，菜单首帧以透明占位、post-frame 定位后再显示。
    _slashPositionReady = _updateSlashPosition();
    _slashOverlay = OverlayEntry(
      builder: (context) => Stack(
        children: [
          // 透明监听层：点击任意处关闭菜单，且不拦截下层交互。
          Positioned.fill(
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (_) => _closeSlash(),
            ),
          ),
          Positioned(
            left: _slashPosition.dx,
            top: _slashPosition.dy,
            // 位置未就绪时透明占位，避免首帧画在 (0,0) 或旧位置闪跳。
            child: Opacity(
              opacity: _slashPositionReady ? 1 : 0,
              child: _OverlayEntrance(
                child: SlashMenuPanel(
                  commands: _slashMatches,
                  selectedIndex: _slashIndex,
                  onSelect: _applySlash,
                  onHover: (i) {
                    if (_slashIndex == i) return;
                    _slashIndex = i;
                    _slashOverlay?.markNeedsBuild();
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
    Overlay.of(context).insert(_slashOverlay!);
    HardwareKeyboard.instance.addHandler(_onSlashKey);
    _slashKeyHandlerAdded = true;
    _positionSlash();
  }

  /// 菜单锚定光标下缘；触底翻转到上缘（Notion 行为）。
  ///
  /// 同步计算并落到 [_slashPosition]；渲染树未完成布局（getLocalRectForCaret
  /// 抛错）时返回 false，交由 [_positionSlash] 的 post-frame 重算。
  bool _updateSlashPosition() {
    if (!mounted) return false;
    final editorState = _editorKey.currentState;
    if (editorState == null) return false;
    final render = editorState.renderEditor;
    if (!render.attached) return false;
    try {
      final caret = render.getLocalRectForCaret(
        TextPosition(offset: _slashAnchor),
      );
      final bottomLeft = render.localToGlobal(caret.bottomLeft);
      final topLeft = render.localToGlobal(caret.topLeft);
      final screen = MediaQuery.sizeOf(context);
      // 无匹配时保留「无结果」空态行，占一行高度参与翻转判定。
      final rows = _slashMatches.isEmpty ? 1 : _slashMatches.length;
      final menuHeight = math.min(
        SlashMenuPanel.maxHeight,
        rows * SlashMenuPanel.itemHeight + 34,
      );
      var pos = Offset(bottomLeft.dx, bottomLeft.dy + 6);
      if (pos.dy + menuHeight > screen.height - 12) {
        pos = Offset(topLeft.dx, topLeft.dy - menuHeight - 6);
      }
      pos = Offset(
        pos.dx.clamp(
          8.0,
          math.max(8.0, screen.width - SlashMenuPanel.width - 8),
        ),
        math.max(8.0, pos.dy),
      );
      if ((pos - _slashPosition).distance > 0.5 || !_slashPositionReady) {
        _slashPosition = pos;
        _slashOverlay?.markNeedsBuild();
      }
      return true;
    } catch (_) {
      return false; // 渲染树尚未完成布局，稍后 post-frame 再算。
    }
  }

  /// 菜单开启后每帧校正位置（过滤/滚动触达时同样调用）。
  void _positionSlash() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _slashOverlay == null) return;
      if (!_updateSlashPosition()) return;
      if (!_slashPositionReady) {
        _slashPositionReady = true;
        _slashOverlay?.markNeedsBuild();
      }
    });
  }

  /// 菜单开启时接管 ↑↓/Enter/Esc（先于编辑器焦点系统分发）。
  bool _onSlashKey(KeyEvent event) {
    if (_slashOverlay == null || event is KeyUpEvent) return false;
    final key = event.logicalKey;
    final hasSelection =
        _slashMatches.isNotEmpty && _slashIndex >= 0;
    if (key == LogicalKeyboardKey.arrowDown) {
      // 空态（无结果）时吃掉按键但不移动，避免选区掉进 -1。
      if (hasSelection) {
        _slashIndex = (_slashIndex + 1) % _slashMatches.length;
        _slashOverlay!.markNeedsBuild();
      }
      return true;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      if (hasSelection) {
        _slashIndex =
            (_slashIndex - 1 + _slashMatches.length) % _slashMatches.length;
        _slashOverlay!.markNeedsBuild();
      }
      return true;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      // 空态（无结果）时放行 Enter 换行，菜单随查询失效自动关闭。
      if (!hasSelection) return false;
      _applySlash(_slashMatches[_slashIndex]);
      return true;
    }
    if (key == LogicalKeyboardKey.tab) {
      if (hasSelection) _applySlash(_slashMatches[_slashIndex]);
      return true;
    }
    if (key == LogicalKeyboardKey.escape) {
      _closeSlash();
      return true;
    }
    return false;
  }

  /// 切换块级标题：已是该级 → 转回正文，否则应用（header 不可自动反选）。
  void _toggleHeader(int level) {
    final current = _quill.getSelectionStyle().attributes['header']?.value;
    if (current == level) {
      _quill.formatSelection(q.Attribute.clone(q.Attribute.header, null));
      return;
    }
    _quill.formatSelection(
      switch (level) {
        1 => q.Attribute.h1,
        2 => q.Attribute.h2,
        _ => q.Attribute.h3,
      },
    );
  }

  void _applySlash(SlashCommand cmd) {
    final anchor = _slashAnchor;
    final caret = _quill.selection.baseOffset;
    _closeSlash();
    if (anchor < 0) return;
    // 删除「/query」触发文本，再对所在行应用块格式。
    final end = math.max(caret, anchor + 1);
    _quill.replaceText(
      anchor,
      end - anchor,
      '',
      TextSelection.collapsed(offset: anchor),
    );
    switch (cmd.id) {
      case 'text':
        for (final attr in <q.Attribute<dynamic>>[
          q.Attribute.header,
          q.Attribute.list,
          q.Attribute.blockQuote,
          q.Attribute.codeBlock,
        ]) {
          _quill.formatSelection(q.Attribute.clone(attr, null));
        }
      case 'h1':
        _toggleHeader(1);
      case 'h2':
        _toggleHeader(2);
      case 'h3':
        _toggleHeader(3);
      case 'bullet':
        _quill.formatSelection(q.Attribute.ul);
      case 'ordered':
        _quill.formatSelection(q.Attribute.ol);
      case 'todo':
        _quill.formatSelection(q.Attribute.unchecked);
      case 'quote':
        _quill.formatSelection(q.Attribute.blockQuote);
      case 'code':
        _quill.formatSelection(q.Attribute.codeBlock);
    }
    _focusNode.requestFocus();
  }

  void _closeSlash() {
    if (_slashKeyHandlerAdded) {
      HardwareKeyboard.instance.removeHandler(_onSlashKey);
      _slashKeyHandlerAdded = false;
    }
    final entry = _slashOverlay;
    _slashOverlay = null;
    _slashAnchor = -1;
    _slashPositionReady = false;
    if (entry != null) {
      entry
        ..remove()
        ..dispose();
    }
  }

  // ── 大纲面板 ──────────────────────────────────────────────

  void _refreshOutline() {
    if (!mounted) return;
    final entries = extractOutline(_quill.document.toDelta().toJson());
    if (entries.toString() == _outlineEntries.toString()) {
      _updateOutlineActive();
      return;
    }
    setState(() {
      _outlineEntries = entries;
      _outlineActive = _outlineActive.clamp(-1, entries.length - 1).toInt();
    });
    _updateOutlineActive();
  }

  /// 跟随高亮：视口上 1/3 线以上最近的标题（滚动/光标移动触发）。
  void _updateOutlineActive() {
    if (_outlineEntries.isEmpty) {
      if (_outlineActive != -1) setState(() => _outlineActive = -1);
      return;
    }
    if (!_scroll.hasClients) return;
    final render = _editorKey.currentState?.renderEditor;
    if (render == null || !render.attached) return;
    final threshold =
        _scroll.offset + _scroll.position.viewportDimension / 3;
    var active = 0;
    for (var i = 0; i < _outlineEntries.length; i++) {
      final rect = render.getLocalRectForCaret(
        TextPosition(offset: _outlineEntries[i].offset),
      );
      if (rect.top <= threshold) {
        active = i;
      } else {
        break;
      }
    }
    if (active != _outlineActive) setState(() => _outlineActive = active);
  }

  /// 点击跳转：光标至标题行首，标题滚动到视口上 1/3 处。
  void _jumpToOutline(OutlineEntry entry) {
    final length = _quill.document.length;
    final offset = entry.offset.clamp(0, math.max(0, length - 1)).toInt();
    _quill.updateSelection(
      TextSelection.collapsed(offset: offset),
      q.ChangeSource.local,
    );
    _revealOffset(offset);
    _focusNode.requestFocus();
    setState(() => _outlineHoverVisible = false);
  }

  /// 把 [offset] 所在行滚动到视口上 1/3 处。
  void _revealOffset(int offset) {
    if (!_scroll.hasClients) return;
    final render = _editorKey.currentState?.renderEditor;
    if (render == null || !render.attached) return;
    final rect = render.getLocalRectForCaret(TextPosition(offset: offset));
    final target = (rect.top - _scroll.position.viewportDimension / 3).clamp(
      0.0,
      _scroll.position.maxScrollExtent,
    );
    _scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOutCubic,
    );
  }

  Future<void> _toggleOutline() async {
    final next = !widget.settings.outlineOpen;
    setState(() => _outlineHoverVisible = false);
    await widget.settings.setOutlineOpen(next);
    if (mounted) setState(() {});
  }

  // ── 焦点暗淡 ──────────────────────────────────────────────

  /// 切换「暗淡非当前行」：写入 settings（持久化），编辑区随之挂载/卸载蒙层。
  Future<void> _toggleFocusDim() async {
    final next = !widget.settings.settings.focusDim;
    await widget.settings.update(
      widget.settings.settings.copyWith(focusDim: next),
    );
  }

  // ── 章节备注 ──────────────────────────────────────────────

  Future<void> _toggleNotes() async {
    final next = !widget.settings.notesOpen;
    await widget.settings.setNotesOpen(next);
    if (mounted) setState(() {});
  }

  /// 备注防抖保存。
  final Debouncer _notesDebounce = Debouncer(const Duration(milliseconds: 800));

  void _onNotesChanged(String notes) {
    final doc = widget.library.currentDocument;
    if (doc == null) return;
    _notesDebounce.schedule(() async {
      await widget.library.setDocumentNotes(doc.id, notes);
    });
  }

  // ── 查找/替换（当前文档范围）──────────────────────────────

  void _onFindTick() {
    if (widget.library.currentDocument != null) _openFind();
  }

  void _openFind() {
    // 有选中文本时带入作为初始查询（惯例行为）。
    final sel = _quill.selection;
    String initial = _findQuery;
    if (sel.isValid && !sel.isCollapsed) {
      final selected = _quill.document
          .toPlainText()
          .substring(sel.start, math.min(sel.end, sel.start + 64));
      if (!selected.contains('\n') && selected.trim().isNotEmpty) {
        initial = selected;
      }
    }
    if (_findOpen) {
      _findBarKey.currentState?.focusQuery();
      return;
    }
    setState(() {
      _findOpen = true;
      _findQuery = initial;
    });
    if (initial.isNotEmpty) _recomputeMatches(select: true);
  }

  void _closeFind({bool refocusEditor = true}) {
    if (!_findOpen) return;
    _findRecomputeDebounce.cancel();
    setState(() {
      _findOpen = false;
      _findMatches = const [];
      _findIndex = -1;
      // 关闭查找条后选区不再受「来自查找」保护（正常折叠语义恢复）。
      _selectionFromFind = false;
    });
    if (refocusEditor) _focusNode.requestFocus();
  }

  void _onFindQueryChanged(String query) {
    _findQuery = query;
    _recomputeMatches(select: true);
  }

  /// 重算匹配。[select] 时选中当前匹配并滚动定位；
  /// 文档编辑触发的重算只刷新计数，不打断输入。
  void _recomputeMatches({required bool select}) {
    final plain = _quill.document.toPlainText();
    final matches = findMatches(plain, _findQuery);
    // 尽量停留在原激活匹配附近。
    final anchor = _findIndex >= 0 && _findIndex < _findMatches.length
        ? _findMatches[_findIndex].offset
        : (_quill.selection.isValid ? _quill.selection.start : 0);
    final index = nextMatchIndex(matches, anchor);
    setState(() {
      _findMatches = matches;
      _findIndex = index;
    });
    if (select && index >= 0) _selectMatch(index);
  }

  void _selectMatch(int index) {
    if (index < 0 || index >= _findMatches.length) return;
    final match = _findMatches[index];
    setState(() => _findIndex = index);
    _selectionFromFind = true; // Esc 收起时保住该视觉锚点（_onDismissToolbar）
    _quill.updateSelection(
      TextSelection(baseOffset: match.offset, extentOffset: match.end),
      q.ChangeSource.local,
    );
    _revealOffset(match.offset);
  }

  void _findNext() {
    if (_findMatches.isEmpty) return;
    _selectMatch((_findIndex + 1) % _findMatches.length);
  }

  void _findPrev() {
    if (_findMatches.isEmpty) return;
    _selectMatch(
      (_findIndex - 1 + _findMatches.length) % _findMatches.length,
    );
  }

  void _replaceCurrent(String replacement) {
    if (_findIndex < 0 || _findIndex >= _findMatches.length) return;
    final match = _findMatches[_findIndex];
    _replaceMatch(match, replacement);
    // 文档变更监听已刷新匹配；定位到下一个（偏移承接替换后文本）。
    final matches = findMatches(_quill.document.toPlainText(), _findQuery);
    final index = nextMatchIndex(matches, match.offset + replacement.length);
    setState(() {
      _findMatches = matches;
      _findIndex = index;
    });
    if (index >= 0) _selectMatch(index);
  }

  /// 把单个命中替换为 [replacement]（光标落在替换文本之后）。
  ///
  /// 程序化替换须置 [_bracketBusy] 绕过选区包裹拦截（见
  /// _wrapSelectionOnReplaceText）：替换文本恰为单个括号字符时不应被
  /// 改写为包裹。
  void _replaceMatch(FindMatch match, String replacement) {
    _bracketBusy = true;
    try {
      _quill.replaceText(
        match.offset,
        match.length,
        replacement,
        TextSelection.collapsed(offset: match.offset + replacement.length),
      );
    } finally {
      _bracketBusy = false;
    }
  }

  void _replaceAll(String replacement) {
    final matches = List.of(_findMatches);
    if (matches.isEmpty) return;
    // 从后往前替换，前面的偏移不受影响。
    for (final match in matches.reversed) {
      _replaceMatch(match, replacement);
    }
    setState(() {
      _findMatches = const [];
      _findIndex = -1;
    });
    showZzToast(context, '已替换 ${matches.length} 处');
  }

  // ── 链接 ──────────────────────────────────────────────────

  static String _normalizeUrl(String url) =>
      url.contains('://') || url.startsWith('mailto:') ? url : 'https://$url';

  /// 清除格式：移除选区（或光标处）的行内样式与块级样式，回到正文。
  void _clearFormat() {
    for (final attr in <q.Attribute<dynamic>>[
      q.Attribute.bold,
      q.Attribute.italic,
      q.Attribute.underline,
      q.Attribute.strikeThrough,
      q.Attribute.inlineCode,
      q.Attribute.link,
      q.Attribute.header,
      q.Attribute.list,
      q.Attribute.blockQuote,
      q.Attribute.codeBlock,
    ]) {
      _quill.formatSelection(q.Attribute.clone(attr, null));
    }
  }

  Future<void> _promptLink() async {
    final current =
        _quill.getSelectionStyle().attributes['link']?.value as String? ?? '';
    final input = TextEditingController(text: current);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('链接'),
        content: SizedBox(
          width: 380,
          child: ZzTextField(
            controller: input,
            hint: 'https://…',
            autofocus: true,
            onSubmitted: (v) => Navigator.of(ctx).pop(v.trim()),
          ),
        ),
        actions: [
          if (current.isNotEmpty)
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(''),
              child: const Text('移除链接'),
            ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(null),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(input.text.trim()),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (result != null) {
      if (result.isEmpty) {
        _quill.formatSelection(q.Attribute.clone(q.Attribute.link, null));
      } else {
        _quill.formatSelection(q.LinkAttribute(_normalizeUrl(result)));
      }
    }
    input.dispose();
  }

  // ── 构建 ──────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final s = widget.settings.settings;
    final colors = Theme.of(context).colorScheme;
    final focusMode = widget.focusMode;
    final meta = isMacOS;
    final doc = widget.library.currentDocument;
    final goal = widget.settings.goalForNotebook(doc?.notebookId);
    final notebookName = doc == null
        ? null
        : widget.library.notebooks
              .where((nb) => nb.id == doc.notebookId)
              .map((nb) => nb.name)
              .firstOrNull;
    return Shortcuts(
      shortcuts: {
        // Ctrl/Cmd+S 立即保存（ui-editor.md Interactions）。
        SingleActivator(LogicalKeyboardKey.keyS, meta: meta, control: !meta):
            _SaveIntent(),
        // Ctrl/Cmd+F 查找/替换（当前文档）。
        SingleActivator(LogicalKeyboardKey.keyF, meta: meta, control: !meta):
            _FindIntent(),
        // Ctrl/Cmd+K 链接（编辑器内）。
        SingleActivator(LogicalKeyboardKey.keyK, meta: meta, control: !meta):
            _LinkIntent(),
      },
      child: Actions(
        actions: {
          _SaveIntent: CallbackAction(
            onInvoke: (_) {
              _saveNow();
              return true;
            },
          ),
          _FindIntent: CallbackAction(
            onInvoke: (_) {
              if (doc != null) _openFind();
              return true;
            },
          ),
          _LinkIntent: CallbackAction(
            onInvoke: (_) {
              _promptLink();
              return true;
            },
          ),
        },
        child: Column(
          children: [
            if (widget.library.pendingDeletion != null)
              _DeleteBar(
                request: widget.library.pendingDeletion!,
                onCancel: widget.library.cancelDelete,
                onConfirm: widget.library.confirmDelete,
              ),
            // 沉浸模式 chrome 显隐过渡：150ms fade + 轻位移 + 高度渐变，
            // 不再卸挂/挂载硬切（design.md §5.4 动效规范）。
            _ChromeTransition(
              visible: !focusMode,
              dy: -4,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _EditorHeader(
                    title: doc?.title ?? '',
                    notebookName: notebookName,
                    onRename: doc == null
                        ? null
                        : (name) async {
                            try {
                              await widget.library.renameDocument(doc.id, name);
                              await widget.logger?.info(
                                'document.renamed',
                                data: {'documentId': doc.id},
                              );
                            } catch (error, stackTrace) {
                              await widget.logger?.error(
                                'document.rename.failed',
                                error,
                                stackTrace,
                                data: {'documentId': doc.id},
                              );
                              rethrow;
                            }
                          },
                    validateTitle: doc == null
                        ? null
                        : (name) {
                            if (name.contains('/') || name.contains('\\')) {
                              return '标题不能包含 / 或 \\';
                            }
                            final duplicate = widget.library
                                .documentsOf(doc.notebookId)
                                .any(
                                  (candidate) =>
                                      candidate.id != doc.id &&
                                      candidate.title == name,
                                );
                            return duplicate ? '同名章节已存在' : null;
                          },
                    onToggleFocusMode: widget.onToggleFocusMode,
                    onOpenFind: doc == null ? null : _openFind,
                    onShowHistory: doc == null || widget.snapshots == null
                        ? null
                        : _showHistory,
                    outlineOpen: widget.settings.outlineOpen,
                    onToggleOutline: doc == null ? null : _toggleOutline,
                    notesOpen: widget.settings.notesOpen,
                    onToggleNotes: doc == null ? null : _toggleNotes,
                    focusDim: s.focusDim,
                    onToggleFocusDim: _toggleFocusDim,
                    sidebarVisible: widget.sidebarVisible,
                    onToggleSidebar: widget.onToggleSidebar,
                  ),
                  // 常驻格式工具栏：字体样式始终可见，不随选区隐藏。
                  _FormatToolbar(
                    quill: _quill,
                    onLink: _promptLink,
                    onClear: _clearFormat,
                  ),
                ],
              ),
            ),
            if (_pendingRecover != null)
              _RecoveryBar(
                entry: _pendingRecover!,
                onRestore: _restoreRecovery,
                onDismiss: _dismissRecovery,
              ),
            Expanded(
              child: ColoredBox(
                color: Theme.of(context).scaffoldBackgroundColor,
                child: FocusView(
                  focusMode: focusMode,
                  onExit: widget.onToggleFocusMode,
                  liveWords: widget.library.liveWords,
                  fallbackWords: doc?.words ?? 0,
                  todayDelta: widget.library.todayDelta,
                  dailyGoal: goal.words,
                  goalEnabled: goal.enabled,
                  child: _buildEditorArea(s, colors),
                ),
              ),
            ),
            // 状态栏：沉浸模式退出/进入同套 150ms 过渡（从下方 4px 浮入）。
            _ChromeTransition(
              visible: !focusMode,
              dy: 4,
              child: StatusBar(
                library: widget.library,
                settings: widget.settings,
                onRetrySave: _saveNow,
                backup: widget.backup,
                onOpenSettings: widget.onOpenSettings,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEditorArea(m.Settings s, ColorScheme colors) {
    final doc = widget.library.currentDocument;
    final hasDoc = doc != null;
    final focusMode = widget.focusMode;
    final editor = Theme(
      // flutter_quill 会把 macOS 当作 iOS 绘制带偏移的圆角光标。
      // 桌面端强制使用 Material 光标：2px、无偏移、accent 色。
      data: Theme.of(context).copyWith(
        platform: isDesktopPlatform
            ? TargetPlatform.windows
            : Theme.of(context).platform,
      ),
      // 沉浸模式进出：编辑区内边距 8↔88/160 硬切会让正文瞬跳，
      // 用 TweenAnimationBuilder 驱动 padding 值 150ms ease-out 过渡。
      child: TweenAnimationBuilder<EdgeInsets>(
        tween: Tween(
          end: EdgeInsets.fromLTRB(
            24,
            focusMode ? 88 : 8,
            24,
            focusMode ? 88 : 160,
          ),
        ),
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOut,
        builder: (context, padding, _) => q.QuillEditor(
          controller: _quill,
          focusNode: _focusNode,
          scrollController: _scroll,
          config: q.QuillEditorConfig(
            editorKey: _editorKey,
            placeholder: hasDoc ? '输入 / 唤起命令，或直接开始写…' : null,
            autoFocus: false,
            expands: true,
            scrollable: true,
            padding: padding,
            customStyles: _buildStyles(s),
            textSelectionThemeData: TextSelectionThemeData(
              cursorColor: colors.primary,
              selectionColor: colors.primary.withValues(alpha: 0.22),
              selectionHandleColor: colors.primary,
            ),
            paintCursorAboveText: false,
            characterShortcutEvents: q.standardCharactersShortcutEvents,
            spaceShortcutEvents: _spaceShortcuts,
            // 拦截 flutter_quill 内置的 Cmd/Ctrl+F（其 OpenSearchIntent 会弹
            // 未接本地化的空白搜索对话框 = 白蒙层），改走应用自己的查找/替换条。
            // 内置 Cmd/Ctrl+K（QuillEditorApplyLinkIntent）同理必须接管：其
            // 弹窗 build 时调 context.loc，而本仓未注册 flutter_quill 本地化
            // delegate，按下必抛异常。customShortcuts 在 quill 合并快捷键时
            // 优先于默认值，因此内置搜索框/链接弹窗都不会触发；_FindIntent/
            // _LinkIntent 交由外层 Actions 处理（与编辑器外层 Shortcuts 一致）。
            customShortcuts: {
              SingleActivator(
                LogicalKeyboardKey.keyF,
                meta: isMacOS,
                control: !isMacOS,
              ): _FindIntent(),
              SingleActivator(
                LogicalKeyboardKey.keyK,
                meta: isMacOS,
                control: !isMacOS,
              ): _LinkIntent(),
            },
            // 桌面点击菜单/侧栏不丢编辑焦点（Notion 行为）；移动端收起键盘。
            onTapOutside: (event, focusNode) {
              if (!isDesktopPlatform) focusNode.unfocus();
            },
            // Quill 负责选区锚点和安全区域翻转：桌面贴近鼠标完成选取的
            // 位置，移动端贴近实际选段，避免工具栏固定在页面顶部。
            enableSelectionToolbar: !focusMode,
            contextMenuBuilder: focusMode
                ? null
                : (context, rawEditorState) => _SelectionToolbarMenu(
                    anchors: rawEditorState.contextMenuAnchors,
                    buttonItems: rawEditorState.contextMenuButtonItems,
                    child: _FloatingToolbar(quill: _quill, onLink: _promptLink),
                  ),
          ),
        ),
      ),
    );
    final windowWidth = MediaQuery.sizeOf(context).width;
    // 常驻面板：展开 + 非沉浸 + 窗口足够宽；否则（桌面）右缘热区悬浮。
    final showDockedOutline =
        hasDoc &&
        !focusMode &&
        widget.settings.outlineOpen &&
        windowWidth >= _outlineMinWindowWidth;
    final showDockedNotes =
        hasDoc &&
        !focusMode &&
        widget.settings.notesOpen &&
        windowWidth >= _outlineMinWindowWidth;
    final hoverOutlineAvailable =
        hasDoc && isDesktopPlatform && !showDockedOutline;
    final appColors = appColorsOf(context);
    final editorStack = Stack(
      children: [
        Positioned.fill(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: _maxContentWidth),
              // 焦点暗淡：编辑器 + 上/下暗带 overlay（ui-editor.md §焦点暗淡）。
              child: s.focusDim && hasDoc
                  ? _FocusDimStack(
                      stackKey: _dimStackKey,
                      editorKey: _editorKey,
                      controller: _quill,
                      scrollController: _scroll,
                      dimColor: Theme.of(
                        context,
                      ).scaffoldBackgroundColor.withValues(alpha: 0.6),
                      child: editor,
                    )
                  : editor,
            ),
          ),
        ),
        // 未选择文档：编辑器保持挂载（占位空态），上面盖引导提示。
        if (!hasDoc)
          Positioned.fill(
            child: IgnorePointer(
              child: ColoredBox(
                color: Theme.of(context).scaffoldBackgroundColor,
                child: _NoDocumentHint(colors: colors),
              ),
            ),
          ),
        // 查找/替换条：编辑区右上角浮层（100ms fade + 轻位移入场，退场瞬时）。
        if (_findOpen && hasDoc && !focusMode)
          Positioned(
            top: 10,
            right: 14,
            child: EscapeFocus(
              onEscape: _closeFind,
              child: _OverlayEntrance(
                dy: -4,
                child: FindBar(
                  key: _findBarKey,
                  initialQuery: _findQuery,
                  matchCount: _findMatches.length,
                  currentIndex: _findIndex,
                  onQueryChanged: _onFindQueryChanged,
                  onNext: _findNext,
                  onPrev: _findPrev,
                  onReplace: _replaceCurrent,
                  onReplaceAll: _replaceAll,
                  onClose: _closeFind,
                ),
              ),
            ),
          ),
        // 沉浸模式（桌面）：顶部浮出精简悬浮工具栏（前置退出按钮 + 核心格式）。
        // Android 走 FocusView 的顶部热区 + 系统返回，不叠加此条。
        if (focusMode && hasDoc && !isAndroidPlatform)
          Positioned(
            top: 16,
            left: 0,
            right: 0,
            child: _OverlayEntrance(
              dy: -6,
              child: _FocusToolbar(
                quill: _quill,
                onLink: _promptLink,
                onExit: widget.onToggleFocusMode,
              ),
            ),
          ),
        // 收起态右缘 8px 热区：hover 唤出大纲浮层（不拦截编辑区滚动）。
        if (hoverOutlineAvailable && !_outlineHoverVisible)
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            width: 8,
            child: MouseRegion(
              opaque: false,
              onEnter: (_) => setState(() => _outlineHoverVisible = true),
            ),
          ),
        if (hoverOutlineAvailable && _outlineHoverVisible)
          Positioned(
            right: 0,
            top: 8,
            bottom: 8,
            child: MouseRegion(
              onExit: (_) => setState(() => _outlineHoverVisible = false),
              // 悬浮层 100ms fade + 轻位移入场（退场瞬时移除）。
              child: _OverlayEntrance(
                dy: 6,
                child: GlassSurface(
                  radius: 8,
                  shadow: true,
                  color: appColors.surfaceRaised,
                  border: Border.all(color: colors.outline),
                  child: OutlinePanel(
                    entries: _outlineEntries,
                    activeIndex: _outlineActive,
                    onJump: _jumpToOutline,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: editorStack),
        if (showDockedOutline)
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border(left: BorderSide(color: colors.outline)),
            ),
            child: OutlinePanel(
              entries: _outlineEntries,
              activeIndex: _outlineActive,
              onJump: _jumpToOutline,
            ),
          ),
        if (showDockedNotes)
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border(left: BorderSide(color: colors.outline)),
            ),
            child: NotesPanel(
              notes: doc.notes,
              onChanged: _onNotesChanged,
            ),
          ),
      ],
    );
  }

  /// 编辑器样式：设置字号/行距/字体 + Notion 式块排版
  /// （标题阶梯留白、引用竖线、代码块底色、行内代码红字）。
  q.DefaultStyles _buildStyles(m.Settings s) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    final base = TextStyle(
      fontSize: s.fontSize,
      height: s.lineHeight,
      color: colors.onSurface,
      letterSpacing: -0.12,
      fontFamily: s.fontFamily.isEmpty ? null : s.fontFamily,
      decoration: TextDecoration.none,
    );
    TextStyle header(double size) => base.copyWith(
      fontSize: size,
      height: 1.25,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.45,
    );
    final mono = base.copyWith(
      fontSize: s.fontSize - 1.5,
      height: 1.55,
      letterSpacing: 0,
      fontFamily: 'Menlo',
      fontFamilyFallback: const ['Consolas', 'monospace'],
    );
    q.DefaultTextBlockStyle block(
      TextStyle style, {
      q.VerticalSpacing spacing = const q.VerticalSpacing(3, 3),
    }) => q.DefaultTextBlockStyle(
      style,
      const q.HorizontalSpacing(0, 0),
      spacing,
      const q.VerticalSpacing(0, 0),
      const BoxDecoration(),
    );
    return q.DefaultStyles(
      paragraph: block(base),
      placeHolder: block(base.copyWith(color: appColors.textTertiary)),
      h1: block(header(30), spacing: const q.VerticalSpacing(24, 6)),
      h2: block(header(24), spacing: const q.VerticalSpacing(18, 5)),
      h3: block(header(20), spacing: const q.VerticalSpacing(14, 4)),
      lists: q.DefaultListBlockStyle(
        base,
        const q.HorizontalSpacing(0, 0),
        const q.VerticalSpacing(3, 3),
        const q.VerticalSpacing(0, 0),
        null,
        null,
      ),
      quote: q.DefaultTextBlockStyle(
        base,
        const q.HorizontalSpacing(14, 0),
        const q.VerticalSpacing(6, 6),
        const q.VerticalSpacing(0, 0),
        BoxDecoration(
          border: Border(
            left: BorderSide(
              color: colors.onSurface.withValues(alpha: 0.8),
              width: 3,
            ),
          ),
        ),
      ),
      code: q.DefaultTextBlockStyle(
        mono,
        const q.HorizontalSpacing(0, 0),
        const q.VerticalSpacing(8, 8),
        const q.VerticalSpacing(0, 0),
        BoxDecoration(
          color: appColors.callout,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: colors.outline),
        ),
      ),
      inlineCode: q.InlineCodeStyle(
        style: mono.copyWith(
          fontSize: s.fontSize - 2,
          color: const Color(0xFFEB5757),
        ),
        backgroundColor: appColors.callout,
        radius: const Radius.circular(4),
      ),
    );
  }
}

/// 保存意图（Ctrl/Cmd+S）。
class _SaveIntent extends Intent {
  const _SaveIntent();
}

/// 查找意图（Ctrl/Cmd+F）。
class _FindIntent extends Intent {
  const _FindIntent();
}

/// 链接意图（Ctrl/Cmd+K）：接管 flutter_quill 内置的
/// QuillEditorApplyLinkIntent（其弹窗依赖未注册的本地化 delegate，必抛）。
class _LinkIntent extends Intent {
  const _LinkIntent();
}

/// chrome 显隐过渡（沉浸模式进出）：150ms fade + 轻位移 + 高度渐变，
/// 替代卸挂/挂载硬切（design.md §5.4：100-150ms ease-out，无弹跳）。
class _ChromeTransition extends StatelessWidget {
  const _ChromeTransition({
    required this.visible,
    required this.child,
    this.dy = 0,
  });

  final bool visible;
  final Widget child;

  /// 位移方向（px）：顶栏为负（向上收起），状态栏为正（向下收起）。
  final double dy;

  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
      alignment: dy < 0 ? Alignment.bottomCenter : Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 150),
        switchInCurve: Curves.easeOut,
        switchOutCurve: Curves.easeOut,
        // 子树常驻同一树位（仅换 key），避免深层 state 因换树位丢失。
        layoutBuilder: (currentChild, previousChildren) => Stack(
          alignment: Alignment.topCenter,
          children: [...previousChildren, ?currentChild],
        ),
        transitionBuilder: (child, animation) => AnimatedBuilder(
          animation: animation,
          builder: (context, _) => Opacity(
            opacity: animation.value,
            child: Transform.translate(
              offset: Offset(0, dy * (1 - animation.value)),
              child: child,
            ),
          ),
        ),
        child: KeyedSubtree(
          key: ValueKey(visible),
          child: visible ? child : const SizedBox(width: double.infinity),
        ),
      ),
    );
  }
}

/// 浮层入场过渡：100ms fade + 轻位移；退场由父级瞬时移除（无退场动画）。
/// 用于斜杠菜单、查找条、大纲悬浮层、沉浸悬浮工具栏（安静克制，§5.4）。
class _OverlayEntrance extends StatelessWidget {
  const _OverlayEntrance({required this.child, this.dy = 4});

  final Widget child;

  /// 入场位移（px），正值从下往上浮入。
  final double dy;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 100),
      curve: Curves.easeOut,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, dy * (1 - t)),
          child: child,
        ),
      ),
      child: child,
    );
  }
}

/// 未选择文档的引导空态（编辑器区中央）。
class _NoDocumentHint extends StatelessWidget {
  const _NoDocumentHint({required this.colors});

  final ColorScheme colors;

  @override
  Widget build(BuildContext context) {
    final appColors = appColorsOf(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.edit_note, size: 44, color: appColors.textTertiary),
          const SizedBox(height: 10),
          Text(
            '在左侧选择或新建一篇文档，开始写作',
            style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

/// 顶栏：轻量 breadcrumb（笔记本 / 文档）+ 页面操作。
class _EditorHeader extends StatelessWidget {
  const _EditorHeader({
    required this.title,
    required this.notebookName,
    required this.onRename,
    required this.validateTitle,
    required this.onToggleFocusMode,
    this.onOpenFind,
    this.onShowHistory,
    this.outlineOpen = false,
    this.onToggleOutline,
    this.notesOpen = false,
    this.onToggleNotes,
    this.focusDim = false,
    this.onToggleFocusDim,
    this.sidebarVisible = false,
    this.onToggleSidebar,
  });

  final String title;
  final String? notebookName;
  final Future<void> Function(String name)? onRename;
  final String? Function(String name)? validateTitle;
  final VoidCallback onToggleFocusMode;
  final VoidCallback? onOpenFind;
  final VoidCallback? onShowHistory;
  final bool outlineOpen;
  final VoidCallback? onToggleOutline;
  final bool notesOpen;
  final VoidCallback? onToggleNotes;

  /// 焦点暗淡开关状态（active 态高亮）。
  final bool focusDim;
  final VoidCallback? onToggleFocusDim;

  /// 侧边栏可见状态与切换回调（null = 未接线，不显示按钮）。
  final bool sidebarVisible;
  final VoidCallback? onToggleSidebar;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    return GlassSurface(
      color: Theme.of(context).scaffoldBackgroundColor,
      border: Border(bottom: BorderSide(color: colors.outline)),
      child: SizedBox(
        height: 46,
        child: Row(
          children: [
            // 侧边栏切换按钮：桌面显隐切换，Android 打开 Drawer（ui-shell.md
            // Interactions）。tooltip 带快捷键提示，兼顾「快捷键 + 可见入口」。
            if (onToggleSidebar != null) ...[
              const SizedBox(width: 6),
              ZzIconButton(
                size: 16,
                onPressed: onToggleSidebar!,
                tooltip: isDesktopPlatform
                    ? (sidebarVisible
                          ? '收起侧边栏 (${isMacOS ? '⌘' : 'Ctrl'}+B)'
                          : '展开侧边栏 (${isMacOS ? '⌘' : 'Ctrl'}+B)')
                    : '打开侧边栏',
                icon: Icons.menu,
                active: sidebarVisible && isDesktopPlatform,
              ),
              const SizedBox(width: 10),
            ] else
              const SizedBox(width: 18),
            Icon(
              Icons.description_outlined,
              size: 16,
              color: appColors.textTertiary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: title.isEmpty
                  ? Text(
                      '未选择文档',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: appColors.textTertiary,
                      ),
                    )
                  : Row(
                      children: [
                        if (notebookName != null) ...[
                          Flexible(
                            child: Text(
                              notebookName!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                          // 分隔符也参与收缩：极窄时面包屑整行可缩到 0，不溢出。
                          Flexible(
                            child: Text(
                              ' / ',
                              style: TextStyle(
                                color: appColors.textTertiary,
                              ),
                            ),
                          ),
                        ],
                        Flexible(
                          child: _EditableHeaderTitle(
                            title: title,
                            onRename: onRename!,
                            validate: validateTitle!,
                          ),
                        ),
                      ],
                    ),
            ),
            if (onOpenFind != null)
              ZzIconButton(
                size: 16,
                onPressed: onOpenFind!,
                tooltip: '查找/替换 (${isMacOS ? '⌘' : 'Ctrl'}+F)',
                icon: Icons.search,
              ),
            if (onShowHistory != null) ...[
              const SizedBox(width: 2),
              ZzIconButton(
                size: 16,
                onPressed: onShowHistory!,
                tooltip: '版本历史',
                icon: Icons.history,
              ),
            ],
            if (onToggleOutline != null) ...[
              const SizedBox(width: 2),
              ZzIconButton(
                size: 16,
                onPressed: onToggleOutline!,
                tooltip: outlineOpen ? '收起大纲' : '展开大纲',
                icon: Icons.toc,
                active: outlineOpen,
              ),
            ],
            if (onToggleNotes != null) ...[
              const SizedBox(width: 2),
              ZzIconButton(
                size: 16,
                onPressed: onToggleNotes!,
                tooltip: notesOpen ? '收起备注' : '展开备注',
                icon: Icons.sticky_note_2_outlined,
                active: notesOpen,
              ),
            ],
            if (onToggleFocusDim != null) ...[
              const SizedBox(width: 2),
              ZzIconButton(
                size: 16,
                onPressed: onToggleFocusDim!,
                tooltip: focusDim ? '关闭暗淡非当前行' : '暗淡非当前行',
                icon: Icons.contrast,
                active: focusDim,
              ),
            ],
            const SizedBox(width: 2),
            ZzIconButton(
              size: 16,
              onPressed: onToggleFocusMode,
              tooltip: '沉浸模式 (${isMacOS ? '⌘' : 'Ctrl'}+Shift+F)',
              icon: Icons.open_in_full,
            ),
            const SizedBox(width: 12),
          ],
        ),
      ),
    );
  }
}

/// 顶栏标题：静态展示，点击后原地编辑；Enter/失焦提交，Esc 取消。
class _EditableHeaderTitle extends StatefulWidget {
  const _EditableHeaderTitle({
    required this.title,
    required this.onRename,
    required this.validate,
  });

  final String title;
  final Future<void> Function(String name) onRename;
  final String? Function(String name) validate;

  @override
  State<_EditableHeaderTitle> createState() => _EditableHeaderTitleState();
}

class _EditableHeaderTitleState extends State<_EditableHeaderTitle> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.title,
  );
  final FocusNode _focusNode = FocusNode();
  bool _editing = false;
  bool _saving = false;

  /// 本次编辑会话已提示过的校验错误：done 提交与失焦各触发一次 [_finish]，
  /// 同一错误只弹一次 toast（避免连弹两条重复提示）。
  String? _lastValidationToast;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChanged);
  }

  @override
  void didUpdateWidget(covariant _EditableHeaderTitle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_editing && oldWidget.title != widget.title) {
      _controller.text = widget.title;
    }
  }

  @override
  void dispose() {
    _focusNode
      ..removeListener(_onFocusChanged)
      ..dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (_editing && !_focusNode.hasFocus) _finish();
  }

  void _begin() {
    _lastValidationToast = null;
    _controller
      ..text = widget.title
      ..selection = TextSelection(
        baseOffset: 0,
        extentOffset: widget.title.length,
      );
    setState(() => _editing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  void _cancel() {
    _controller.text = widget.title;
    setState(() => _editing = false);
  }

  Future<void> _finish() async {
    if (!_editing || _saving) return;
    final name = _controller.text.trim();
    if (name.isEmpty) {
      _controller.text = widget.title;
      showZzToast(context, '标题不能为空', error: true);
      setState(() => _editing = false);
      return;
    }
    final validationError = widget.validate(name);
    if (validationError != null) {
      if (_lastValidationToast != validationError) {
        _lastValidationToast = validationError;
        showZzToast(context, validationError, error: true);
      }
      return;
    }
    if (name == widget.title) {
      setState(() => _editing = false);
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.onRename(name);
      if (mounted) setState(() => _editing = false);
    } catch (error) {
      _controller.text = widget.title;
      if (mounted) {
        showZzToast(context, '标题保存失败：$error', error: true);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    if (!_editing) {
      return Tooltip(
        message: '编辑标题',
        child: InkWell(
          borderRadius: BorderRadius.circular(4),
          onTap: _begin,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            child: Text(
              widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: colors.onSurface,
              ),
            ),
          ),
        ),
      );
    }
    return EscapeFocus(
      onEscape: _cancel,
      child: SizedBox(
        height: 28,
        child: ZzTextField(
          controller: _controller,
          hint: '',
          focusNode: _focusNode,
          enabled: !_saving,
          compact: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _finish(),
        ),
      ),
    );
  }
}

/// 由 Flutter/Quill 的选区 Overlay 承载，自动锚定选区上方并在边界翻转。
/// 桌面端锚在鼠标完成选取的位置；触摸端锚在实际选段附近。
class _SelectionToolbarMenu extends StatelessWidget {
  const _SelectionToolbarMenu({
    required this.anchors,
    required this.buttonItems,
    required this.child,
  });

  final TextSelectionToolbarAnchors anchors;
  final List<ContextMenuButtonItem> buttonItems;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AdaptiveTextSelectionToolbar(
      anchors: anchors,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width - 24,
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                child,
                if (buttonItems.isNotEmpty) ...[
                  const SizedBox(width: 4),
                  ...AdaptiveTextSelectionToolbar.getAdaptiveButtons(
                    context,
                    buttonItems,
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 格式按钮组：常驻工具栏与选区浮动工具栏共用同一套按钮。
///
/// [showHistory] 追加撤销/重做（常驻工具栏用）；[onClear] 非空时追加
/// 「清除格式」按钮。
class _FormatButtons extends StatelessWidget {
  const _FormatButtons({
    required this.quill,
    required this.onLink,
    this.showHistory = false,
    this.onClear,
    this.compact = false,
  });

  final q.QuillController quill;
  final VoidCallback onLink;
  final bool showHistory;
  final VoidCallback? onClear;

  /// 精简模式（沉浸悬浮工具栏）：只保留核心写作格式，去掉撤销/重做、链接、引用、代码与清除。
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    final active = quill.getSelectionStyle().attributes;

    bool isActive(String key, [Object? value]) {
      final attr = active[key];
      if (attr == null) return false;
      return value == null || attr.value == value;
    }

    Widget btn({
      required Widget icon,
      required String tooltip,
      required bool isActive,
      required VoidCallback onTap,
      bool enabled = true,
    }) {
      return Tooltip(
        message: tooltip,
        child: InkWell(
          borderRadius: BorderRadius.circular(4),
          onTap: enabled ? onTap : null,
          child: Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: isActive ? appColors.rowSelected : Colors.transparent,
              borderRadius: BorderRadius.circular(4),
            ),
            child: IconTheme(
              data: IconThemeData(
                size: 17,
                color: !enabled
                    ? appColors.textTertiary
                    : isActive
                    ? colors.onSurface
                    : colors.onSurfaceVariant,
              ),
              child: icon,
            ),
          ),
        ),
      );
    }

    Widget textBtn(
      String label,
      String tooltip,
      bool active,
      VoidCallback onTap,
    ) {
      return Tooltip(
        message: tooltip,
        child: InkWell(
          borderRadius: BorderRadius.circular(4),
          onTap: onTap,
          child: Container(
            // 与图标按钮同尺寸（30×30），保证标题按钮与图标按钮视觉密度一致。
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active ? appColors.rowSelected : Colors.transparent,
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: active ? colors.onSurface : colors.onSurfaceVariant,
              ),
            ),
          ),
        ),
      );
    }

    final children = <Widget>[
      if (showHistory) ...[
        btn(
          icon: const Icon(Icons.undo),
          tooltip: '撤销',
          isActive: false,
          enabled: quill.hasUndo,
          onTap: quill.undo,
        ),
        btn(
          icon: const Icon(Icons.redo),
          tooltip: '重做',
          isActive: false,
          enabled: quill.hasRedo,
          onTap: quill.redo,
        ),
        _sep(colors),
      ],
      textBtn(
        'H1',
        '标题 1',
        isActive('header', 1),
        // header 在 flutter_quill 里不可自动反选（块级独占），
        // 已选中 → 转回正文，否则应用 H1。
        () => isActive('header', 1)
            ? quill.formatSelection(q.Attribute.clone(q.Attribute.header, null))
            : quill.formatSelection(q.Attribute.h1),
      ),
      textBtn(
        'H2',
        '标题 2',
        isActive('header', 2),
        () => isActive('header', 2)
            ? quill.formatSelection(q.Attribute.clone(q.Attribute.header, null))
            : quill.formatSelection(q.Attribute.h2),
      ),
      textBtn(
        'H3',
        '标题 3',
        isActive('header', 3),
        () => isActive('header', 3)
            ? quill.formatSelection(q.Attribute.clone(q.Attribute.header, null))
            : quill.formatSelection(q.Attribute.h3),
      ),
      _sep(colors),
      btn(
        icon: const Icon(Icons.format_bold),
        tooltip: '加粗',
        isActive: isActive('bold'),
        onTap: () => quill.formatSelection(q.Attribute.bold),
      ),
      btn(
        icon: const Icon(Icons.format_italic),
        tooltip: '斜体',
        isActive: isActive('italic'),
        onTap: () => quill.formatSelection(q.Attribute.italic),
      ),
      btn(
        icon: const Icon(Icons.format_underline),
        tooltip: '下划线',
        isActive: isActive('underline'),
        onTap: () => quill.formatSelection(q.Attribute.underline),
      ),
      if (!compact) ...[
        btn(
          icon: const Icon(Icons.format_strikethrough),
          tooltip: '删除线',
          isActive: isActive('strike'),
          onTap: () => quill.formatSelection(q.Attribute.strikeThrough),
        ),
        btn(
          icon: const Icon(Icons.link),
          tooltip: '链接',
          isActive: isActive('link'),
          onTap: onLink,
        ),
      ],
      _sep(colors),
      btn(
        icon: const Icon(Icons.format_list_bulleted),
        tooltip: '无序列表',
        isActive: isActive('list', 'bullet'),
        onTap: () => quill.formatSelection(q.Attribute.ul),
      ),
      btn(
        icon: const Icon(Icons.format_list_numbered),
        tooltip: '有序列表',
        isActive: isActive('list', 'ordered'),
        onTap: () => quill.formatSelection(q.Attribute.ol),
      ),
      btn(
        icon: const Icon(Icons.check_box_outlined),
        tooltip: '待办清单',
        isActive:
            isActive('list', 'unchecked') || isActive('list', 'checked'),
        onTap: () => quill.formatSelection(q.Attribute.unchecked),
      ),
      if (!compact) ...[
        _sep(colors),
        btn(
          icon: const Icon(Icons.format_quote),
          tooltip: '引用',
          isActive: isActive('blockquote'),
          onTap: () => quill.formatSelection(q.Attribute.blockQuote),
        ),
        btn(
          icon: const Icon(Icons.code),
          tooltip: '行内代码',
          isActive: isActive('code'),
          onTap: () => quill.formatSelection(q.Attribute.inlineCode),
        ),
        btn(
          icon: const Icon(Icons.data_object),
          tooltip: '代码块',
          isActive: isActive('code-block'),
          onTap: () => quill.formatSelection(q.Attribute.codeBlock),
        ),
        if (onClear != null) ...[
          _sep(colors),
          btn(
            icon: const Icon(Icons.format_clear),
            tooltip: '清除格式',
            isActive: false,
            onTap: onClear!,
          ),
        ],
      ],
    ];
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }

  Widget _sep(ColorScheme colors) => Container(
    width: 1,
    height: 18,
    margin: const EdgeInsets.symmetric(horizontal: 4),
    color: colors.outline,
  );
}

/// 常驻格式工具栏：顶栏下方始终可见（沉浸模式除外），字体样式一目了然。
///
/// 监听控制器，选区/光标移动时实时高亮当前格式；含撤销/重做与清除格式。
class _FormatToolbar extends StatelessWidget {
  const _FormatToolbar({
    required this.quill,
    required this.onLink,
    required this.onClear,
  });

  final q.QuillController quill;
  final VoidCallback onLink;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        border: Border(bottom: BorderSide(color: colors.outline)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      child: ListenableBuilder(
        listenable: quill,
        builder: (context, _) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: _FormatButtons(
            quill: quill,
            onLink: onLink,
            showHistory: true,
            onClear: onClear,
          ),
        ),
      ),
    );
  }
}

/// 上下文工具栏：选中文本时浮现（Notion-like compact floating bar）。
class _FloatingToolbar extends StatelessWidget {
  const _FloatingToolbar({required this.quill, required this.onLink});

  final q.QuillController quill;
  final VoidCallback onLink;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    return GlassSurface(
      radius: 6,
      shadow: true,
      color: appColors.surfaceRaised,
      border: Border.all(color: colors.outline),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: _FormatButtons(quill: quill, onLink: onLink),
      ),
    );
  }
}

/// 沉浸模式精简悬浮工具栏：前置「退出沉浸」按钮 + 核心格式 + 进入时短暂提示。
///
/// 沉浸态不再隐藏全部 chrome：保留一个轻量悬浮条（核心写作格式），把退出入口
/// 提到最前并单独用 accent 色标注，进入时顶部短暂浮现「按 Esc 退出」提示后自动淡出。
class _FocusToolbar extends StatefulWidget {
  const _FocusToolbar({
    required this.quill,
    required this.onLink,
    required this.onExit,
  });

  final q.QuillController quill;
  final VoidCallback onLink;
  final VoidCallback onExit;

  @override
  State<_FocusToolbar> createState() => _FocusToolbarState();
}

class _FocusToolbarState extends State<_FocusToolbar> {
  bool _showHint = true;
  Timer? _hintTimer;

  @override
  void initState() {
    super.initState();
    // 进入沉浸后短暂提示 exit，随后淡出（不打扰长期书写）。
    _hintTimer = Timer(const Duration(milliseconds: 2600), () {
      if (mounted) setState(() => _showHint = false);
    });
  }

  @override
  void dispose() {
    _hintTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // 进入提示：短暂浮现后淡出（150ms，§5.4 动效规范），不拦截交互。
        IgnorePointer(
          child: AnimatedOpacity(
            opacity: _showHint ? 1 : 0,
            duration: const Duration(milliseconds: 150),
            child: Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: appColors.surfaceRaised,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: colors.outline),
              ),
              child: Text(
                '沉浸模式 · 按 Esc 退出',
                style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
              ),
            ),
          ),
        ),
        Center(
          child: GlassSurface(
            radius: 6,
            shadow: true,
            color: appColors.surfaceRaised,
            border: Border.all(color: colors.outline),
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _ExitButton(onExit: widget.onExit),
                Container(
                  width: 1,
                  height: 18,
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  color: colors.outline,
                ),
                _FormatButtons(
                  quill: widget.quill,
                  onLink: widget.onLink,
                  compact: true,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 悬浮工具栏最前端的「退出沉浸」入口：accent 色做独立高亮。
class _ExitButton extends StatefulWidget {
  const _ExitButton({required this.onExit});

  final VoidCallback onExit;

  @override
  State<_ExitButton> createState() => _ExitButtonState();
}

class _ExitButtonState extends State<_ExitButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Tooltip(
      message: '退出沉浸 (Esc)',
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: InkWell(
          borderRadius: BorderRadius.circular(4),
          onTap: widget.onExit,
          child: Container(
            height: 28,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _hover
                  ? colors.primary.withValues(alpha: 0.14)
                  : colors.primary.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.fullscreen_exit, size: 15, color: colors.primary),
                const SizedBox(width: 5),
                Text(
                  '退出沉浸',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: colors.primary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 崩溃恢复确认条（启动时缓冲与库不一致）。
class _RecoveryBar extends StatelessWidget {
  const _RecoveryBar({
    required this.entry,
    required this.onRestore,
    required this.onDismiss,
  });

  final CrashJournalEntry entry;
  final VoidCallback onRestore;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return _NoticeBar(
      icon: Icons.restore,
      text: '检测到《${entry.title}》的未保存内容，恢复？',
      tone: _NoticeTone.warning,
      actions: [
        _NoticeAction(label: '忽略', onTap: onDismiss),
        _NoticeAction(label: '恢复', onTap: onRestore, emphasized: true),
      ],
    );
  }
}

/// 删除确认条：编辑器区顶部轻量 callout，5s 无操作自动关。
class _DeleteBar extends StatefulWidget {
  const _DeleteBar({
    required this.request,
    required this.onCancel,
    required this.onConfirm,
  });

  final DeletionRequest request;
  final VoidCallback onCancel;
  final Future<void> Function() onConfirm;

  @override
  State<_DeleteBar> createState() => _DeleteBarState();
}

class _DeleteBarState extends State<_DeleteBar> {
  @override
  void initState() {
    super.initState();
    _timer = Timer(const Duration(seconds: 5), widget.onCancel);
  }

  late Timer _timer;

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _NoticeBar(
      icon: Icons.warning_amber_outlined,
      text: '删除《${widget.request.name}》？此操作不可恢复',
      tone: _NoticeTone.danger,
      actions: [
        _NoticeAction(label: '取消', onTap: widget.onCancel),
        _NoticeAction(
          label: '确认删除',
          onTap: () => widget.onConfirm(),
          emphasized: true,
        ),
      ],
    );
  }
}

enum _NoticeTone { warning, danger }

class _NoticeAction {
  const _NoticeAction({
    required this.label,
    required this.onTap,
    this.emphasized = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool emphasized;
}

class _NoticeBar extends StatelessWidget {
  const _NoticeBar({
    required this.icon,
    required this.text,
    required this.tone,
    required this.actions,
  });

  final IconData icon;
  final String text;
  final _NoticeTone tone;
  final List<_NoticeAction> actions;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    final toneColor = tone == _NoticeTone.danger
        ? colors.error
        : colors.primary;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: appColors.callout,
        border: Border(bottom: BorderSide(color: colors.outline)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
      child: Row(
        children: [
          Icon(icon, size: 16, color: toneColor),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: colors.onSurface),
            ),
          ),
          for (final action in actions) ...[
            const SizedBox(width: 4),
            TextButton(
              onPressed: action.onTap,
              style: TextButton.styleFrom(
                foregroundColor: action.emphasized
                    ? toneColor
                    : colors.onSurfaceVariant,
                backgroundColor: action.emphasized
                    ? toneColor.withValues(alpha: 0.10)
                    : null,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
              ),
              child: Text(action.label),
            ),
          ],
        ],
      ),
    );
  }
}

// ── 焦点暗淡（Focus Dim）──────────────────────────────────
// 设计：docs/app/ui-editor.md §焦点暗淡。编辑器 + 上/下暗带 overlay，
// 亮区 = 光标（选区 base）所在段落块；跨段落选区 = base..extent 全部段落。

/// 焦点暗淡蒙层宿主：把编辑器包进 Stack，叠加一层 IgnorePointer 的 CustomPaint，
/// 对「当前段落块」上/下方绘制页面底色暗带（内容宽度内）。
///
/// 重绘走 painter 的 repaint Listenable（controller / scrollController /
/// 文档变更流），不走 setState——滚动逐像素只触发重绘，不重建 Stack。
/// 亮区边界由 painter 向新目标 ease-out 柔和插值（iA Writer 式跟随），
/// 避免 drawRect 瞬跳；overlay 不拦截输入/滚动/选区。
class _FocusDimStack extends StatefulWidget {
  const _FocusDimStack({
    required this.stackKey,
    required this.editorKey,
    required this.controller,
    required this.scrollController,
    required this.dimColor,
    required this.child,
  });

  /// 宿主 Stack 的 key：painter 用它做 globalToLocal 坐标换算锚点。
  final GlobalKey stackKey;

  final GlobalKey<q.QuillRawEditorState> editorKey;
  final q.QuillController controller;
  final ScrollController scrollController;
  final Color dimColor;
  final Widget child;

  @override
  State<_FocusDimStack> createState() => _FocusDimStackState();
}

class _FocusDimStackState extends State<_FocusDimStack>
    with SingleTickerProviderStateMixin {
  StreamSubscription<q.DocChange>? _docSub;

  /// 文档变更流 → Listenable 桥（controller/scroll 之外的重绘源）。
  final _DocChangeRelay _docRelay = _DocChangeRelay();

  /// 亮区跟随状态（跨 painter 重建共享，父级 rebuild 不打断跟随）。
  final _DimSmoothState _smooth = _DimSmoothState();

  /// 跟随动画：目标边界变化时启动，逐帧向目标收敛（ease-out），
  /// 收敛到位（<0.5px）后吸附并停表。painter 只画 [_smooth] 当前值，
  /// 插值全部在这里做——避免「无事件驱动时插值冻结在中途」的错位。
  late final Ticker _ticker = createTicker(_onTick);
  Duration? _lastTick;

  /// ticker 每帧的重绘信号（painter repaint 源之一）。
  final _DocChangeRelay _tickRelay = _DocChangeRelay();

  /// 亮区向新边界收敛的时间窗（ease-out，iA Writer 式柔和跟随）。
  static const int _easeWindowMs = 120;

  @override
  void initState() {
    super.initState();
    _docSub = widget.controller.document.changes.listen(
      (_) => _docRelay.notify(),
    );
    // controller / scrollController 本身是 Listenable，直接作 repaint 源。
  }

  @override
  void dispose() {
    _ticker.dispose();
    _docSub?.cancel();
    _docRelay.dispose();
    _tickRelay.dispose();
    super.dispose();
  }

  /// painter 发现目标边界与当前值有偏差 → 启动跟随（幂等）。
  void _ensureTicker() {
    if (_ticker.isActive) return;
    _lastTick = null;
    _ticker.start();
  }

  void _stopTicker() {
    if (_ticker.isActive) _ticker.stop();
    _lastTick = null;
  }

  void _onTick(Duration elapsed) {
    final s = _smooth;
    final tTop = s.targetTop;
    final tBottom = s.targetBottom;
    if (tTop == null || tBottom == null || s.top == null || s.bottom == null) {
      _stopTicker();
      return;
    }
    final dtMs = _lastTick == null
        ? 16
        : (elapsed - _lastTick!).inMilliseconds.clamp(1, 100);
    _lastTick = elapsed;
    // 帧间隔归一到收敛窗做 ease-out：帧率无关，静止后精确收敛。
    final k = Curves.easeOut.transform(
      (dtMs / _easeWindowMs).clamp(0.0, 1.0),
    );
    var top = s.top! + (tTop - s.top!) * k;
    var bottom = s.bottom! + (tBottom - s.bottom!) * k;
    var settled = false;
    if ((tTop - top).abs() < 0.5 && (tBottom - bottom).abs() < 0.5) {
      top = tTop;
      bottom = tBottom;
      settled = true;
    }
    s.top = top;
    s.bottom = bottom;
    _tickRelay.notify(); // 驱动 painter 本帧重绘
    if (settled) _stopTicker();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      key: widget.stackKey,
      children: [
        widget.child,
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(
              painter: _FocusDimPainter(
                editorKey: widget.editorKey,
                controller: widget.controller,
                stackKey: widget.stackKey,
                dimColor: widget.dimColor,
                smooth: _smooth,
                onTargetMoved: _ensureTicker,
                onNoTarget: _stopTicker,
                repaint: Listenable.merge([
                  widget.controller,
                  widget.scrollController,
                  _docRelay,
                  _tickRelay,
                ]),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 文档变更流 → Listenable 桥。
class _DocChangeRelay extends ChangeNotifier {
  void notify() => notifyListeners();
}

/// 亮区跟随状态：当前绘制边界 + 目标边界（跨 painter 重建共享）。
/// 插值由 [_FocusDimStackState] 的 ticker 驱动，painter 只读当前值。
class _DimSmoothState {
  double? top;
  double? bottom;
  double? targetTop;
  double? targetBottom;
}

class _FocusDimPainter extends CustomPainter {
  _FocusDimPainter({
    required this.editorKey,
    required this.controller,
    required this.stackKey,
    required this.dimColor,
    required this.smooth,
    required this.onTargetMoved,
    required this.onNoTarget,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final GlobalKey<q.QuillRawEditorState> editorKey;
  final q.QuillController controller;
  final GlobalKey stackKey;
  final Color dimColor;
  final _DimSmoothState smooth;

  /// 目标边界与当前值有偏差时回调（宿主启动跟随动画，幂等）。
  final VoidCallback onTargetMoved;

  /// 无可绘制亮区时回调（宿主停表并复位）。
  final VoidCallback onNoTarget;

  @override
  void paint(Canvas canvas, Size size) {
    final range = _highlightRange(size);
    final s = smooth;
    if (range == null) {
      // 无可绘制亮区（无文档/选区无效）：复位状态，下次出现直接就位。
      s.top = null;
      s.bottom = null;
      s.targetTop = null;
      s.targetBottom = null;
      onNoTarget();
      return;
    }
    final (targetTop, targetBottom) = range;
    if (s.top == null || s.bottom == null) {
      // 首次出现：直接就位，不做入场动画。
      s.top = targetTop;
      s.bottom = targetBottom;
    }
    s.targetTop = targetTop;
    s.targetBottom = targetBottom;
    // 有偏差 → 宿主 ticker 逐帧收敛（静止后也会精确收敛到位）。
    if ((targetTop - s.top!).abs() > 0.5 ||
        (targetBottom - s.bottom!).abs() > 0.5) {
      onTargetMoved();
    }
    final paint = Paint()..color = dimColor;
    final topRect = Rect.fromLTRB(0, 0, size.width, s.top!);
    if (topRect.height > 0) canvas.drawRect(topRect, paint);
    final bottomRect = Rect.fromLTRB(0, s.bottom!, size.width, size.height);
    if (bottomRect.height > 0) canvas.drawRect(bottomRect, paint);
  }

  /// 亮区（当前段落块）在宿主 Stack 坐标系下的 `[top, bottom]`；
  /// 无法计算（无文档 / 选区无效 / 编辑器未挂载）时返回 null，不绘制蒙层。
  (double, double)? _highlightRange(Size size) {
    final editorState = editorKey.currentState;
    final stackBox = stackKey.currentContext?.findRenderObject();
    if (editorState == null || stackBox is! RenderBox || !stackBox.hasSize) {
      return null;
    }
    final q.RenderEditor editor;
    try {
      editor = editorState.renderEditor;
    } catch (_) {
      return null; // 首帧尚未挂载。
    }
    if (!editor.attached || editor.firstChild == null) return null;

    final selection = controller.selection;
    if (!selection.isValid) return null;

    final base = _blockAt(editor, selection.baseOffset);
    final extent = _blockAt(editor, selection.extentOffset);
    if (base == null || extent == null) return null;

    // 跨段落选区：base..extent 覆盖的全部段落（按文档序取上下界）。
    var first = base;
    var last = extent;
    if (first.container.documentOffset > last.container.documentOffset) {
      first = extent;
      last = base;
    }
    final firstTop = (first.parentData as q.EditableContainerParentData).offset.dy;
    final lastBottom = (last.parentData as q.EditableContainerParentData).offset.dy +
        last.size.height;
    final localTop = stackBox.globalToLocal(
      editor.localToGlobal(Offset(0, firstTop)),
    ).dy;
    final localBottom = stackBox.globalToLocal(
      editor.localToGlobal(Offset(0, lastBottom)),
    ).dy;
    final top = localTop.clamp(0.0, size.height);
    final bottom = localBottom.clamp(0.0, size.height);
    if (bottom <= top) return null;
    return (top, bottom);
  }

  /// 文档偏移 [offset] 所在的段落渲染盒；越界（如光标在文末）取末尾块。
  /// 返回类型用推断，避免直接引用 flutter_quill 未导出的 `RenderEditableBox`。
  dynamic _blockAt(q.RenderEditor editor, int offset) {
    dynamic last;
    var child = editor.firstChild;
    while (child != null) {
      last = child;
      if (child.container.containsOffset(offset)) return child;
      child = editor.childAfter(child);
    }
    return last;
  }

  @override
  bool shouldRepaint(covariant _FocusDimPainter oldDelegate) =>
      oldDelegate.dimColor != dimColor; // 重绘由 repaint Listenable 驱动
}
