/// App 装配：MaterialApp、路由、主题选择。
///
/// 视觉方向（2026-12 起）：Incipit / Cosmofi-inspired design system —— 暖中性
/// 材质、六组低饱和强调色、alpha 墨状态、低对比 hairline、纸张感页面。
/// 色板与 token 见 `ui/theme/incipit_palette.dart` 与根目录 design.md。
library;

import 'package:flutter/material.dart';

import 'core/backup/backup.dart';
import 'core/app_logger.dart';
import 'core/crash_journal.dart';
import 'core/snapshot_history.dart';
import 'core/update.dart';
import 'state/library_controller.dart';
import 'state/mcp_controller.dart';
import 'state/settings_controller.dart';
import 'ui/library_home.dart';
import 'ui/shell.dart';
import 'ui/theme/incipit_palette.dart';
import 'ui/typography.dart' show zzUiFallback, zzUiFamily, zzUiFontFamily;
import 'ui/zz.dart' show showZzToast;
import 'util/platform.dart' show isMacOS, isRunningInFlutterTest;

/// 应用门控：有当前笔记本 → 单书工作区 Shell；否则 → 笔记本管理层 LibraryHome。
///
/// 用 Navigator.pages 把两层做成两个路由，书名 Hero 才能跨页飞行；
/// 页面状态仍由 LibraryController.currentNotebook 声明式驱动：点书
/// openNotebook → push Shell；返回 closeNotebook → pop 回 LibraryHome。
/// 路由转场本身无动画（_NoTransitionPage），只留 Hero 的共享元素飞行。
///
/// 同时承载启动自动更新检查的可见化：main.dart 启动后异步 check() 一次，
/// 发现新版时状态切到 available —— 这里监听该状态，弹一次 toast 提示，
/// 用户无需手动进设置点「检查更新」。
class _AppGate extends StatefulWidget {
  const _AppGate({
    required this.library,
    required this.settings,
    this.journal,
    this.logger,
    this.backup,
    this.updateChecker,
    this.snapshots,
    this.mcp,
  });

  final LibraryController library;
  final SettingsController settings;
  final CrashJournal? journal;
  final AppLogger? logger;
  final BackupManager? backup;
  final UpdateChecker? updateChecker;
  final SnapshotHistory? snapshots;

  /// 本地 MCP 服务控制器（null = 未接线，如测试）。
  final McpController? mcp;

  @override
  State<_AppGate> createState() => _AppGateState();
}

class _AppGateState extends State<_AppGate> {
  /// 本次启动已提示过新版（避免监听器重复弹）。
  bool _updateToastShown = false;

  /// 两层路由的 Navigator，系统返回键由外层 PopScope 转发到这里。
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    widget.updateChecker?.status.addListener(_maybeNotifyUpdate);
    // 启动检查可能先于首帧完成，挂载时直接兜底一次。
    _maybeNotifyUpdate();
  }

  @override
  void dispose() {
    widget.updateChecker?.status.removeListener(_maybeNotifyUpdate);
    super.dispose();
  }

  /// 发现新版（available 态）→ 弹一次 toast，无需用户手动触发检查。
  void _maybeNotifyUpdate() {
    final checker = widget.updateChecker;
    if (checker == null || _updateToastShown) return;
    if (checker.status.value != UpdateStatus.available) return;
    _updateToastShown = true;
    final version = checker.availableVersion.value ?? '';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      showZzToast(context, '发现新版本 v$version，可在「设置」中更新');
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.library,
      builder: (context, _) {
        final notebook = widget.library.currentNotebook;
        // 旧版入页淡入已移除：Hero 需要两个独立 Route 才能飞。
        final pages = <Page<void>>[
          _NoTransitionPage(
            key: const ValueKey('library'),
            child: LibraryHome(
              library: widget.library,
              settings: widget.settings,
              journal: widget.journal,
              logger: widget.logger,
              backup: widget.backup,
              updateChecker: widget.updateChecker,
              mcp: widget.mcp,
            ),
          ),
          if (notebook != null)
            _NoTransitionPage(
              key: ValueKey('shell-${notebook.id}'),
              child: Shell(
                library: widget.library,
                settings: widget.settings,
                journal: widget.journal,
                logger: widget.logger,
                backup: widget.backup,
                updateChecker: widget.updateChecker,
                snapshots: widget.snapshots,
                mcp: widget.mcp,
              ),
            ),
        ];
        return PopScope(
          // 把系统返回键转发给内层 Navigator，让 Shell/FocusView 的 PopScope
          // 按「沉浸 → Drawer → 回书架」分级消费；书架页不退出 App。
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _navigatorKey.currentState?.maybePop();
          },
          child: Navigator(
            key: _navigatorKey,
            pages: pages,
            onDidRemovePage: (_) {},
          ),
        );
      },
    );
  }
}

/// 书名共享元素 tag：每个笔记本唯一，书架卡片 ↔ 编辑器顶栏配对。
String zzBookTitleHeroTag(String notebookId) => 'zz-book-title:$notebookId';

/// 无转场页面：路由切换本身不淡入/滑动，只让 Hero 共享元素自己飞。
class _NoTransitionPage<T> extends Page<T> {
  const _NoTransitionPage({required super.key, required this.child});

  final Widget child;

  @override
  Route<T> createRoute(BuildContext context) => _NoTransitionRoute<T>(
    settings: this,
    builder: (_) => child,
  );
}

class _NoTransitionRoute<T> extends MaterialPageRoute<T> {
  _NoTransitionRoute({required super.settings, required super.builder});

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
}

/// 超出 ColorScheme 承载范围的 token（经 ThemeExtension 下发）。
@immutable
class AppColors extends ThemeExtension<AppColors> {
  const AppColors({
    required this.page,
    required this.sidebar,
    required this.surfaceHover,
    required this.rowSelected,
    required this.surfaceRaised,
    required this.callout,
    required this.textTertiary,
    required this.success,
  });

  /// 纸张：编辑器、书架卡片、设置分组的底（比外壳 background 亮一档）。
  final Color page;

  /// 外壳：侧栏与书架/设置页的底。
  final Color sidebar;

  /// hover：文字墨 8% 叠加。
  final Color surfaceHover;

  /// 按下/选中：文字墨 12% 叠加。
  final Color rowSelected;

  /// 浮层：菜单、弹窗、卡片。
  final Color surfaceRaised;

  /// 内嵌：输入框、预览块。
  final Color callout;

  final Color textTertiary;
  final Color success;

  @override
  AppColors copyWith({
    Color? page,
    Color? sidebar,
    Color? surfaceHover,
    Color? rowSelected,
    Color? surfaceRaised,
    Color? callout,
    Color? textTertiary,
    Color? success,
  }) => AppColors(
    page: page ?? this.page,
    sidebar: sidebar ?? this.sidebar,
    surfaceHover: surfaceHover ?? this.surfaceHover,
    rowSelected: rowSelected ?? this.rowSelected,
    surfaceRaised: surfaceRaised ?? this.surfaceRaised,
    callout: callout ?? this.callout,
    textTertiary: textTertiary ?? this.textTertiary,
    success: success ?? this.success,
  );

  @override
  AppColors lerp(AppColors? other, double t) {
    if (other == null) return this;
    return AppColors(
      page: Color.lerp(page, other.page, t)!,
      sidebar: Color.lerp(sidebar, other.sidebar, t)!,
      surfaceHover: Color.lerp(surfaceHover, other.surfaceHover, t)!,
      rowSelected: Color.lerp(rowSelected, other.rowSelected, t)!,
      surfaceRaised: Color.lerp(surfaceRaised, other.surfaceRaised, t)!,
      callout: Color.lerp(callout, other.callout, t)!,
      textTertiary: Color.lerp(textTertiary, other.textTertiary, t)!,
      success: Color.lerp(success, other.success, t)!,
    );
  }
}

final AppColors _fallbackAppColors = _appColorsOf(daybreakPalette);

AppColors _appColorsOf(IncipitPalette p) => AppColors(
  page: p.page,
  sidebar: p.background,
  surfaceHover: p.ink(0.08),
  rowSelected: p.ink(0.12),
  surfaceRaised: p.elevated,
  callout: p.inset,
  textTertiary: p.textMuted,
  success: p.success,
);

AppColors appColorsOf(BuildContext context) =>
    Theme.of(context).extension<AppColors>() ?? _fallbackAppColors;

abstract final class AppTheme {
  static ThemeData light({
    AccentFamily accent = AccentFamily.halo,
    String uiFontFamily = '',
  }) => _build(daybreakPalette, accent, uiFontFamily);

  static ThemeData dark({
    AccentFamily accent = AccentFamily.halo,
    String uiFontFamily = '',
  }) => _build(starfieldPalette, accent, uiFontFamily);

  static ThemeData _build(
    IncipitPalette p,
    AccentFamily accent,
    String uiFontFamily,
  ) {
    final family = p.family(accent);
    final hover = p.ink(0.08);
    final pressed = p.ink(0.12);
    final selectedInk = family.surface;
    final resolvedUiFont = zzUiFontFamily(uiFontFamily);
    final useBuiltinFallback = resolvedUiFont == zzUiFamily;

    final scheme = ColorScheme(
      brightness: p.dark ? Brightness.dark : Brightness.light,
      primary: family.foreground,
      onPrimary: p.background,
      primaryContainer: family.surface,
      onPrimaryContainer: family.foreground,
      secondary: p.info,
      onSecondary: p.background,
      error: p.danger,
      onError: p.page,
      surface: p.page,
      onSurface: p.textPrimary,
      onSurfaceVariant: p.textMuted,
      outline: p.borderDefault,
      outlineVariant: p.borderSubtle,
      surfaceContainerHighest: p.inset,
    );
    return ThemeData(
      useMaterial3: false,
      colorScheme: scheme,
      scaffoldBackgroundColor: p.background,
      canvasColor: p.page,
      cardColor: p.page,
      dividerColor: p.borderDefault,
      extensions: [_appColorsOf(p)],
      splashFactory: NoSplash.splashFactory,
      // 无涟漪，但按下要有 12% 墨反馈（design.md §2.2）。
      highlightColor: pressed,
      hoverColor: hover,
      focusColor: family.foreground.withValues(alpha: 0.12),
      // 选区取强调色家族的浅底；光标用可读的 foreground。
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: family.foreground,
        selectionColor: selectedInk,
        selectionHandleColor: family.foreground,
      ),
      scrollbarTheme: ScrollbarThemeData(
        thickness: const WidgetStatePropertyAll(6),
        radius: const Radius.circular(3),
        thumbColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.any(
                (s) => s == WidgetState.hovered || s == WidgetState.dragged,
              )
              ? p.ink(0.28)
              : p.ink(0.16),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: p.elevated,
        surfaceTintColor: Colors.transparent,
        elevation: 6,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: p.borderDefault),
        ),
        titleTextStyle: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w600,
          color: p.textPrimary,
        ),
        contentTextStyle: TextStyle(fontSize: 13, color: p.textMuted),
      ),
      fontFamily: resolvedUiFont,
      textTheme: _applyTextFallback(
        const TextTheme().apply(
          bodyColor: p.textPrimary,
          displayColor: p.textPrimary,
        ),
        fallback: useBuiltinFallback ? zzUiFallback : null,
      ),
      iconTheme: IconThemeData(color: p.textMuted, size: 18),
      dividerTheme: DividerThemeData(
        color: p.borderDefault,
        thickness: 1,
        space: 1,
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: p.textMuted,
          textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          minimumSize: const Size(0, 30),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          foregroundColor: p.textMuted,
          hoverColor: hover,
          highlightColor: pressed,
          minimumSize: const Size(28, 28),
          padding: const EdgeInsets.all(4),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: p.elevated,
        elevation: 6,
        contentTextStyle: TextStyle(color: p.textPrimary, fontSize: 13),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: p.borderDefault),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: p.elevated,
        elevation: 6,
        textStyle: TextStyle(color: p.textPrimary, fontSize: 13),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: p.borderDefault),
        ),
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 600),
        decoration: BoxDecoration(
          color: p.textPrimary,
          borderRadius: BorderRadius.circular(4),
        ),
        textStyle: TextStyle(color: p.background, fontSize: 12),
      ),
    );
  }

  /// 给 TextTheme 的每个 style 注入字体回退链。
  ///
  /// [ThemeData] 只有 `fontFamily` 没有 `fontFamilyFallback`；不注入的话
  /// Windows 上中文会因首选字体无字形而落到引擎默认（Segoe UI，无 CJK）。
  static TextTheme _applyTextFallback(
    TextTheme base, {
    List<String>? fallback,
  }) {
    if (fallback == null || fallback.isEmpty) return base;
    TextStyle patch(TextStyle? style) =>
        (style ?? const TextStyle()).copyWith(fontFamilyFallback: fallback);
    return base.copyWith(
      displayLarge: patch(base.displayLarge),
      displayMedium: patch(base.displayMedium),
      displaySmall: patch(base.displaySmall),
      headlineLarge: patch(base.headlineLarge),
      headlineMedium: patch(base.headlineMedium),
      headlineSmall: patch(base.headlineSmall),
      titleLarge: patch(base.titleLarge),
      titleMedium: patch(base.titleMedium),
      titleSmall: patch(base.titleSmall),
      bodyLarge: patch(base.bodyLarge),
      bodyMedium: patch(base.bodyMedium),
      bodySmall: patch(base.bodySmall),
      labelLarge: patch(base.labelLarge),
      labelMedium: patch(base.labelMedium),
      labelSmall: patch(base.labelSmall),
    );
  }
}

class ZiZaiApp extends StatelessWidget {
  const ZiZaiApp({
    super.key,
    required this.library,
    required this.settings,
    this.journal,
    this.logger,
    this.backup,
    this.updateChecker,
    this.snapshots,
    this.mcp,
  });

  final LibraryController library;
  final SettingsController settings;

  /// 崩溃日志（null = 未接线，如测试）。
  final CrashJournal? journal;

  /// 本地诊断日志（null = 未接线，如测试）。
  final AppLogger? logger;

  /// 全量备份引擎（null = 未接线，如测试）。
  final BackupManager? backup;

  /// 更新检查（null = 未接线，如测试）。
  final UpdateChecker? updateChecker;

  /// 单文档版本历史（null = 未接线，如测试）。
  final SnapshotHistory? snapshots;

  /// 本地 MCP 服务控制器（null = 未接线，如测试）。
  final McpController? mcp;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final accent = accentFromName(settings.settings.accent);
        final uiFontFamily = settings.settings.uiFontFamily;
        return MaterialApp(
          title: '字在',
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light(accent: accent, uiFontFamily: uiFontFamily),
          darkTheme: AppTheme.dark(accent: accent, uiFontFamily: uiFontFamily),
          themeMode: settings.themeMode,
          // macOS 无边框整窗：内容铺到标题栏下方，顶部留出红黄绿按钮的高度。
          builder: (context, child) =>
              _MacWindowChrome(child: child ?? const SizedBox.shrink()),
          home: _AppGate(
            library: library,
            settings: settings,
            journal: journal,
            logger: logger,
            backup: backup,
            updateChecker: updateChecker,
            snapshots: snapshots,
            mcp: mcp,
          ),
        );
      },
    );
  }

}

/// macOS 窗口 chrome：主窗口开启了 `fullSizeContentView`（见
/// macos/Runner/MainFlutterWindow.swift），Flutter 内容会铺到标题栏区域。
/// 这里只负责在顶部让出红黄绿按钮的高度；拖动/双击缩放仍由原生标题栏处理。
class _MacWindowChrome extends StatelessWidget {
  const _MacWindowChrome({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!isMacOS || isRunningInFlutterTest) return child;
    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Padding(
        padding: const EdgeInsets.only(top: 30),
        child: child,
      ),
    );
  }
}
