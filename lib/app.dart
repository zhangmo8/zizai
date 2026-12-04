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
import 'ui/motion.dart';
import 'ui/shell.dart';
import 'ui/theme/incipit_palette.dart';
import 'ui/zz.dart' show showZzToast;
import 'util/platform.dart' show isMacOS, isRunningInFlutterTest;

/// 应用门控：有当前笔记本 → 单书工作区 Shell；否则 → 笔记本管理层 LibraryHome。
///
/// 进入/退出工作区是声明式的（LibraryController.currentNotebook 驱动），
/// 不做 Navigator 栈：点书 openNotebook → 门控切到 Shell；返回 closeNotebook
/// → 门控切回 LibraryHome。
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
        final hasNotebook = widget.library.currentNotebook != null;
        // 入页淡入 + 轻微上移；不用 AnimatedSwitcher 交错淡出——来回快速切换
        // 会同时留下两棵同 key 的子树（重复 LibraryHome/Shell）。
        return TweenAnimationBuilder<double>(
          key: ValueKey(hasNotebook),
          tween: Tween<double>(begin: 0, end: 1),
          duration: ZzMotion.slow,
          curve: ZzMotion.curve,
          builder: (context, t, child) => Opacity(
            opacity: t,
            child: Transform.translate(
              offset: Offset(0, (1 - t) * 8),
              child: child,
            ),
          ),
          child: hasNotebook
              ? Shell(
                  key: const ValueKey('shell'),
                  library: widget.library,
                  settings: widget.settings,
                  journal: widget.journal,
                  logger: widget.logger,
                  backup: widget.backup,
                  updateChecker: widget.updateChecker,
                  snapshots: widget.snapshots,
                  mcp: widget.mcp,
                )
              : LibraryHome(
                  key: const ValueKey('library'),
                  library: widget.library,
                  settings: widget.settings,
                  journal: widget.journal,
                  logger: widget.logger,
                  backup: widget.backup,
                  updateChecker: widget.updateChecker,
                  mcp: widget.mcp,
                ),
        );
      },
    );
  }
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
  static ThemeData light({AccentFamily accent = AccentFamily.halo}) =>
      _build(daybreakPalette, accent);

  static ThemeData dark({AccentFamily accent = AccentFamily.halo}) =>
      _build(starfieldPalette, accent);

  static ThemeData _build(IncipitPalette p, AccentFamily accent) {
    final family = p.family(accent);
    final hover = p.ink(0.08);
    final pressed = p.ink(0.12);
    final selectedInk = family.surface;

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
      fontFamily: null,
      textTheme: const TextTheme().apply(
        bodyColor: p.textPrimary,
        displayColor: p.textPrimary,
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
        return MaterialApp(
          title: '字在',
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light(accent: accent),
          darkTheme: AppTheme.dark(accent: accent),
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
