import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../../models/file_entry.dart';
import '../../services/ai/ai_service.dart';
import '../../services/file_browser_service.dart';
import '../../services/history_service.dart';
import '../../services/jellyfin/jellyfin_auth_service.dart';
import '../../services/jellyfin/jellyfin_library_service.dart';
import '../../services/settings_service.dart';
import '../../services/task_service.dart';
import '../../services/transfer/file_clipboard.dart';
import '../../shortcuts/app_shortcuts.dart';
import '../../theme/design_tokens.dart';
import '../../utils/format.dart';
import '../ai/ai_assistant_panel.dart';
import '../ai/history_popover.dart';
import '../ai/organize_history_screen.dart';
import '../dialogs/title_hint_dialog.dart';
import '../file_browser/file_context_menu.dart';
import '../file_browser/file_transfer_flow.dart';
import '../file_browser/media_table.dart';
import '../library/library_shell.dart';
import '../scrape/scrape_flow.dart';
import '../settings/settings_screen.dart';
import '../shell/app_shell.dart';
import '../shell/app_title_bar.dart';
import '../shell/window_state.dart';
import '../sidebar/app_sidebar.dart';
import '../tasks/tasks_screen.dart';

/// 应用外壳：一条 48px 统一顶栏之下的三栏骨架（2.6）。
///
/// `48 顶栏 / 244 侧栏 / flex 主内容 / 352 右面板 / 28 状态栏`，两个断点：
/// < 1180 侧栏折叠成 64 图标栏，< 1400 右面板默认收起改为浮层。
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  String _search = '';
  AppSection _section = AppSection.files;
  final _searchFocus = FocusNode();
  final _searchController = TextEditingController();

  /// 右面板的显隐**按分区记忆**（2.6）。宽度断点只决定默认值。
  final Map<AppSection, bool?> _panelOpen = {};

  /// 侧栏被用户手动折叠；null = 跟随断点。
  bool? _sidebarCollapsed;

  /// 历史角标只在「最近一条操作可撤销且用户尚未打开过浮层」时出现，
  /// 打开即消失，不做数字计数（5.4）。
  bool _historySeen = false;

  /// 顶栏历史按钮的位置，浮层锚在它下方。
  final _historyButtonKey = GlobalKey();

  /// 浮层打开中 —— 按钮保持强调色底，与其他动作按钮区分（5.4）。
  bool _historyOpen = false;

  @override
  void dispose() {
    _searchFocus.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _pickFolder() async {
    final browser = context.read<FileBrowserService>();
    final settings = context.read<SettingsService>();
    final uri = await FilePicker.pickDirectory();
    if (uri != null) {
      final dir = p.normalize(uri.toFilePath());
      browser.setCurrentDirectory(dir);
      await settings.pushRecent(dir);
    }
  }

  Future<void> _organize() async {
    final l10n = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.of(context);
    final browser = context.read<FileBrowserService>();
    final ai = context.read<AiService>();
    final tasks = context.read<TaskService>();
    final dir = browser.currentDirectory;
    if (dir == null) return;
    if (!ai.isConfigured) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.aiNotConfigured)));
      return;
    }
    // Explicitly multi-selected entries → organize only those; an empty
    // selection means the whole folder (plain focus clicks don't count).
    final selection = browser.selectedPaths;

    final result = await showTitleHintDialog(
      context,
      folderName: p.basename(dir),
    );
    if (result == null) return; // user cancelled
    final typeHint = switch (result.kind) {
      MediaKindHint.movie => 'movie',
      MediaKindHint.series => 'series',
      MediaKindHint.auto => null,
    };

    // Hand the work to TaskService — the Tasks tab shows live progress.
    tasks.startAnalyze(
      ai: ai,
      baseDir: dir,
      titleHint: result.title.isEmpty ? null : result.title,
      mediaTypeHint: typeHint,
      onlyPaths: selection.isEmpty ? null : selection,
    );

    messenger.showSnackBar(
      SnackBar(
        content: Text(l10n.tasksAnalyzeStarted),
        // A SnackBar with an action defaults to persist:true — it would sit
        // there forever instead of timing out. This one is a "started" notice,
        // not something the user has to answer, so opt back into auto-dismiss.
        persist: false,
        action: SnackBarAction(
          label: l10n.tabTasks,
          onPressed: () => setState(() => _section = AppSection.tasks),
        ),
      ),
    );
  }

  /// Scrapes metadata for the focused row, or for the whole folder when
  /// nothing is focused. Deliberately single-target — see [startScrapeFlow].
  Future<void> _scrape() async {
    if (!_onFiles) return;
    final browser = context.read<FileBrowserService>();
    final dir = browser.currentDirectory;
    if (dir == null) {
      final l10n = AppLocalizations.of(context)!;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.scrapeNoFolder)));
      return;
    }
    await startScrapeFlow(context, target: browser.selectedFile, baseDir: dir);
  }

  // ── Keyboard shortcuts ────────────────────────────────────────────────────
  // Bindings and their descriptions live in lib/shortcuts/app_shortcuts.dart;
  // this only supplies the callbacks. Ids with no entry here stay unbound.

  /// Shortcuts that act on the file table are no-ops outside the Files tab.
  bool get _onFiles => _section == AppSection.files;

  void _selectAll() {
    if (!_onFiles) return;
    final browser = context.read<FileBrowserService>();
    browser.selectAll(MediaTable.visibleFiles(browser.files, _search));
  }

  /// Esc unwinds one layer at a time: an active search first, then focus, then
  /// the selection. (A dialog on top would have consumed the key before us.)
  void _escape() {
    if (_search.isNotEmpty) {
      _searchController.clear();
      setState(() => _search = '');
      return;
    }
    if (_searchFocus.hasFocus) {
      _searchFocus.unfocus();
      return;
    }
    if (!_onFiles) return;
    final browser = context.read<FileBrowserService>();
    if (browser.selectionCount > 0 || browser.selectedFile != null) {
      browser.clearSelection();
      return;
    }
    // Last layer, and only for a cut: Esc calls off a pending move the way
    // Explorer does. A copy stays — it costs nothing to keep.
    final clipboard = context.read<FileClipboard>();
    if (clipboard.mode == ClipboardMode.cut) clipboard.clear();
  }

  /// What the file shortcuts act on: an explicit multi-selection wins,
  /// otherwise the focused row. Mirrors the context menu.
  List<FileEntry> _actionTargets() {
    final browser = context.read<FileBrowserService>();
    if (browser.selectedEntries.isNotEmpty) return browser.selectedEntries;
    final focused = browser.selectedFile;
    return focused == null ? const [] : [focused];
  }

  void _copySelection() {
    if (!_onFiles) return;
    copyEntries(context, _actionTargets());
  }

  void _cutSelection() {
    if (!_onFiles) return;
    cutEntries(context, _actionTargets());
  }

  Future<void> _paste() async {
    if (!_onFiles) return;
    final dir = context.read<FileBrowserService>().currentDirectory;
    if (dir == null) return;
    await pasteClipboard(context, destinationDir: dir);
  }

  Future<void> _renameFocused() async {
    if (!_onFiles) return;
    final entry = context.read<FileBrowserService>().selectedFile;
    if (entry == null) return;
    await renameEntry(context, entry);
  }

  Future<void> _deleteSelection() async {
    if (!_onFiles) return;
    await deleteEntries(context, _actionTargets());
  }

  void _toggleFavorite() {
    if (!_onFiles) return;
    final dir = context.read<FileBrowserService>().currentDirectory;
    if (dir == null) return;
    context.read<SettingsService>().toggleFavorite(dir);
  }

  Future<void> _openHistory() async {
    final box =
        _historyButtonKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) {
      // 顶栏不在场（例如从别处触发快捷键）时退回到独立窗口，而不是把浮层
      // 钉在屏幕角落。
      unawaited(OrganizeHistoryScreen.show(context));
      return;
    }
    final origin = box.localToGlobal(Offset.zero);
    setState(() {
      _historySeen = true;
      _historyOpen = true;
    });
    await showHistoryPopover(context, anchor: origin & box.size);
    if (mounted) setState(() => _historyOpen = false);
  }

  void _refreshActiveSection() {
    if (_section == AppSection.library) {
      unawaited(context.read<JellyfinLibraryService>().refreshAll());
    } else {
      context.read<FileBrowserService>().refresh();
    }
  }

  Map<AppShortcutId, VoidCallback> _shortcutHandlers() {
    final browser = context.read<FileBrowserService>();
    return {
      AppShortcutId.focusSearch: _searchFocus.requestFocus,
      AppShortcutId.refresh: _refreshActiveSection,
      AppShortcutId.parentFolder: browser.goToParent,
      AppShortcutId.openFolder: _pickFolder,
      AppShortcutId.selectAll: _selectAll,
      AppShortcutId.escape: _escape,
      AppShortcutId.copy: _copySelection,
      AppShortcutId.cut: _cutSelection,
      AppShortcutId.paste: _paste,
      AppShortcutId.rename: _renameFocused,
      AppShortcutId.delete: _deleteSelection,
      AppShortcutId.organize: _organize,
      AppShortcutId.scrape: _scrape,
      AppShortcutId.toggleFavorite: _toggleFavorite,
      AppShortcutId.history: _openHistory,
      AppShortcutId.settings: () => SettingsScreen.show(context),
      AppShortcutId.sectionFiles: () =>
          setState(() => _section = AppSection.files),
      AppShortcutId.sectionLibrary: () =>
          setState(() => _section = AppSection.library),
      AppShortcutId.sectionTasks: () =>
          setState(() => _section = AppSection.tasks),
    };
  }

  @override
  Widget build(BuildContext context) {
    // 顶栏与状态栏都要跟着窗口状态重画，所以这里订阅一次。
    WindowStateScope.of(context);
    final hasUndoable = context.select<HistoryService, bool>(
      (h) => h.entries.isNotEmpty,
    );

    return Scaffold(
      body: CallbackShortcuts(
        bindings: buildShortcutBindings(_shortcutHandlers()),
        // Shortcuts are dispatched up the focus chain, so without a focused
        // node inside this subtree nothing reaches CallbackShortcuts and every
        // binding is dead until the user clicks something. skipTraversal keeps
        // this scope holder out of the Tab order.
        child: Focus(
          autofocus: true,
          skipTraversal: true,
          child: AppShell(
            titleBar: AppTitleBar(
              section: _section,
              onSection: (s) => setState(() => _section = s),
              runningTasks: context.select<TaskService, int>(
                (t) => t.runningCount,
              ),
              searchFocus: _searchFocus,
              searchController: _searchController,
              onSearch: (v) => setState(() => _search = v),
              searchShortcut: shortcutLabel(AppShortcutId.focusSearch),
              onHistory: _openHistory,
              historyButtonKey: _historyButtonKey,
              onRefresh: _refreshActiveSection,
              onSettings: () => SettingsScreen.show(context),
              historyHasNews: hasUndoable && !_historySeen,
              historyOpen: _historyOpen,
              historyEmpty: !hasUndoable,
            ),
            statusBar: _statusBar(),
            body: LayoutBuilder(builder: (context, c) => _body(c.maxWidth)),
          ),
        ),
      ),
    );
  }

  /// 三个分区一直活着，切换只改画哪一个。
  ///
  /// 原来这里按 `_section` 返回完全不同的子树，切走 Files 就把整张文件表
  /// —— element 树、render 树、滚动位置 —— 全丢掉，切回来再从冷启动重排。
  /// 在 1160 个文件的目录、3024x1772 下实测：每次切换 26-37ms 的 layout，其中
  /// 14ms 是视口内那 ~25 行的文本 shaping（`RenderParagraph`），在 120Hz 下就是
  /// 连掉三四帧。保住子树的布局后降到 8-12ms，顺带滚动位置也不再丢。
  ///
  /// `IndexedStack` 只绘制、只命中测试选中的那个，但**不会**让其余的停下来，
  /// 有两件事必须手动关掉：
  ///
  /// * **Ticker。** 任务页的进度指示器是无限动画，不关掉它就会在用户待在
  ///   Files 时照样每个 vsync 调度一帧 —— 而「静置不产生任何帧」正是这次改动
  ///   最不能弄丢的性质。
  /// * **焦点遍历。** Tab 不能走进一个谁也看不见的分区。
  Widget _body(double width) {
    const sections = AppSection.values;
    final index = sections.indexOf(_section);
    return IndexedStack(
      index: index,
      sizing: StackFit.expand,
      children: [
        for (var i = 0; i < sections.length; i++)
          TickerMode(
            enabled: i == index,
            child: ExcludeFocus(
              excluding: i != index,
              child: _sectionBody(sections[i], width),
            ),
          ),
      ],
    );
  }

  Widget _sectionBody(AppSection section, double width) {
    switch (section) {
      case AppSection.files:
        // 断点只决定默认值；用户在这个分区做过的选择一直有效。
        final collapsed =
            _sidebarCollapsed ?? (width < AppSizes.breakpointCompact);
        final panelOpen =
            _panelOpen[AppSection.files] ?? (width >= AppSizes.breakpointPanel);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppSidebar(
              collapsed: collapsed,
              onToggleCollapsed: () =>
                  setState(() => _sidebarCollapsed = !collapsed),
            ),
            Expanded(
              child: MediaTable(
                searchQuery: _search,
                onOrganize: _organize,
                onPickFolder: _pickFolder,
                panelOpen: panelOpen,
                onTogglePanel: () =>
                    setState(() => _panelOpen[AppSection.files] = !panelOpen),
              ),
            ),
            // 180ms ease-in-out —— 抽屉与面板的统一时长（1.4f）。
            AnimatedContainer(
              duration: AppMotion.respecting(context, AppMotion.panel),
              curve: AppMotion.panelCurve,
              width: panelOpen ? AppSizes.rightPanel : 0,
              child: panelOpen
                  ? const AiAssistantPanel()
                  : const SizedBox.shrink(),
            ),
          ],
        );
      case AppSection.library:
        final collapsed =
            _sidebarCollapsed ?? (width < AppSizes.breakpointCompact);
        return LibraryShell(searchQuery: _search, sidebarCollapsed: collapsed);
      case AppSection.tasks:
        return const TasksScreen();
    }
  }

  /// 状态栏 h28 · 仅文字与进度，无按钮。
  Widget _statusBar() {
    final l10n = AppLocalizations.of(context)!;
    final t = context.tokens;
    if (_section == AppSection.library) {
      final auth = context.watch<JellyfinAuthService>();
      final lib = context.watch<JellyfinLibraryService>();
      final server = auth.activeServer;
      final dot = switch (auth.connectionState) {
        JellyfinConnectionState.connected => t.success,
        JellyfinConnectionState.sessionExpired => t.warning,
        JellyfinConnectionState.error => t.danger,
        _ => t.textMuted,
      };
      return AppStatusBar(
        leading: [
          Text(
            _sectionLabel(l10n),
            style: AppTypeScale.caption.copyWith(color: t.textSecondary),
          ),
          if (auth.isAuthenticated && lib.section != LibrarySectionKind.home)
            Text(
              l10n.jfItemsCount(lib.gridTotalCount),
              style: t.monoSmall.copyWith(color: t.textMuted),
            ),
        ],
        trailing: [
          StatusDot(
            color: dot,
            label: server != null && auth.isAuthenticated
                ? l10n.jfConnectedStatus(server.name)
                : (auth.connectionState ==
                          JellyfinConnectionState.sessionExpired
                      ? l10n.jfSessionExpiredShort
                      : l10n.jfNotConnected),
          ),
        ],
      );
    }
    if (_section != AppSection.files) {
      return AppStatusBar(leading: [Text(_sectionLabel(l10n))]);
    }
    final browser = context.watch<FileBrowserService>();
    final visible = MediaTable.visibleFiles(browser.files, _search);
    final bytes = visible.fold<int>(0, (sum, e) => sum + e.size);
    final ai = context.watch<AiService>();
    // 计数与选中数由列表面板自己的页脚讲（3.1）；状态栏讲的是「这个文件夹有多
    // 大、AI 走到哪一步了」。两个地方都写「已选 N 项」的时候它们还会打架 ——
    // 面板把聚焦行算作 1，状态栏只算显式多选。
    return AppStatusBar(
      leading: [
        Text(
          l10n.statusTotalSize(formatBytes(bytes, zero: '0 B')),
          style: context.tokens.monoSmall.copyWith(color: t.textMuted),
        ),
      ],
      trailing: [
        if (ai.currentPlan != null)
          StatusDot(color: t.success, label: l10n.planReady)
        else if (browser.currentDirectory != null)
          StatusDot(
            color: t.textMuted,
            label: p.basename(browser.currentDirectory!),
          ),
      ],
    );
  }

  String _sectionLabel(AppLocalizations l10n) => switch (_section) {
    AppSection.files => l10n.tabFiles,
    AppSection.library => l10n.tabLibrary,
    AppSection.tasks => l10n.tabTasks,
  };
}
