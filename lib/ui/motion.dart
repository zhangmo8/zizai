/// 全应用动效 token：短促、ease-out、无弹跳（design.md §5.4）。
///
/// 状态反馈统一走这里的时间/曲线，避免各页面各写一套魔法数字。
library;

import 'package:flutter/animation.dart' show Curve, Curves;

class ZzMotion {
  const ZzMotion._();

  /// 行级状态（hover/pressed、勾选、颜色过渡）。
  static const Duration fast = Duration(milliseconds: 120);

  /// 常规元素（按钮、卡片、图标切换）。
  static const Duration base = Duration(milliseconds: 160);

  /// 面板/页面级（侧边栏、大纲、整页切换）。
  static const Duration slow = Duration(milliseconds: 200);

  /// 共享元素飞行（书架 → 编辑器标题）。
  static const Duration flight = Duration(milliseconds: 260);

  static const Curve curve = Curves.easeOutCubic;

  /// 退场用略快的 ease-in，避免“拖尾巴”。
  static const Curve curveOut = Curves.easeInCubic;

  /// 共享元素飞行：两端都 eased，落点更稳。
  static const Curve flightCurve = Curves.easeInOutCubic;
}
