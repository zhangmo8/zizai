/// 「针对写作设置」对话框：本书的写作目标 + 段落缩进 + 分卷。
///
/// 设计依据：需求「将【写作】设置拆进针对当前写作设置」——写作目标与
/// 段落缩进从全局设置页迁到这里；分卷为本书独立开关 + 每卷章数（视觉分组，
/// 不动库）。全局设置页不再含「写作」分类。
library;

import 'package:flutter/material.dart';

import '../app.dart' show appColorsOf;
import '../core/models.dart';
import '../state/library_controller.dart';
import '../state/settings_controller.dart';
import 'zz.dart';

class BookSettingsDialog extends StatefulWidget {
  const BookSettingsDialog({
    super.key,
    required this.notebook,
    required this.library,
    required this.settings,
    this.autoFocusGoal = false,
  });

  final Notebook notebook;
  final LibraryController library;
  final SettingsController settings;

  /// 打开时聚焦「每日目标字数」（状态栏今日进度点击入口）。
  final bool autoFocusGoal;

  @override
  State<BookSettingsDialog> createState() => _BookSettingsDialogState();
}

class _BookSettingsDialogState extends State<BookSettingsDialog> {
  late final TextEditingController _goalController = TextEditingController();
  late final TextEditingController _volumeController = TextEditingController();
  final FocusNode _goalFocus = FocusNode();
  final FocusNode _volumeFocus = FocusNode();

  /// 非法输入错误态：ZzTextField danger 描边 + 行内「范围」提示。
  bool _goalError = false;
  bool _volumeError = false;

  String get _notebookId => widget.notebook.id;

  @override
  void initState() {
    super.initState();
    _goalController.text = widget.settings
        .goalForNotebook(_notebookId)
        .words
        .toString();
    _volumeController.text = widget.settings
        .volumeForNotebook(_notebookId)
        .chapters
        .toString();
    // 失焦提交：此前只在 onSubmitted 落库、失焦即丢输入；现在失去焦点时
    // 也按当前文本提交（合法才落库，非法亮错误态，不静默丢弃）。
    _goalFocus.addListener(() {
      if (!_goalFocus.hasFocus) _submitGoal();
    });
    _volumeFocus.addListener(() {
      if (!_volumeFocus.hasFocus) _submitVolume();
    });
    if (widget.autoFocusGoal) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _goalFocus.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _goalController.dispose();
    _volumeController.dispose();
    _goalFocus.dispose();
    _volumeFocus.dispose();
    super.dispose();
  }

  void _setGoal(int words) =>
      widget.settings.updateNotebookGoal(_notebookId, words: words);

  void _setVolumeChapters(int chapters) =>
      widget.settings.setVolumeForNotebook(_notebookId, chapters: chapters);

  /// 提交每日目标（回车 / 失焦）：非法值亮 danger 描边 + 行内提示，
  /// 不落库；合法且与当前值不同才提交。
  void _submitGoal() {
    final n = int.tryParse(_goalController.text.trim());
    if (n == null || n < 100 || n > 50000) {
      if (mounted && !_goalError) setState(() => _goalError = true);
      return;
    }
    if (mounted && _goalError) setState(() => _goalError = false);
    if (n != widget.settings.goalForNotebook(_notebookId).words) {
      _setGoal(n);
    }
  }

  /// 提交每卷章数（回车 / 失焦），规则同 [_submitGoal]，范围 1–500。
  void _submitVolume() {
    final n = int.tryParse(_volumeController.text.trim());
    if (n == null || n < 1 || n > 500) {
      if (mounted && !_volumeError) setState(() => _volumeError = true);
      return;
    }
    if (mounted && _volumeError) setState(() => _volumeError = false);
    if (n != widget.settings.volumeForNotebook(_notebookId).chapters) {
      _setVolumeChapters(n);
    }
  }

  @override
  Widget build(BuildContext context) {
    final notebook = widget.notebook;
    final settings = widget.settings;
    return Dialog(
      child: SizedBox(
        width: 460,
        child: ListenableBuilder(
          listenable: settings,
          builder: (context, _) {
            final goal = settings.goalForNotebook(_notebookId);
            final volume = settings.volumeForNotebook(_notebookId);
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 12, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '写作设置 · ${notebook.name}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      ZzIconButton(
                        tooltip: '关闭',
                        icon: Icons.close,
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _Group(
                          label: '写作目标',
                          children: [
                            _row(
                              '启用今日目标',
                              ZzSwitch(
                                value: goal.enabled,
                                onChanged: (enabled) =>
                                    widget.settings.updateNotebookGoal(
                                      _notebookId,
                                      enabled: enabled,
                                    ),
                              ),
                              description: '关闭后不在状态栏和沉浸模式显示',
                            ),
                            if (goal.enabled)
                              _row(
                                '每日目标字数',
                                SizedBox(
                                  width: 140,
                                  child: ZzTextField(
                                    key: const ValueKey('daily-goal-field'),
                                    controller: _goalController,
                                    focusNode: _goalFocus,
                                    hint: '100–50000',
                                    keyboardType: TextInputType.number,
                                    error: _goalError,
                                    // 输入即清错误态；回车/失焦提交（见 initState）。
                                    onChanged: (_) {
                                      if (_goalError) {
                                        setState(() => _goalError = false);
                                      }
                                    },
                                    onSubmitted: (_) => _submitGoal(),
                                  ),
                                ),
                                description: '只计入这本书今天新增的文字',
                                errorText: _goalError ? '范围 100–50000' : null,
                              ),
                          ],
                        ),
                        _Group(
                          label: '段落缩进',
                          children: [
                            _row(
                              '行首自动缩进',
                              ZzSwitch(
                                value: settings.indentForNotebook(_notebookId),
                                onChanged: (v) => widget.settings
                                    .setIndentForNotebook(_notebookId, v),
                              ),
                              description: '新段落行首自动空两个全角空格',
                            ),
                          ],
                        ),
                        _Group(
                          label: '目录',
                          children: [
                            _row(
                              '章节排序',
                              ZzSelect<String>(
                                value: settings.docsOrderFor(_notebookId),
                                display: settings.docsAscending(_notebookId)
                                    ? '正序（旧章在上）'
                                    : '倒序（新章在上）',
                                options: const [
                                  (label: '正序（旧章在上）', value: 'asc'),
                                  (label: '倒序（新章在上）', value: 'desc'),
                                ],
                                onChanged: (order) => widget.settings
                                    .setDocsOrder(_notebookId, order),
                              ),
                              description: '章节很多时倒序浏览最新章节更方便',
                            ),
                          ],
                        ),
                        _Group(
                          label: '分卷',
                          children: [
                            _row(
                              '启用分卷',
                              ZzSwitch(
                                value: volume.enabled,
                                onChanged: (enabled) =>
                                    widget.settings.setVolumeForNotebook(
                                      _notebookId,
                                      enabled: enabled,
                                    ),
                              ),
                              description: '开启后按卷在目录里组织章节',
                            ),
                            if (volume.enabled) ...[
                              _row(
                                '分卷方式',
                                ZzSelect<VolumeMode>(
                                  value: volume.mode,
                                  display: volume.mode == VolumeMode.auto
                                      ? '自动分卷'
                                      : '手动分卷',
                                  options: const [
                                    (label: '自动分卷', value: VolumeMode.auto),
                                    (label: '手动分卷', value: VolumeMode.manual),
                                  ],
                                  onChanged: (mode) async {
                                    await widget.settings.setVolumeForNotebook(
                                      _notebookId,
                                      mode: mode,
                                    );
                                    // 自动→手动会按当前分组建卷，刷新目录树装载卷数据。
                                    await widget.library.refreshTree();
                                  },
                                ),
                                description: '自动 = 每 N 章一卷；手动 = 侧边栏自建卷并归章',
                              ),
                              if (volume.mode == VolumeMode.auto)
                                _row(
                                  '每卷章数',
                                  SizedBox(
                                    width: 140,
                                    child: ZzTextField(
                                      controller: _volumeController,
                                      focusNode: _volumeFocus,
                                      hint: '1–500',
                                      keyboardType: TextInputType.number,
                                      error: _volumeError,
                                      onChanged: (_) {
                                        if (_volumeError) {
                                          setState(() => _volumeError = false);
                                        }
                                      },
                                      onSubmitted: (_) => _submitVolume(),
                                    ),
                                  ),
                                  description: '第 1~N 章为第一卷，之后每 N 章一卷',
                                  errorText: _volumeError ? '范围 1–500' : null,
                                ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _row(
    String label,
    Widget control, {
    String? description,
    String? errorText,
  }) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(fontSize: 13, color: colors.onSurface),
                ),
              ),
              control,
            ],
          ),
          if (errorText != null)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                errorText,
                style: TextStyle(fontSize: 12, color: colors.error),
              ),
            )
          else if (description != null)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                description,
                style: TextStyle(fontSize: 12, color: appColors.textTertiary),
              ),
            ),
        ],
      ),
    );
  }
}

class _Group extends StatelessWidget {
  const _Group({required this.label, required this.children});

  final String label;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final appColors = appColorsOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 18, bottom: 4),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: appColors.textTertiary,
            ),
          ),
        ),
        Divider(color: colors.outline, height: 1),
        ...children,
      ],
    );
  }
}
