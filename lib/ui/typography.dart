/// 书籍气质的衬线字体 token（书架标题、书脊首字、编辑器标题）。
///
/// Songti SC 随 macOS 提供；Windows/Linux 走 SimSun / Noto Serif CJK 回退，
/// 都没有时落到系统 serif，保证大字号标题不会退化成无衬线。
library;

import 'package:flutter/painting.dart';

const String zzSerifFamily = 'Songti SC';
const List<String> zzSerifFallback = [
  'SimSun',
  'Noto Serif CJK SC',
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
