/// Incipit / Cosmofi 风格色板：暖中性材质 + 六组低饱和强调色。
///
/// 设计来源：Incipit（https://github.com/caelyreth/incipit）的 Brand 与主题
/// 规范。只借鉴视觉语言，不复制其代码或素材（AGPL-3.0 仅约束其源码/品牌）。
///
/// 原则：不用纯白纯黑；背景（background）比页面（page）深一档，浮层
/// （elevated）再亮一档，内嵌（inset）比页面深一档；状态一律用文字墨的
/// alpha 叠加，而不是另一套灰色。
library;

import 'package:flutter/material.dart';

/// 六组强调色家族（Cosmofi 命名）。
enum AccentFamily {
  halo('Halo', '暮紫'),
  afterglow('Afterglow', '余晖'),
  remnant('Remnant', '残粉'),
  unripe('Unripe', '未熟'),
  life('Life', '生机'),
  regolith('Regolith', '浮土');

  const AccentFamily(this.label, this.zh);

  final String label;
  final String zh;

  String get display => '$label · $zh';
}

/// 一组色阶：surface 是它的浅底，muted 是它的中间调，foreground 是文字/图标
/// 可读的主色，emphasis 是强调（分隔线、下划线、当前项）。
@immutable
class InkFamily {
  const InkFamily({
    required this.surface,
    required this.muted,
    required this.foreground,
    required this.emphasis,
  });

  final Color surface;
  final Color muted;
  final Color foreground;
  final Color emphasis;

  InkFamily lerp(InkFamily other, double t) => InkFamily(
    surface: Color.lerp(surface, other.surface, t)!,
    muted: Color.lerp(muted, other.muted, t)!,
    foreground: Color.lerp(foreground, other.foreground, t)!,
    emphasis: Color.lerp(emphasis, other.emphasis, t)!,
  );
}

/// 一套完整材质与色阶。
@immutable
class IncipitPalette {
  const IncipitPalette({
    required this.dark,
    required this.background,
    required this.page,
    required this.elevated,
    required this.inset,
    required this.borderDefault,
    required this.borderSubtle,
    required this.textPrimary,
    required this.textEmphasis,
    required this.textMuted,
    required this.families,
    this.defaultAccent = AccentFamily.halo,
  });

  final bool dark;

  /// 外壳：侧栏、书架、设置页的底。
  final Color background;

  /// 纸张：编辑器、书架卡片、设置分组的底。
  final Color page;

  /// 浮层：菜单、弹窗、提示条。
  final Color elevated;

  /// 内嵌：输入框、代码底、预览卡片。
  final Color inset;

  final Color borderDefault;
  final Color borderSubtle;
  final Color textPrimary;
  final Color textEmphasis;
  final Color textMuted;

  /// 按 [AccentFamily.index] 排列。
  final List<InkFamily> families;
  final AccentFamily defaultAccent;

  InkFamily family(AccentFamily accent) => families[accent.index];

  Color get danger => family(AccentFamily.afterglow).foreground;
  Color get success => family(AccentFamily.life).foreground;
  Color get warning => family(AccentFamily.unripe).emphasis;
  Color get info => family(AccentFamily.halo).foreground;

  /// 状态墨：沿用一个色层的 alpha 叠加。
  Color ink([double alpha = 1]) => textPrimary.withValues(alpha: alpha);

  IncipitPalette lerp(IncipitPalette other, double t) => IncipitPalette(
    dark: t < 0.5 ? dark : other.dark,
    background: Color.lerp(background, other.background, t)!,
    page: Color.lerp(page, other.page, t)!,
    elevated: Color.lerp(elevated, other.elevated, t)!,
    inset: Color.lerp(inset, other.inset, t)!,
    borderDefault: Color.lerp(borderDefault, other.borderDefault, t)!,
    borderSubtle: Color.lerp(borderSubtle, other.borderSubtle, t)!,
    textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
    textEmphasis: Color.lerp(textEmphasis, other.textEmphasis, t)!,
    textMuted: Color.lerp(textMuted, other.textMuted, t)!,
    families: [
      for (var i = 0; i < families.length; i++)
        families[i].lerp(other.families[i], t),
    ],
    defaultAccent: t < 0.5 ? defaultAccent : other.defaultAccent,
  );
}

/// 深色默认：Starfield。
const IncipitPalette starfieldPalette = IncipitPalette(
  dark: true,
  background: Color(0xFF171716),
  page: Color(0xFF1B1B19),
  elevated: Color(0xFF252423),
  inset: Color(0xFF21201F),
  borderDefault: Color(0xFF2C2C2A),
  borderSubtle: Color(0xFF282826),
  textPrimary: Color(0xFFC1BFB3),
  textEmphasis: Color(0xFFD9D7CD),
  textMuted: Color(0xFF92918B),
  families: [
    InkFamily(
      surface: Color(0xFF2D2C3B),
      muted: Color(0xFF58566F),
      foreground: Color(0xFFA19EC2),
      emphasis: Color(0xFF8A83B0),
    ),
    InkFamily(
      surface: Color(0xFF3B2828),
      muted: Color(0xFF955B5D),
      foreground: Color(0xFFDC8789),
      emphasis: Color(0xFFCE7076),
    ),
    InkFamily(
      surface: Color(0xFF39282F),
      muted: Color(0xFF855B70),
      foreground: Color(0xFFC88DA5),
      emphasis: Color(0xFFBC728F),
    ),
    InkFamily(
      surface: Color(0xFF2D301F),
      muted: Color(0xFF5B6148),
      foreground: Color(0xFFA0A77B),
      emphasis: Color(0xFF8B965C),
    ),
    InkFamily(
      surface: Color(0xFF21322A),
      muted: Color(0xFF4B6A5A),
      foreground: Color(0xFF7DAD96),
      emphasis: Color(0xFF539579),
    ),
    InkFamily(
      surface: Color(0xFF382B1F),
      muted: Color(0xFF735940),
      foreground: Color(0xFFBD9976),
      emphasis: Color(0xFFB78658),
    ),
  ],
);

/// 浅色默认：Daybreak。
const IncipitPalette daybreakPalette = IncipitPalette(
  dark: false,
  background: Color(0xFFF3F2EF),
  page: Color(0xFFFCFCFA),
  elevated: Color(0xFFFEFEFD),
  inset: Color(0xFFEDEDEA),
  borderDefault: Color(0xFFDAD9D5),
  borderSubtle: Color(0xFFE7E6E3),
  textPrimary: Color(0xFF535248),
  textEmphasis: Color(0xFF45433D),
  textMuted: Color(0xFF6E6D68),
  families: [
    InkFamily(
      surface: Color(0xFFDDDBF0),
      muted: Color(0xFFAFAEC5),
      foreground: Color(0xFF696685),
      emphasis: Color(0xFF726C96),
    ),
    InkFamily(
      surface: Color(0xFFF0D7D7),
      muted: Color(0xFFBE8B8C),
      foreground: Color(0xFF9A5255),
      emphasis: Color(0xFFA5545A),
    ),
    InkFamily(
      surface: Color(0xFFEED7E0),
      muted: Color(0xFFC28CA6),
      foreground: Color(0xFF975172),
      emphasis: Color(0xFFA84B73),
    ),
    InkFamily(
      surface: Color(0xFFDDE0CC),
      muted: Color(0xFFA8B08F),
      foreground: Color(0xFF6A7038),
      emphasis: Color(0xFF69752A),
    ),
    InkFamily(
      surface: Color(0xFFCEE4D9),
      muted: Color(0xFF93AFA0),
      foreground: Color(0xFF4C7663),
      emphasis: Color(0xFF387562),
    ),
    InkFamily(
      surface: Color(0xFFECDBCC),
      muted: Color(0xFFC6A483),
      foreground: Color(0xFF8D6135),
      emphasis: Color(0xFF9B5F1E),
    ),
  ],
);

IncipitPalette paletteFor(Brightness brightness) =>
    brightness == Brightness.dark ? starfieldPalette : daybreakPalette;

AccentFamily accentFromName(String? name) => AccentFamily.values.firstWhere(
  (accent) => accent.name == name,
  orElse: () => AccentFamily.halo,
);
