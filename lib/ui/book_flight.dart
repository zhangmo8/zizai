/// 书架 → 编辑器的「书名飞行」共享元素动画。
///
/// App 门控是声明式切页（currentNotebook != null → Shell），不走 Navigator，
/// 所以 Hero 用不了：这里在根 Overlay 上手动飞一个标题副本，从卡片标题的
/// 全局矩形飞到编辑器顶栏笔记本名的全局矩形，逐帧重新测量落点，门控的
/// 淡入/位移不会让落点漂移。测试环境直接跳过，避免飞行副本干扰 finder。
library;

import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';

import 'motion.dart';
import 'typography.dart';
import '../util/platform.dart' show isRunningInFlutterTest;

/// 编辑器顶栏「笔记本名」的落点（同一时刻只有一个编辑器）。
final GlobalKey zzEditorNotebookTitleKey = GlobalKey(
  debugLabel: 'editor-notebook-title',
);

Rect? zzGlobalRect(GlobalKey key) {
  final object = key.currentContext?.findRenderObject();
  if (object is! RenderBox || !object.hasSize) return null;
  return object.localToGlobal(Offset.zero) & object.size;
}

OverlayEntry? _activeFlight;

/// 打开笔记本：先取卡片标题矩形，再切页，下一帧测到编辑器落点后起飞。
void zzOpenNotebookWithFlight({
  required BuildContext context,
  required GlobalKey titleKey,
  required String title,
  required VoidCallback onOpen,
  double startFontSize = 18,
}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  final from = zzGlobalRect(titleKey);
  onOpen();
  if (isRunningInFlutterTest || overlay == null || from == null) return;
  if (title.trim().isEmpty) return;

  // 门控切页后编辑器可能还要一两帧才落位（首次进入还要等章节选择），
  // 逐帧重试直到量到落点；超时则放弃，避免过一会儿突然飞出一个旧标题。
  final deadline = DateTime.now().add(const Duration(milliseconds: 600));

  void launch() {
    if (!overlay.mounted) return;
    final to = zzGlobalRect(zzEditorNotebookTitleKey);
    if (to == null) {
      if (DateTime.now().isBefore(deadline)) {
        WidgetsBinding.instance.addPostFrameCallback((_) => launch());
      }
      return;
    }
    _activeFlight?.remove();
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => _BookTitleFlight(
        from: from,
        to: to,
        text: title,
        startFontSize: startFontSize,
        onEnd: () {
          entry.remove();
          if (identical(_activeFlight, entry)) _activeFlight = null;
        },
      ),
    );
    _activeFlight = entry;
    overlay.insert(entry);
  }

  WidgetsBinding.instance.addPostFrameCallback((_) => launch());
}

class _BookTitleFlight extends StatelessWidget {
  const _BookTitleFlight({
    required this.from,
    required this.to,
    required this.text,
    required this.startFontSize,
    required this.onEnd,
  });

  final Rect from;
  final Rect to;
  final String text;
  final double startFontSize;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return IgnorePointer(
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(begin: 0, end: 1),
        duration: ZzMotion.flight,
        curve: ZzMotion.flightCurve,
        onEnd: onEnd,
        builder: (context, t, _) {
          // 落点每帧重测：门控切页的淡入/上移结束后，标题正好贴住顶栏。
          final target = zzGlobalRect(zzEditorNotebookTitleKey) ?? to;
          final rect = Rect.lerp(from, target, t)!;
          final size = lerpDouble(startFontSize, 13, t)!;
          final opacity = t < 0.85 ? 1.0 : ((1 - t) / 0.15).clamp(0.0, 1.0);
          return Stack(
            // Overlay 给的是宽松约束；没有非定位子项时 Stack 会被压成 0，
            // 飞行层就整个被裁掉。SizedBox.expand 撑满整屏。
            fit: StackFit.expand,
            children: [
              const SizedBox.expand(),
              Positioned(
                left: rect.left,
                top: rect.center.dy - size * 0.72,
                child: Opacity(
                  opacity: opacity,
                  child: Text(
                    text,
                    maxLines: 1,
                    softWrap: false,
                    style: zzSerifText(
                      size,
                      weight: FontWeight.w600,
                      color: Color.lerp(
                        colors.onSurface,
                        colors.onSurfaceVariant,
                        t,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
