/// 命令面板（Cmd/Ctrl+K）：浮层命令检索 + 键盘导航。
///
/// design.md §5.4：所有可点元素有 hover/pressed，动效 120–200ms ease-out。
/// 键盘事件走 HardwareKeyboard 而不是输入框的 Shortcuts：TextField 会先
/// 消费方向键（光标移动），祖先 Shortcuts 收不到。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app.dart' show appColorsOf;
import '../util/ime_state.dart';
import 'motion.dart';
import 'zz.dart';

/// 一条可执行命令。
class ZzCommand {
  const ZzCommand({
    required this.id,
    required this.label,
    required this.icon,
    required this.onSelect,
    this.section = '操作',
    this.hint,
    this.keywords = const [],
  });

  /// 稳定标识（测试定位、最近使用去重用）。
  final String id;
  final String label;
  final IconData icon;

  /// 分组标题（「操作」「章节」等）。
  final String section;

  /// 快捷键提示（如 ⌘P / Ctrl+P）；null 不显示。
  final String? hint;

  /// 额外过滤词（拼音/别名）。
  final List<String> keywords;

  final VoidCallback onSelect;
}

/// 最近执行过的命令（会话内），下一次打开时置顶一组。
final List<String> zzRecentCommandIds = <String>[];

/// 测试辅助：隔离用例之间的最近使用状态。
@visibleForTesting
void resetZzRecentCommands() => zzRecentCommandIds.clear();

void _touchRecent(String id) {
  zzRecentCommandIds.remove(id);
  zzRecentCommandIds.insert(0, id);
  if (zzRecentCommandIds.length > 4) {
    zzRecentCommandIds.removeRange(4, zzRecentCommandIds.length);
  }
}

/// 打开命令面板；选中命令后（浮层关闭后）执行。
Future<void> showCommandPalette(
  BuildContext context,
  List<ZzCommand> commands,
) async {
  final chosen = await showGeneralDialog<ZzCommand>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭命令面板',
    barrierColor: Colors.black.withValues(alpha: 0.24),
    transitionDuration: ZzMotion.base,
    pageBuilder: (context, animation, secondaryAnimation) => Dialog(
      alignment: const Alignment(0, -0.45),
      child: _CommandPalette(commands: commands),
    ),
    transitionBuilder: (context, animation, secondaryAnimation, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: ZzMotion.curve,
        reverseCurve: ZzMotion.curveOut,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.98, end: 1).animate(curved),
          child: child,
        ),
      );
    },
  );
  if (chosen != null) {
    _touchRecent(chosen.id);
    chosen.onSelect();
  }
}

/// 一次模糊匹配的结果：命中字符下标（用于高亮）。
class _Match {
  const _Match(this.indices);

  final List<int> indices;
}

/// 子序列匹配（大小写不敏感）：query 的字符按序出现在 label 中即命中。
/// 返回命中下标；未命中返回 null。
_Match? _fuzzyMatch(String label, String query) {
  if (query.isEmpty) return const _Match([]);
  final lower = label.toLowerCase();
  final indices = <int>[];
  var from = 0;
  for (var i = 0; i < query.length; i++) {
    final ch = query[i];
    final found = lower.indexOf(ch, from);
    if (found < 0) return null;
    indices.add(found);
    from = found + 1;
  }
  return _Match(indices);
}

class _CommandPalette extends StatefulWidget {
  const _CommandPalette({required this.commands});

  final List<ZzCommand> commands;

  @override
  State<_CommandPalette> createState() => _CommandPaletteState();
}

class _CommandPaletteState extends State<_CommandPalette> {
  final TextEditingController _query = TextEditingController();
  final ScrollController _scroll = ScrollController();

  /// 当前展示的条目：String = 分组标题，ZzCommand = 可执行项。
  late List<Object> _entries;
  late List<ZzCommand> _visible;
  final Map<String, _Match> _matches = {};
  int _selected = 0;

  @override
  void initState() {
    super.initState();
    _entries = _buildEntries('');
    _visible = _commandsOf(_entries);
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  static List<ZzCommand> _commandsOf(List<Object> entries) =>
      entries.whereType<ZzCommand>().toList(growable: false);

  List<Object> _buildEntries(String raw) {
    final query = raw.trim().toLowerCase();
    final hits = <ZzCommand>[];
    _matches.clear();

    for (final c in widget.commands) {
      if (query.isEmpty) {
        hits.add(c);
        continue;
      }
      final byLabel = _fuzzyMatch(c.label, query);
      final byKeyword = c.keywords.any(
        (k) => k.toLowerCase().contains(query),
      );
      if (byLabel == null && !byKeyword) continue;
      if (byLabel != null) _matches[c.id] = byLabel;
      hits.add(c);
    }

    if (query.isNotEmpty) {
      return _grouped(hits);
    }

    // 空查询：最近使用置顶，其余按分组排列。
    final recent = <ZzCommand>[
      for (final id in zzRecentCommandIds)
        for (final c in hits)
          if (c.id == id) c,
    ];
    final rest = hits.where((c) => !recent.contains(c)).toList();
    final entries = <Object>[];
    if (recent.isNotEmpty) {
      entries
        ..add('最近使用')
        ..addAll(recent);
    }
    entries.addAll(_grouped(rest));
    return entries;
  }

  List<Object> _grouped(List<ZzCommand> commands) {
    final sections = <String, List<ZzCommand>>{};
    for (final c in commands) {
      sections.putIfAbsent(c.section, () => []).add(c);
    }
    final entries = <Object>[];
    for (final section in sections.keys) {
      entries
        ..add(section)
        ..addAll(sections[section]!);
    }
    return entries;
  }

  void _onChanged(String raw) {
    setState(() {
      _entries = _buildEntries(raw);
      _visible = _commandsOf(_entries);
      _selected = 0;
    });
    _scheduleScroll();
  }

  void _scheduleScroll() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scrollToSelected();
    });
  }

  void _run(ZzCommand command) => Navigator.of(context).pop(command);

  /// 让选中项保持在可视区域（按分组标题 30px、条目 38px 估算）。
  void _scrollToSelected() {
    if (!_scroll.hasClients || _visible.isEmpty) return;
    var offset = 0.0;
    var seen = -1;
    for (final entry in _entries) {
      if (entry is ZzCommand) seen++;
      if (seen == _selected && entry is ZzCommand) break;
      offset += entry is String ? 30 : 38;
    }
    final viewport = _scroll.position.viewportDimension;
    final target = (offset - viewport / 2 + 19).clamp(
      0.0,
      _scroll.position.maxScrollExtent,
    );
    _scroll.animateTo(
      target,
      duration: ZzMotion.fast,
      curve: ZzMotion.curve,
    );
  }

  void _move(int delta) {
    if (_visible.isEmpty) return;
    setState(() {
      _selected = (_selected + delta + _visible.length) % _visible.length;
    });
    _scheduleScroll();
  }

  bool _onKey(KeyEvent event) {
    if (isImeComposing) return false;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      Navigator.of(context).pop();
      return true;
    }
    if (event is! KeyDownEvent) return false; // 长按只在方向键上连续生效
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      _move(key == LogicalKeyboardKey.arrowUp ? -1 : 1);
      return true;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (_visible.isNotEmpty) _run(_visible[_selected]);
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    final width = (MediaQuery.sizeOf(context).width - 48).clamp(340.0, 560.0);
    var commandIndex = -1;
    return SizedBox(
      width: width,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 440),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Row(
                children: [
                  Icon(Icons.search, size: 16, color: appColors.textTertiary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ZzTextField(
                      controller: _query,
                      hint: '输入命令，如「搜索」「设置」',
                      autofocus: true,
                      compact: true,
                      onChanged: _onChanged,
                    ),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: colors.outline),
            if (_visible.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 28),
                child: Text(
                  '没有匹配的命令',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: appColors.textTertiary,
                  ),
                ),
              )
            else
              Flexible(
                child: ListView.builder(
                  controller: _scroll,
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 6,
                  ),
                  itemCount: _entries.length,
                  itemBuilder: (context, index) {
                    final entry = _entries[index];
                    if (entry is String) {
                      return _SectionHeader(label: entry);
                    }
                    commandIndex++;
                    final c = entry as ZzCommand;
                    final selected = commandIndex == _selected;
                    return _CommandTile(
                      command: c,
                      selected: selected,
                      match: _matches[c.id],
                      onTap: () => _run(c),
                    );
                  },
                ),
              ),
            Divider(height: 1, color: colors.outline),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Text(
                '↑↓ 选择 · Enter 执行 · Esc 关闭',
                style: TextStyle(fontSize: 11, color: appColors.textTertiary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: appColorsOf(context).textTertiary,
        ),
      ),
    );
  }
}

class _CommandTile extends StatefulWidget {
  const _CommandTile({
    required this.command,
    required this.selected,
    required this.onTap,
    this.match,
  });

  final ZzCommand command;
  final bool selected;
  final _Match? match;
  final VoidCallback onTap;

  @override
  State<_CommandTile> createState() => _CommandTileState();
}

class _CommandTileState extends State<_CommandTile> {
  bool _hover = false;

  /// 命中字符加大强调色；未命中保持正文色。
  Widget _label(ColorScheme colors) {
    final base = TextStyle(fontSize: 13, color: colors.onSurface);
    final match = widget.match;
    if (match == null || match.indices.isEmpty) {
      return Text(
        widget.command.label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: base,
      );
    }
    final label = widget.command.label;
    final hit = match.indices.toSet();
    final spans = <TextSpan>[];
    final buffer = StringBuffer();
    for (var i = 0; i < label.length; i++) {
      if (hit.contains(i)) {
        if (buffer.isNotEmpty) {
          spans.add(TextSpan(text: buffer.toString()));
          buffer.clear();
        }
        spans.add(
          TextSpan(
            text: label[i],
            style: TextStyle(
              color: colors.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
        );
      } else {
        buffer.write(label[i]);
      }
    }
    if (buffer.isNotEmpty) spans.add(TextSpan(text: buffer.toString()));
    return Text.rich(
      TextSpan(children: spans),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: base,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    final active = widget.selected || _hover;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          key: ValueKey('command-${widget.command.id}'),
          duration: ZzMotion.fast,
          curve: ZzMotion.curve,
          height: 36,
          margin: const EdgeInsets.symmetric(vertical: 1),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: widget.selected
                ? appColors.rowSelected
                : active
                ? appColors.surfaceHover
                : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            children: [
              Icon(
                widget.command.icon,
                size: 15,
                color: active ? colors.primary : appColors.textTertiary,
              ),
              const SizedBox(width: 9),
              Expanded(child: _label(colors)),
              if (widget.command.hint != null)
                Text(
                  widget.command.hint!,
                  style: TextStyle(
                    fontSize: 11,
                    color: appColors.textTertiary,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
