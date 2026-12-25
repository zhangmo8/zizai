/// 书籍气质的衬线字体 token（书架标题、书脊首字、编辑器标题）。
///
/// Songti SC 随 macOS 提供；Windows/Linux 走 SimSun / Noto Serif CJK 回退，
/// 都没有时落到系统 serif，保证大字号标题不会退化成无衬线。
library;

import 'package:flutter/painting.dart';

/// 界面字体（菜单、侧边栏、设置页等所有非编辑器文字）。
///
/// 不能留 null：Flutter 引擎在 Windows 上的默认字体清单以 Segoe UI 打头、
/// 不含 CJK，中文会因字形缺失而显示为豆腐块或问号。这里显式给出一个
/// 「macOS 命中 PingFang / Windows 命中 YaHei」的栈，两端都不依赖运气。
const String zzUiFamily = 'PingFang SC';
const List<String> zzUiFallback = const [
  'Microsoft YaHei UI',
  'Microsoft YaHei',
  'Noto Sans CJK SC',
  'Segoe UI',
  'sans-serif',
];

/// 用户在设置里选的界面字体；空串 = 内置栈。
///
/// 返回的 family 会直接喂给 [ThemeData.fontFamily]。用户显式选字体时
/// 不再附带 fallback，避免覆盖其选择（与编辑器字体行为一致）。
String? zzUiFontFamily(String configured) =>
    configured.trim().isEmpty ? zzUiFamily : configured;

const String zzSerifFamily = 'Songti SC';
const List<String> zzSerifFallback = [
  'Noto Serif CJK SC',
  'Source Han Serif SC',
  'SimSun',
  'serif',
];

TextStyle zzSerifText(
  double size, {
  FontWeight weight = FontWeight.w500,
  Color? color,
  double? height,
  double? letterSpacing,
}) {
  return TextStyle(
    fontSize: size,
    fontWeight: weight,
    color: color,
    height: height,
    letterSpacing: letterSpacing,
    fontFamily: zzSerifFamily,
    fontFamilyFallback: zzSerifFallback,
  );
}
