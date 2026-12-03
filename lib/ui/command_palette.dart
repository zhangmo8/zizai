/// 命令面板（Cmd/Ctrl+K）：居中浮层，输入过滤 + 键盘导航。
///
/// design.md §5.4：所有可点元素有 hover/pressed，动效 100–150ms ease-out。
/// 键盘事件走 HardwareKeyboard 而不是输入框的 Shortcuts：TextField 会先
/// 消费方向键（光标移动），祖先 Shortcuts 收不到。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app.dart' show appColorsOf;
import '../util/ime_state.dart';
import 'zz.dart';

/// 一条可执行命令。
class ZzCommand {
  const ZzCommand({
    required this.id,
    required this.label,
    required this.icon,
    required this.onSelect,
    this.hint,
    this.keywords = const [],
  });

  /// 稳定标识（测试定位、去重用）。
  final String id;
  final String label;
  final IconData icon;

  /// 快捷键提示（如 ⌘P / Ctrl+P）；null 不显示。
  final String? hint;

  /// 额外过滤词（拼音/别名）。
  final List<String> keywords;

  final VoidCallback onSelect;
}

/// 打开命令面板；选中命令后（浮层关闭后）执行。
Future<void> showCommandPalette(
  BuildContext context,
  List<ZzCommand> commands,
) async {
  final chosen = await showDialog<ZzCommand>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.24),
    builder: (_) => Dialog(
      alignment: const Alignment(0, -0.45),
      child: _CommandPalette(commands: commands),
    ),
  );
  if (chosen != null) chosen.onSelect();
}

class _CommandPalette extends StatefulWidget {
  const _CommandPalette({required this.commands});

  final List<ZzCommand> commands;

  @override
  State<_CommandPalette> createState() => _CommandPaletteState();
}

class _CommandPaletteState extends State<_CommandPalette> {
  final TextEditingController _query = TextEditingController();

  late List<ZzCommand> _visible = widget.commands;
  int _selected = 0;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    _query.dispose();
    super.dispose();
  }

  void _filter(String raw) {
    final query = raw.trim().toLowerCase();
    setState(() {
      _visible = query.isEmpty
          ? widget.commands
          : [
              for (final c in widget.commands)
                if (c.label.toLowerCase().contains(query) ||
                    c.keywords.any((k) => k.toLowerCase().contains(query)))
                  c,
            ];
      _selected = 0;
    });
  }

  void _run(ZzCommand command) => Navigator.of(context).pop(command);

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
      if (_visible.isEmpty) return true;
      final delta = key == LogicalKeyboardKey.arrowUp ? -1 : 1;
      setState(() {
        _selected = (_selected + delta + _visible.length) % _visible.length;
      });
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
    return SizedBox(
      width: width,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 420),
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
                      onChanged: _filter,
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
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 6,
                  ),
                  itemCount: _visible.length,
                  itemBuilder: (context, index) => _CommandTile(
                    command: _visible[index],
                    selected: index == _selected,
                    onTap: () => _run(_visible[index]),
                  ),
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

class _CommandTile extends StatefulWidget {
  const _CommandTile({
    required this.command,
    required this.selected,
    required this.onTap,
  });

  final ZzCommand command;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_CommandTile> createState() => _CommandTileState();
}

class _CommandTileState extends State<_CommandTile> {
  bool _hover = false;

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
          duration: const Duration(milliseconds: 100),
          curve: Curves.easeOut,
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
              Expanded(
                child: Text(
                  widget.command.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    color: colors.onSurface,
                  ),
                ),
              ),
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
