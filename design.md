# 设计规范 — Incipit / Cosmofi 方向

Status: Active（2026-12，替代 2026-08 的 Notion 灰阶方向；
色板与 token 实现见 `lib/ui/theme/incipit_palette.dart`）

## 0. 背景与目标

Notion 方向解决了 iOS 痕迹，但材质与交互反馈仍然偏"网页表格"：纯白/近黑、
单一系统蓝、hover 只是灰底。2026-12 起参考 [Incipit](https://github.com/caelyreth/incipit)
的视觉语言重做基底：

- **暖中性材质**：不用纯白纯黑；外壳（background）比纸张（page）深一档，
  浮层（elevated）再亮一档，内嵌（inset）比纸张深一档。
- **六组低饱和强调色**：Halo / Afterglow / Remnant / Unripe / Life / Regolith，
  用户可切换；状态不再另造灰色，统一用文字墨的 alpha 叠加。
- **纸张感**：页面是一个安静的平面，chrome 用 1px hairline 分层，不用阴影
  堆叠（浮层除外）。

**一句话原则：像一本摊开的书，而不是一张表格。**

> 只借鉴设计语言与配色思路；不复制 Incipit 的源码、图标或品牌素材
> （其源码 AGPL-3.0、品牌素材保留版权）。

## 1. 负面清单（延续）

- ❌ `CupertinoActionSheet` / `showCupertinoModalPopup` 式选择器 —— 用锚定下拉菜单。
- ❌ `CupertinoAlertDialog` / `CupertinoDialogAction` —— 用自绘轻量确认弹层。
- ❌ `CupertinoSwitch` / `CupertinoSlider` / `CupertinoTextField` —— 用 `zz.dart` 自绘控件。
- ❌ 毛玻璃 `BackdropFilter` —— 实色表面 + hairline。
- ❌ 纯白 `#FFFFFF` / 纯黑 `#000000` 作大面积底色；系统蓝 `#007AFF` 作 accent。
- ❌ 圆角自定值 —— 只允许 §3 的三档。
- ❌ 每个状态一套灰：hover/pressed/selected 必须是同一文字墨的 alpha 递进。

## 2. 色彩 Token

### 2.1 材质（默认两套）

| Token | Daybreak（浅） | Starfield（深） | 用途 |
|---|---|---|---|
| `background` | `#F3F2EF` | `#171716` | 外壳：侧栏、书架、设置页 |
| `page` | `#FCFCFA` | `#1B1B19` | 纸张：编辑器、卡片、设置分组 |
| `elevated` | `#FEFEFD` | `#252423` | 浮层：菜单、弹窗、toast |
| `inset` | `#EDEDEA` | `#21201F` | 内嵌：输入框、代码、预览块 |
| `border` | `#DAD9D5` | `#2C2C2A` | 1px hairline |
| `border-subtle` | `#E7E6E3` | `#282826` | 卡片内分隔线 |
| `text` | `#535248` | `#C1BFB3` | 正文 |
| `text-emphasis` | `#45433D` | `#D9D7CD` | 标题、强调 |
| `text-muted` | `#6E6D68` | `#92918B` | 次要、占位、图标默认 |

### 2.2 状态墨（叠加在任意底色上）

| 状态 | alpha | 实现 |
|---|---|---|
| hover | 8% | `text.withValues(alpha: 0.08)` |
| pressed | 12% | `text.withValues(alpha: 0.12)` |
| selected | 16% | `text.withValues(alpha: 0.16)` |

不再新增 `bg-hover` 之类的独立灰色 token。

### 2.3 强调色家族（六选一）

每组四阶：`surface`（浅底/选区）、`muted`（中间调）、`foreground`（可读主色）、
`emphasis`（强调线/当前项）。默认 Halo。

| 家族 | Daybreak fg | Starfield fg |
|---|---|---|
| Halo · 暮紫 | `#696685` | `#A19EC2` |
| Afterglow · 余晖 | `#9A5255` | `#DC8789` |
| Remnant · 残粉 | `#975172` | `#C88DA5` |
| Unripe · 未熟 | `#6A7038` | `#A0A77B` |
| Life · 生机 | `#4C7663` | `#7DAD96` |
| Regolith · 浮土 | `#8D6135` | `#BD9976` |

语义映射：danger = Afterglow、success = Life、warning = Unripe、
info = Halo。选区用当前家族的 `surface`，光标用它 `foreground`。

设置入口：设置 → 外观 → 强调色（六个色点，当前项描边 + 勾）。

## 3. 圆角 / 间距 / 字体 / 阴影

- 圆角三档：**4px**（按钮、输入框、菜单条目、tag）、**6px**（小浮层）、
  **8px**（卡片、分组、弹窗、大面板）。禁止胶囊（开关轨道/进度条除外）。
- 间距 4px 网格：4 / 8 / 12 / 16 / 24。
- 字号：UI chrome 13–15；分组标题 12；页面标题 22/700；正文默认 18、
  行距 1.8（设置可调 12–28 / 1.2–2.4）。长文可在设置里选宋体/衬线字体
  （`Songti SC` / `SimSun`），默认保持系统无衬线。
- 阴影仅浮层可用：`0 4px 16px rgba(0,0,0,0.08)` + 1px border。卡片不加阴影。

## 4. 控件规范

| 控件 | 做法 |
|---|---|
| Select/Picker | 文字 + chevron，点击锚定下拉（8px 浮层，条目 32px，当前项 ✓） |
| Switch | 30×18 自绘，off = text 22% / on = accent，120ms 位移 |
| Slider | 4px 轨道 + 12px 圆点，accent 填充 |
| Button（主） | accent fg 底、background 字，4px 圆角，28–32px 高 |
| Button（次） | inset 底 + hairline，hover/pressed 用状态墨 |
| 输入框 | inset 底、无边框，focus 时 accent 1px 描边 |
| Dialog | elevated 底、8px 圆角、hairline，标题 15 semibold，右对齐文字按钮 |
| Toast | elevated 底 + hairline + 轻阴影，13px 正文字色，2.5s 消失 |
| Tooltip | 文字墨底、背景色字，4px 圆角，hover 600ms 出现；icon 按钮必须带 |
| 设置分组 | page 底 + 8px 圆角 + hairline 卡片；组内行之间用 border-subtle 分隔 |

## 5. 结构与页面

### 5.0 两层结构：笔记本管理层 + 单书工作区
- **笔记本管理层（LibraryHome）**：外壳 `background` 上放 `page` 纸面索引卡
  （hairline 描边、4px 圆角、无渐变/阴影）；书名衬线 18/600 置顶，下面是
  最近编辑章节，底部为章节/字数与 ⋯；顶栏只有标题 + 同一基线的统计 +
  右上角 grid/list、新建、设置。
- 点书 → 单书工作区（Shell），书名以 Flutter `Hero` 共享元素飞到顶栏面包屑
  （两层是 `Navigator.pages` 的两个 Route，无路由转场动画）；返回回管理层，
  由 `currentNotebook` 声明式驱动。
- 启动停在书架；进书恢复 `last_open` 章节。

### 5.1 侧边栏（单书）
- 底色 `background`，条目 28px 高、4px 圆角，hover/pressed 用状态墨。
- 顶栏：返回 + 书名 + 全书搜索 + 本书设置。
- 章节树支持分卷视觉分组。
- 底部一行设置入口，与列表主体用 hairline 或留白分隔，保持安静。

### 5.2 设置页
- 左侧分类 + 右侧内容；外壳 `background`，分组为 `page` 卡片。
- 分组标题 12px muted 大写/加粗；行高 52px 左右。
- 软件更新：不暴露更新地址；启动自动检查 + toast；检查按钮 loading；
  结果显示在 toast，不使用常驻 inline error。

### 5.3 编辑器
- 编辑器区域铺 `page`，chrome（顶栏、格式条、状态栏）用 `background`
  一档深，形成「纸张浮在桌面」的分层；用 hairline 与正文分隔。
- 正文默认无衬线；H1–H3 默认走衬线（宋体系，用户显式选字体时尊重用户设置）。
- 光标 accent 2px；选区用强调色家族 `surface`。
- icon 优先：chrome 上纯文字按钮改 icon + tooltip（H1–H3 保留文本）。
- 图标线性风格（Material Symbols outlined / Lucide），muted → hover 变正文色。

### 5.4 交互反馈通则
- 所有可点元素必须有 hover / pressed 两态背景。
- hover 不做位移/缩放：被指针压住的卡片一移动就会在边缘反复 enter/exit
  （书架卡片改用描边 + 阴影抬升）。
- 动效 120–200ms ease-out，无弹跳（token：`ZzMotion.fast/base/slow`
  = 120/160/200ms，统一走 `lib/ui/motion.dart`）。
- 异步操作：按钮 loading；结束 toast；禁止无反馈点击。
- 滚动条默认 6px、状态墨 16%，hover/drag 28%。

### 5.5 macOS 窗口
- 无边框整窗：`fullSizeContentView` + 透明标题栏 + 隐藏标题与分隔线，
  内容铺到标题栏下方，红黄绿按钮浮在内容上（`MainFlutterWindow.swift`）。
- Flutter 侧顶部让出 30pt（`app.dart _MacWindowChrome`），让出区域仍由
  原生标题栏负责拖动/双击缩放。
- 页面切换（书架 ↔ 工作区）：两层是 `Navigator.pages` 的两个无转场 Route；
  侧栏与常驻大纲/备注面板用宽度过渡收放（200ms），收起后整体移出树。
- 进书书名飞行：Flutter `Hero`（卡片书名 ↔ 编辑器顶栏笔记本名，tag 含
  笔记本 id），路由切换不叠加淡入/滑动，避免共享元素被二次动画干扰。

## 6. 迁移检查清单

- [x] 新色板 `lib/ui/theme/incipit_palette.dart`（Starfield/Daybreak + 六家族）
- [x] app.dart：ThemeData 全面接新 token（background/page/elevated/inset、
  状态墨、hover、选区、滚动条、tooltip、toast、菜单、弹窗）
- [x] 强调色设置：Settings.accent 持久化 + 设置页六色点选择器
- [x] 编辑器正文铺 `page`，顶栏/格式条/状态栏用 `background` 分层，外壳同 `background`
- [x] 设置分组改为卡片（page + hairline + 组内分隔线）
- [x] toast 改为 elevated 卡片（不再用深色胶囊）
- [x] 书架卡片 hover：固定长度阴影列表插值（只动 alpha/blur/offset，避免
  null↔list 装饰跳变闪烁）+ 描边加深；去掉位移/缩放消除边缘抖动
- [x] 书架排版：去掉渐变封面/大号首字/overline/彩色竖条，改纸面索引卡 +
  衬线书名 + 最近章节；hover 只留底色和描边
- [x] 进书共享元素：Flutter Hero（书名飞入编辑器顶栏面包屑，跨 Navigator 路由）
- [x] 命令面板 Cmd/Ctrl+K：输入过滤、↑↓ 循环、Enter 执行、Esc 关闭
- [x] 命令面板升级：模糊子序列匹配 + 命中高亮 + 分组标题 + 最近使用 + 入场上浮
- [x] 动效 token 统一（`lib/ui/motion.dart`）+ 页面/面板转场（200ms）
- [x] macOS 无边框整窗（fullSizeContentView + 透明标题栏 + 顶部 30pt 让位）
- [x] 页边 outline 刻度（收起大纲时按标题相对位置绘制）+ 编辑区上下缘滚动渐隐
- [ ] 内置第三方配色（Nord / Catppuccin / Rosé Pine / Gruvbox / Everforest）
  与自定义主题 JSON 导入（第三期，待定）
