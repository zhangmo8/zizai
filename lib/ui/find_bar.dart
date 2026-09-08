/// 查找/替换条：编辑区右上角浮层（当前文档范围）。
///
/// 设计依据：docs/app/ui-editor.md §查找与替换、design.md（Notion token、
/// 圆角 6px、icon 带 tooltip、hover 反馈）。匹配/替换逻辑在编辑器侧
/// （core/find.dart 纯函数 + QuillController），本组件只承载输入与动作。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app.dart' show appColorsOf;
import 'glass.dart';
import 'zz.dart';

class FindBar extends StatefulWidget {
  const FindBar({
    super.key,
    required this.matchCount,
    required this.currentIndex,
    required this.onQueryChanged,
    required this.onNext,
    required this.onPrev,
    required this.onReplace,
    required this.onReplaceAll,
    required this.onClose,
    this.initialQuery = '',
  });

  /// 当前匹配总数；[currentIndex] 为激活匹配下标（-1 = 无）。
  final int matchCount;
  final int currentIndex;
  final String initialQuery;

  final void Function(String query) onQueryChanged;
  final VoidCallback onNext;
  final VoidCallback onPrev;
  final void Function(String replacement) onReplace;
  final void Function(String replacement) onReplaceAll;
  final VoidCallback onClose;

  @override
  State<FindBar> createState() => FindBarState();
}

class FindBarState extends State<FindBar> {
  late final TextEditingController _query = TextEditingController(
    text: widget.initialQuery,
  );
  final TextEditingController _replacement = TextEditingController();
  final FocusNode _queryFocus = FocusNode();
  bool _showReplace = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _queryFocus.requestFocus();
      _query.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _query.text.length,
      );
    });
  }

  @override
  void dispose() {
    _query.dispose();
    _replacement.dispose();
    _queryFocus.dispose();
    super.dispose();
  }

  /// 外部（Ctrl/Cmd+F 重复触发）要求重新聚焦查找框。
  void focusQuery() {
    _queryFocus.requestFocus();
    _query.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _query.text.length,
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String hint,
    FocusNode? focusNode,
    void Function(String)? onChanged,
    void Function()? onSubmit,
    void Function()? onShiftSubmit,
    VoidCallback? onArrowDown,
    VoidCallback? onArrowUp,
  }) {
    return SizedBox(
      width: 168,
      height: 28,
      child: Focus(
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent) {
            // Shift+Enter → 上一个（TextField 自身只回调 onSubmitted）。
            if (event.logicalKey == LogicalKeyboardKey.enter &&
                HardwareKeyboard.instance.isShiftPressed &&
                onShiftSubmit != null) {
              onShiftSubmit();
              return KeyEventResult.handled;
            }
            // ↓ 下一个 / ↑ 上一个（ui-editor.md §查找与替换：
            // Enter/↓ 下一个、Shift+Enter/↑ 上一个，循环回绕）。
            if (event.logicalKey == LogicalKeyboardKey.arrowDown &&
                onArrowDown != null) {
              onArrowDown();
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowUp &&
                onArrowUp != null) {
              onArrowUp();
              return KeyEventResult.handled;
            }
          }
          return KeyEventResult.ignored;
        },
        child: ZzTextField(
          controller: controller,
          hint: hint,
          focusNode: focusNode,
          compact: true,
          fontSize: 12.5,
          onChanged: onChanged,
          onSubmitted: onSubmit == null ? null : (_) => onSubmit(),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    final hasQuery = _query.text.isNotEmpty;
    final hasMatch = widget.matchCount > 0;
    final counter = !hasQuery
        ? ''
        : hasMatch
        ? '${widget.currentIndex + 1}/${widget.matchCount}'
        : '无结果';
    return GlassSurface(
      radius: 6,
      shadow: true,
      color: appColors.surfaceRaised,
      border: Border.all(color: colors.outline),
      padding: const EdgeInsets.all(6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ZzIconButton(
                icon: _showReplace ? Icons.expand_less : Icons.expand_more,
                tooltip: _showReplace ? '收起替换' : '展开替换',
                active: _showReplace,
                size: 15,
                onPressed: () => setState(() => _showReplace = !_showReplace),
              ),
              const SizedBox(width: 4),
              _field(
                controller: _query,
                hint: '查找',
                focusNode: _queryFocus,
                onChanged: (v) {
                  widget.onQueryChanged(v);
                  setState(() {}); // 计数/按钮态刷新
                },
                onSubmit: widget.onNext,
                onShiftSubmit: widget.onPrev,
                onArrowDown: widget.onNext,
                onArrowUp: widget.onPrev,
              ),
              const SizedBox(width: 6),
              SizedBox(
                width: 52,
                height: 28,
                child: Center(
                  child: Text(
                    counter,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: hasMatch
                          ? colors.onSurfaceVariant
                          : appColors.textTertiary,
                    ),
                  ),
                ),
              ),
              ZzIconButton(
                icon: Icons.keyboard_arrow_up,
                tooltip: '上一个 (Shift+Enter)',
                size: 15,
                onPressed: hasMatch ? widget.onPrev : null,
              ),
              ZzIconButton(
                icon: Icons.keyboard_arrow_down,
                tooltip: '下一个 (Enter)',
                size: 15,
                onPressed: hasMatch ? widget.onNext : null,
              ),
              ZzIconButton(
                icon: Icons.close,
                tooltip: '关闭 (Esc)',
                size: 15,
                onPressed: widget.onClose,
              ),
            ],
          ),
          // 替换行展开/收起：AnimatedSize 120ms ease-out（design.md §5.4）。
          // 折叠态用零尺寸占位：FindBar 处于编辑区 Stack 的 loose 约束下，
          // width: double.infinity 会拿到无界宽度直接布局报错。
          AnimatedSize(
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOut,
            alignment: Alignment.topLeft,
            child: !_showReplace
                ? const SizedBox(width: 0, height: 0)
                : Padding(
                    // 折叠行与替换行的固定间距（原 SizedBox(height:6)）。
                    padding: const EdgeInsets.only(top: 6),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(width: 30),
                        _field(
                          controller: _replacement,
                          hint: '替换为',
                          onSubmit: () => widget.onReplace(_replacement.text),
                        ),
                        const SizedBox(width: 6),
                        TextButton(
                          onPressed: hasMatch
                              ? () => widget.onReplace(_replacement.text)
                              : null,
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: const Size(0, 28),
                          ),
                          child: const Text(
                            '替换',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                        TextButton(
                          onPressed: hasMatch
                              ? () => widget.onReplaceAll(_replacement.text)
                              : null,
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: const Size(0, 28),
                          ),
                          child: const Text(
                            '全部替换',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
