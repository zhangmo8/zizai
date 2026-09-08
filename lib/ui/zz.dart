/// Zz 共享控件（Notion 风格）：下拉选择、开关、滑杆、按钮、输入框、确认弹窗、toast。
///
/// 设计依据：design.md §2-§4（token、圆角三档 4/6/8、控件规范）。
/// 全部为自绘/Material 实现，不引入任何 Cupertino 组件。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;

import '../app.dart' show appColorsOf;

// ── 下拉选择（替代 CupertinoActionSheet 选择器）──────────────

/// 锚定在触发器下方的下拉菜单：6px 圆角浮层、条目 hover 高亮、当前项 ✓。
class ZzSelect<T> extends StatelessWidget {
  const ZzSelect({
    super.key,
    required this.value,
    required this.display,
    required this.options,
    required this.onChanged,
  });

  final T value;
  final String display;
  final List<({String label, T value})> options;
  final ValueChanged<T> onChanged;

  Future<void> _open(BuildContext context) async {
    final colors = Theme.of(context).colorScheme;
    final picked = await showMenu<T>(
      context: context,
      position: zzAnchorMenuRect(context),
      constraints: const BoxConstraints(minWidth: 160, maxWidth: 280),
      menuPadding: const EdgeInsets.symmetric(vertical: 4),
      items: [
        for (final o in options)
          PopupMenuItem<T>(
            value: o.value,
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    o.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: colors.onSurface),
                  ),
                ),
                if (o.value == value)
                  Icon(Icons.check, size: 15, color: colors.onSurface),
              ],
            ),
          ),
      ],
    );
    if (picked != null) onChanged(picked);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    return _HoverBox(
      borderRadius: 4,
      onTap: () => _open(context),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              display,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: colors.onSurface),
            ),
          ),
          const SizedBox(width: 5),
          Icon(Icons.expand_more, size: 14, color: appColors.textTertiary),
        ],
      ),
    );
  }
}

// ── 开关 ─────────────────────────────────────────────────────

/// 小型 toggle（30×18）：off 灰 / on accent，120ms 位移动画。
/// hover/pressed 两态（design.md §5.4）：在轨道原色上加深（hover 黑 12%、
/// pressed 黑 26%，与 ZzButton.primary 同一处理）。
class ZzSwitch extends StatelessWidget {
  const ZzSwitch({super.key, required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ZzPressable(
      onTap: () => onChanged(!value),
      builder: (context, hover, pressed) {
        final trackColor = value
            ? colors.primary
            : colors.onSurface.withValues(alpha: 0.22);
        return AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          width: 30,
          height: 18,
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            color: pressed
                ? Color.alphaBlend(Colors.black26, trackColor)
                : hover
                ? Color.alphaBlend(Colors.black12, trackColor)
                : trackColor,
            borderRadius: BorderRadius.circular(9),
          ),
          child: AnimatedAlign(
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOut,
            alignment: value ? Alignment.centerRight : Alignment.centerLeft,
            child: Container(
              width: 14,
              height: 14,
              decoration: const BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
              ),
            ),
          ),
        );
      },
    );
  }
}

// ── 滑杆 ─────────────────────────────────────────────────────

/// 细轨道 4px + 12px 圆点滑杆（替代 CupertinoSlider）。
class ZzSlider extends StatelessWidget {
  const ZzSlider({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    this.divisions,
    required this.onChanged,
    this.onChangeEnd,
  });

  final double value;
  final double min;
  final double max;
  final int? divisions;
  final ValueChanged<double> onChanged;

  /// 松手回调：连续拖动场景用它把最终值一次性落盘（onChanged 只做内存
  /// 预览，避免每 tick 全量写 settings 表），如设置页字号/行距滑杆。
  final ValueChanged<double>? onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SliderTheme(
      data: SliderThemeData(
        trackHeight: 4,
        activeTrackColor: colors.primary,
        inactiveTrackColor: colors.onSurface.withValues(alpha: 0.12),
        thumbColor: Colors.white,
        thumbShape: const RoundSliderThumbShape(
          enabledThumbRadius: 6,
          elevation: 1,
          pressedElevation: 2,
        ),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
        overlayColor: colors.primary.withValues(alpha: 0.08),
        tickMarkShape: SliderTickMarkShape.noTickMark,
      ),
      child: Slider(
        value: value.clamp(min, max),
        min: min,
        max: max,
        divisions: divisions,
        onChanged: onChanged,
        onChangeEnd: onChangeEnd,
      ),
    );
  }
}

// ── 按钮 ─────────────────────────────────────────────────────

enum ZzButtonVariant { primary, secondary, link }

/// Notion 式按钮：primary accent 底 / secondary 边框 / link 纯文字，
/// busy 时按钮内 spinner 替换文字（异步反馈规范 design.md §5.4）。
class ZzButton extends StatefulWidget {
  const ZzButton._({
    required this.label,
    required this.onPressed,
    required this.variant,
    this.color,
    this.busy = false,
  });

  factory ZzButton.primary({
    required String label,
    required VoidCallback? onPressed,
    bool busy = false,
  }) => ZzButton._(
    label: label,
    onPressed: onPressed,
    variant: ZzButtonVariant.primary,
    busy: busy,
  );

  factory ZzButton.secondary({
    required String label,
    required VoidCallback? onPressed,
    Color? color,
    bool busy = false,
  }) => ZzButton._(
    label: label,
    onPressed: onPressed,
    variant: ZzButtonVariant.secondary,
    color: color,
    busy: busy,
  );

  factory ZzButton.link({
    required String label,
    required VoidCallback? onPressed,
    Color? color,
  }) => ZzButton._(
    label: label,
    onPressed: onPressed,
    variant: ZzButtonVariant.link,
    color: color,
  );

  final String label;
  final VoidCallback? onPressed;
  final ZzButtonVariant variant;
  final Color? color;
  final bool busy;

  @override
  State<ZzButton> createState() => _ZzButtonState();
}

class _ZzButtonState extends State<ZzButton> {
  bool _hover = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    final enabled = widget.onPressed != null && !widget.busy;
    final primary = widget.variant == ZzButtonVariant.primary;
    final link = widget.variant == ZzButtonVariant.link;
    final foreground =
        widget.color ?? (primary ? colors.onPrimary : colors.onSurfaceVariant);
    Color background;
    if (!enabled) {
      background = link ? Colors.transparent : appColors.callout;
    } else if (primary) {
      background = _pressed
          ? Color.alphaBlend(Colors.black26, colors.primary)
          : _hover
          ? Color.alphaBlend(Colors.black12, colors.primary)
          : colors.primary;
    } else if (link) {
      background = _hover ? appColors.surfaceHover : Colors.transparent;
    } else {
      background = _pressed
          ? appColors.rowSelected
          : _hover
          ? appColors.surfaceHover
          : appColors.callout;
    }
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
        onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
        onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
        onTap: enabled ? widget.onPressed : null,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 100),
          padding: link
              ? const EdgeInsets.symmetric(horizontal: 6, vertical: 4)
              : const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: background,
            border: link || primary
                ? null
                : Border.all(
                    color: enabled
                        ? colors.outline
                        : colors.outline.withValues(alpha: 0.6),
                  ),
            borderRadius: BorderRadius.circular(4),
          ),
          child: widget.busy
              ? SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: primary ? colors.onPrimary : colors.primary,
                  ),
                )
              : Text(
                  widget.label,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.3,
                    fontWeight: FontWeight.w500,
                    color: enabled
                        ? foreground
                        : colors.onSurfaceVariant.withValues(alpha: 0.45),
                  ),
                ),
        ),
      ),
    );
  }
}

// ── 输入框 ───────────────────────────────────────────────────

/// Notion 式输入框：浅底、无边框，focus 时 accent 1px 描边。
///
/// 全应用统一入口：单行默认 28–32px 垂直居中，多行（[expands] 或
/// [maxLines]>1）顶对齐；空 hint 转 null，避免空字符串 hint 让文本下移
/// ~1.6px 破坏与同行按钮的水平居中对齐。
class ZzTextField extends StatelessWidget {
  const ZzTextField({
    super.key,
    required this.controller,
    required this.hint,
    this.obscure = false,
    this.keyboardType,
    this.focusNode,
    this.enabled = true,
    this.autofocus = false,
    this.error = false,
    this.compact = false,
    this.maxLines = 1,
    this.expands = false,
    this.fontSize = 13,
    this.lineHeight,
    this.contentPadding,
    this.textInputAction,
    this.onSubmitted,
    this.onChanged,
    this.onEditingComplete,
    this.suffix,
  });

  final TextEditingController controller;
  final String hint;
  final bool obscure;
  final TextInputType? keyboardType;
  final FocusNode? focusNode;
  final bool enabled;
  final bool autofocus;
  final bool compact;

  /// 错误态：描边转 danger（行内命名冲突等即时校验用）。
  final bool error;

  /// 行数：1 = 单行；null / [expands] = 多行文本区。
  final int? maxLines;

  /// 填满父级高度（配合 `maxLines: null`，如章节备注面板）。
  final bool expands;

  /// 字号（默认 13；查找条用 12.5）。
  final double fontSize;

  /// 行高倍数（仅多行文本区常用，如备注面板 1.6）。
  final double? lineHeight;

  /// 内部内边距（默认 水平 8、垂直 0 —— 垂直 0 保证单行文本在定高内居中）。
  final EdgeInsets? contentPadding;

  final TextInputAction? textInputAction;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onChanged;
  final VoidCallback? onEditingComplete;

  /// 输入框尾部小部件（如筛选框的清除按钮）；null 不显示。
  final Widget? suffix;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    final radius = BorderRadius.circular(4);
    final singleLine = !expands && maxLines == 1;
    // 空 hint 转 null：InputDecorator 遇到空字符串 hintText 会额外保留
    // 垂直空间，把文本整体下移 ~1.6px，与同行按钮不再水平居中。
    final resolvedHint = hint.isEmpty ? null : hint;
    final field = TextField(
      controller: controller,
      focusNode: focusNode,
      keyboardType: keyboardType,
      obscureText: obscure,
      enabled: enabled,
      autofocus: autofocus,
      maxLines: expands ? null : maxLines,
      expands: expands,
      textInputAction: textInputAction,
      // 单行垂直居中、多行顶对齐 —— 统一处理所有输入框的对齐。
      textAlignVertical: singleLine
          ? TextAlignVertical.center
          : TextAlignVertical.top,
      style: TextStyle(
        fontSize: fontSize,
        height: lineHeight,
        color: colors.onSurface,
      ),
      cursorColor: colors.primary,
      cursorWidth: 2,
      cursorRadius: const Radius.circular(1),
      decoration: InputDecoration(
        // 不用 isDense：isDense 会把单行文本往上推 ~4px（Flutter 行为），
        // 破坏水平居中对齐；改用 vertical:0 contentPadding 居中。
        filled: true,
        fillColor: appColors.callout,
        hintText: resolvedHint,
        hintStyle: TextStyle(fontSize: fontSize, color: appColors.textTertiary),
        contentPadding:
            contentPadding ?? const EdgeInsets.symmetric(horizontal: 8),
        suffix: suffix,
        enabledBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: error ? BorderSide(color: colors.error) : BorderSide.none,
        ),
        disabledBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: error ? colors.error : colors.primary),
        ),
      ),
      onSubmitted: onSubmitted,
      onChanged: onChanged,
      onEditingComplete: onEditingComplete,
    );
    // 高度规则（design.md §4：控件 28–32px）：父给有界高度则继承，
    // 与同行按钮等元素天然对齐；否则回退 compact 28 / 常规 32 定高。
    return LayoutBuilder(
      builder: (context, constraints) {
        final height = constraints.hasBoundedHeight
            ? constraints.maxHeight
            : (compact ? 28.0 : 32.0);
        return SizedBox(height: height, child: field);
      },
    );
  }
}

// ── 确认弹窗 ─────────────────────────────────────────────────

/// 居中小卡片确认弹窗（替代 CupertinoAlertDialog）。返回 true = 确认。
Future<bool> zzConfirm(
  BuildContext context, {
  required String title,
  required String message,
  String cancelLabel = '取消',
  String confirmLabel = '确认',
  bool danger = false,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (context) {
      final colors = Theme.of(context).colorScheme;
      return AlertDialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(6),
          side: BorderSide(color: colors.outline),
        ),
        insetPadding: const EdgeInsets.all(24),
        contentPadding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
        titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
        actionsPadding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
        title: Text(title),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340),
          child: Text(message, style: const TextStyle(height: 1.5)),
        ),
        actions: [
          ZzButton.link(
            label: cancelLabel,
            onPressed: () => Navigator.of(context).pop(false),
          ),
          ZzButton.link(
            label: confirmLabel,
            color: danger ? colors.error : colors.primary,
            onPressed: () => Navigator.of(context).pop(true),
          ),
        ],
      );
    },
  );
  return result == true;
}

// ── Toast ────────────────────────────────────────────────────

/// 当前展示中的 toast（entry + state key，替换/到点时触发其退场动画）。
(OverlayEntry, GlobalKey<_ZzToastViewState>)? _activeToast;

/// 底部居中 toast：深底白字，2.5s 自动消失，入场/退场各 150ms 渐隐渐显
/// （异步操作结果反馈）。基于 Overlay，不依赖 Scaffold（桌面壳层无 Scaffold）。
///
/// 单例不堆叠：连续操作时旧 toast 先走 150ms 淡出退场、结束后再挂新的，
/// 避免旧 toast 被瞬移顶掉。
void showZzToast(BuildContext context, String message, {bool error = false}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;

  void mount() {
    if (!overlay.mounted) return;
    final key = GlobalKey<_ZzToastViewState>();
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => _ZzToastView(
        key: key,
        message: message,
        error: error,
        // 退场动画结束（onEnd 不在 build 期）后摘除浮层。
        onExited: () {
          if (entry.mounted) entry.remove();
        },
      ),
    );
    _activeToast = (entry, key);
    overlay.insert(entry);
    Future<void>.delayed(const Duration(milliseconds: 2500), () {
      final active = _activeToast;
      if (active != null && identical(active.$1, entry)) {
        _activeToast = null;
        active.$2.currentState?.beginExit();
      }
    });
  }

  final old = _activeToast;
  if (old != null && old.$1.mounted) {
    // 替换：先让旧 toast 淡出（150ms），退场完成后再挂新的（单例不堆叠）。
    _activeToast = null;
    old.$2.currentState?.beginExit();
    Future<void>.delayed(const Duration(milliseconds: 150), mount);
  } else {
    mount();
  }
}

/// toast 浮层视图：入场 150ms（上移 8px + 渐显），退场 150ms（下移 + 渐隐）。
class _ZzToastView extends StatefulWidget {
  const _ZzToastView({
    super.key,
    required this.message,
    required this.error,
    required this.onExited,
  });

  final String message;
  final bool error;
  final VoidCallback onExited;

  @override
  State<_ZzToastView> createState() => _ZzToastViewState();
}

class _ZzToastViewState extends State<_ZzToastView> {
  /// 首帧后置 true 触发入场动画。
  bool _shown = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _shown = true);
    });
  }

  /// 开始退场（150ms 淡出）；可重复调用（幂等）。
  void beginExit() {
    if (mounted && _shown) setState(() => _shown = false);
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Positioned(
      bottom: 56,
      left: 0,
      right: 0,
      child: IgnorePointer(
        child: Center(
          child: AnimatedOpacity(
            opacity: _shown ? 1 : 0,
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOut,
            // 渐隐动画结束时回调摘除浮层；入场结束时也会触发 onEnd，
            // 以 !_shown 区分（此时不动浮层）。
            onEnd: () {
              if (!_shown) widget.onExited();
            },
            child: AnimatedSlide(
              // 0.25 ≈ 单行 toast 高度的 8px 上浮量（与旧入场动效一致）。
              offset: _shown ? Offset.zero : const Offset(0, 0.25),
              duration: const Duration(milliseconds: 150),
              curve: Curves.easeOut,
              child: Container(
                constraints: const BoxConstraints(maxWidth: 560),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: dark
                      ? const Color(0xFF3A3A38)
                      : const Color(0xFF37352F),
                  borderRadius: BorderRadius.circular(6),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x1A000000),
                      blurRadius: 12,
                      offset: Offset(0, 4),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.error) ...[
                      const Icon(
                        Icons.error_outline,
                        size: 15,
                        color: Color(0xFFFF7369),
                      ),
                      const SizedBox(width: 7),
                    ],
                    Flexible(
                      child: Text(
                        widget.message,
                        // 长文案（路径/版本串等）截断显示，避免 Text 溢出标记。
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          color: Colors.white,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── 图标按钮 ─────────────────────────────────────────────────

/// 图标按钮（Notion chrome）：28×28、4px 圆角，tertiary icon（hover 转
/// primary 文字色），hover/pressed 背景反馈；**必须带 tooltip**（§4/§5.4）。
///
/// [active] 标记「已开启」态（如侧边栏显隐、大纲展开）：rowSelected 底 +
/// onSurface 图标，hover 底优先于 active 底。
class ZzIconButton extends StatefulWidget {
  const ZzIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.size = 18,
    this.badge = false,
    this.active = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final double size;

  /// 右上角 accent 小圆点角标（如更新可用提示）。
  final bool badge;

  /// 已开启/选中态（视觉：rowSelected 底 + onSurface 图标）。
  final bool active;

  @override
  State<ZzIconButton> createState() => _ZzIconButtonState();
}

class _ZzIconButtonState extends State<ZzIconButton> {
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    return Tooltip(
      message: widget.tooltip,
      // hover/pressed 两态收敛到 ZzPressable（§5.4 通则的参考实现）。
      child: ZzPressable(
        onTap: widget.onPressed,
        builder: (context, hover, pressed) => AnimatedContainer(
          duration: const Duration(milliseconds: 100),
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: pressed
                ? appColors.rowSelected
                : hover
                ? appColors.surfaceHover
                : widget.active
                ? appColors.rowSelected
                : Colors.transparent,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Stack(
            // 非 Positioned 的 Icon 需居中：ec6ce37 加角标引入 Stack 后曾
            // 遗漏 alignment，默认 topStart 使 icon 贴左上角（回归）。
            alignment: Alignment.center,
            clipBehavior: Clip.none,
            children: [
              Icon(
                widget.icon,
                size: widget.size,
                color: widget.onPressed == null
                    ? appColors.textTertiary
                    : widget.active || hover
                    ? colors.onSurface
                    : colors.onSurfaceVariant,
              ),
              if (widget.badge)
                Positioned(
                  top: -2,
                  right: -2,
                  child: Container(
                    key: const ValueKey('zz-icon-badge'),
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: colors.primary,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: appColors.surfaceRaised,
                        width: 1,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── 浮层通用件 ───────────────────────────────────────────────

/// 触发器正下方锚定的 showMenu 位置（[gap] 为菜单与触发器的间距）。
/// ZzSelect 与侧边栏行菜单共用同一换算，避免 RenderBox→RelativeRect
/// 公式多处手抄后间距漂移。
RelativeRect zzAnchorMenuRect(BuildContext context, {double gap = 4}) {
  final box = context.findRenderObject()! as RenderBox;
  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
  final origin = box.localToGlobal(Offset.zero, ancestor: overlay);
  return RelativeRect.fromLTRB(
    origin.dx,
    origin.dy + box.size.height + gap,
    overlay.size.width - origin.dx - box.size.width,
    0,
  );
}

/// 居中对话框的响应式尺寸：可用宽高减去安全边距后夹到 [minW, maxW] /
/// [minH, maxH]。全书搜索/版本历史/字数分布等弹窗共用同一公式。
Size zzDialogSize(
  BuildContext context, {
  required double minW,
  required double maxW,
  required double minH,
  required double maxH,
}) {
  final size = MediaQuery.sizeOf(context);
  return Size(
    (size.width - 48).clamp(minW, maxW),
    (size.height - 96).clamp(minH, maxH),
  );
}

/// Esc 关闭包装：子树持有焦点时按 Esc 触发 [onEscape]。
/// 查找条、行内重命名等浮层的统一关闭通道。
class EscapeFocus extends StatelessWidget {
  const EscapeFocus({super.key, required this.onEscape, required this.child});

  final VoidCallback onEscape;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Focus(
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          onEscape();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: child,
    );
  }
}

// ── 内部：hover 反馈容器 ─────────────────────────────────────

/// hover/pressed 两态背景容器（ZzSelect 触发器等）。
/// 由通用 [ZzPressable] 承载状态，pressed 底色用 rowSelected（bg-active 级）。
class _HoverBox extends StatelessWidget {
  const _HoverBox({
    required this.child,
    required this.onTap,
    required this.borderRadius,
    this.padding,
  });

  final Widget child;
  final VoidCallback onTap;
  final double borderRadius;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final appColors = appColorsOf(context);
    return ZzPressable(
      onTap: onTap,
      builder: (context, hover, pressed) => AnimatedContainer(
        duration: const Duration(milliseconds: 100),
        padding: padding,
        decoration: BoxDecoration(
          color: pressed
              ? appColors.rowSelected
              : hover
              ? appColors.surfaceHover
              : Colors.transparent,
          borderRadius: BorderRadius.circular(borderRadius),
        ),
        child: child,
      ),
    );
  }
}

// ── 通用：hover/pressed 两态容器 ─────────────────────────────

/// 可点自绘控件的 hover/pressed 两态容器（design.md §5.4：可点元素必须有
/// hover / pressed 两态背景反馈）。
///
/// 全局主题 NoSplash + transparent 高亮（app.dart），InkWell 无可视按压
/// 反馈，自绘控件统一用它包一层：MouseRegion 管 hover、GestureDetector 管
/// pressed，[builder] 按状态绘制底色与容器（惯例 hover = surfaceHover、
/// pressed = rowSelected 即 bg-active 级；accent 底控件用 alphaBlend 加深）。
/// 100-150ms ease-out 过渡由调用方自己的 AnimatedContainer 承担。
/// 侧边栏行等其它模块可复用（无需侵入本文件的控件）。
class ZzPressable extends StatefulWidget {
  const ZzPressable({
    super.key,
    required this.builder,
    this.onTap,
    this.cursor = SystemMouseCursors.click,
    this.behavior = HitTestBehavior.opaque,
  });

  /// [hover] / [pressed] 为当前两态；底色与容器外观由调用方绘制。
  final Widget Function(BuildContext context, bool hover, bool pressed) builder;

  /// 点击回调；null = 禁用态：不响应点击、无按压反馈、光标回落。
  final VoidCallback? onTap;

  final MouseCursor cursor;
  final HitTestBehavior behavior;

  @override
  State<ZzPressable> createState() => _ZzPressableState();
}

class _ZzPressableState extends State<ZzPressable> {
  bool _hover = false;
  bool _pressed = false;

  bool get _enabled => widget.onTap != null;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: _enabled ? widget.cursor : MouseCursor.defer,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: widget.behavior,
        onTapDown: _enabled ? (_) => setState(() => _pressed = true) : null,
        onTapUp: _enabled ? (_) => setState(() => _pressed = false) : null,
        onTapCancel: _enabled ? () => setState(() => _pressed = false) : null,
        onTap: widget.onTap,
        child: widget.builder(context, _hover, _pressed),
      ),
    );
  }
}
