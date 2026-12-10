import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/terminal_line.dart';
import '../models/terminal_pane.dart';
import '../models/terminal_session.dart';
import 'command_service.dart';
import 'native_command_service.dart';
import 'virtual_filesystem.dart';
import 'persistence_service.dart';
import 'settings_service.dart';
import '../termode_version.dart';
import 'ansi_parser.dart';
import 'background_execution_service.dart';
import 'file_explorer_service.dart';
import 'preview_service.dart';
import 'runtime_binary_package_service.dart';
import 'runtime_bootstrap_service.dart';
import 'runtime_prefix_service.dart';

class _HelperReloadState {
  final StringBuffer buffer = StringBuffer();
  final Completer<bool>? completer;
  final bool appendFailureOnFailure;
  Timer? timeout;
  int? statusCode;
  bool sawInternalOutput = false;
  bool completed = false;

  _HelperReloadState({this.completer, required this.appendFailureOnFailure});
}

class TerminalSessionService extends ChangeNotifier {
  static final TerminalSessionService _instance =
      TerminalSessionService._internal();
  factory TerminalSessionService() => _instance;

  final List<TerminalSession> _sessions = [];
  final List<TerminalTabLayout> _tabs = [];
  int _activeSessionIndex = 0;
  int _activeTabIndex = 0;
  int _sessionCounter = 0;
  int _tabCounter = 0;
  int? _lastViewportCols;
  int? _lastViewportRows;
  PersistenceService _persistenceService = PersistenceService();
  final Map<String, _HelperReloadState> _pendingHelperReloads = {};
  final Map<String, StringBuffer> _orphanHelperMarkerBuffers = {};

  static const String _helperReloadFailureMessage =
      'Helper reload failed. Run: reload-helpers';
  static const String helperReloadBeginMarker =
      '__TERMODE_HELPER_RELOAD_BEGIN__';
  static const String helperReloadStatusMarker =
      '__TERMODE_HELPER_RELOAD_STATUS__';
  static const String helperReloadEndMarker = '__TERMODE_HELPER_RELOAD_END__';

  /// Most recently measured terminal viewport width in columns, if any.
  int? get lastViewportCols => _lastViewportCols;

  /// Most recently measured terminal viewport height in rows, if any.
  int? get lastViewportRows => _lastViewportRows;

  List<TerminalSession> get sessions => List.unmodifiable(_sessions);
  List<TerminalTabLayout> get tabs => List.unmodifiable(_tabs);
  int get activeSessionIndex => _activeSessionIndex;
  int get activeTabIndex => _activeTabIndex;
  TerminalSession get activeSession => _sessions[_activeSessionIndex];
  TerminalTabLayout get activeTab => _tabs[_activeTabIndex];
  List<String> get activeTabSessionIds => activeTab.sessionIds;
  bool get isActiveTabSplit => activeTab.isSplit;

  // Delegation helpers referencing the active session
  List<TerminalLine> get lines => activeSession.lines;
  List<String> get commandHistory => activeSession.commandHistory;
  int get historyIndex => activeSession.historyIndex;
  VirtualFileSystem get vfs => activeSession.vfs;
  int get maxScrollbackLines => SettingsService().maxScrollbackLines;
  String get currentPrompt {
    if (activeSession.isPtyInteractionActive) {
      return '';
    }
    return 'user@termode:${vfs.getPromptPath()}\$ ';
  }

  Timer? _saveDebounceTimer;

  TerminalSessionService._internal() {
    _createNewSession();
    // Auto-save state when Settings change (serialized atomically by PersistenceService)
    SettingsService().addListener(saveState);

    // Register PTY output event handlers
    const MethodChannel('com.termode/native_shell').setMethodCallHandler((
      call,
    ) async {
      switch (call.method) {
        case 'ptyOutput':
          final args = call.arguments as Map;
          final sessionId = args['sessionId'] as String;
          final output = args['output'] as String;
          appendPtyOutput(sessionId, output);
          break;
        case 'ptyExit':
          final args = call.arguments as Map;
          final sessionId = args['sessionId'] as String;
          _handlePtyExit(sessionId);
          break;
        case 'realPtyOutput':
          final args = call.arguments as Map;
          final sessionId = args['sessionId'] as String;
          final output = args['output'] as String;
          appendRealPtyOutput(sessionId, output);
          break;
        case 'realPtyExit':
          final args = call.arguments as Map;
          final sessionId = args['sessionId'] as String;
          _handleRealPtyExit(sessionId);
          break;
        case 'backgroundServiceStateChanged':
          if (call.arguments is Map) {
            BackgroundExecutionService().applyPlatformStatusUpdate(
              call.arguments as Map,
            );
          }
          break;
        case 'backgroundServiceExitRequested':
          unawaited(stopAllPtys());
          break;
      }
    });
  }

  // Hook to override persistence service (for unit testing)
  set persistenceService(PersistenceService service) {
    _persistenceService = service;
  }

  void _createNewSession() {
    final sessionVfs = VirtualFileSystem();

    final lines = <TerminalLine>[];
    final settings = SettingsService();
    if (settings.showWelcomeBanner) {
      if (settings.showLargeAsciiBanner) {
        lines.addAll([
          TerminalLine(
            text: r' _____                       _ ',
            type: LineType.output,
          ),
          TerminalLine(
            text: r'|_   _|___ ___ _ _ _ ___ ___| |___',
            type: LineType.output,
          ),
          TerminalLine(
            text: r'  | | | -_|  _| | | | . | . |  _| -_|',
            type: LineType.output,
          ),
          TerminalLine(
            text: r'  |_| |___|_| |_____|___|___|_| |___|',
            type: LineType.output,
          ),
          TerminalLine(
            text: r'                                     ',
            type: LineType.output,
          ),
        ]);
      }
      lines.addAll([
        TerminalLine(text: TermodeVersion.displayLabel, type: LineType.output),
        TerminalLine(
          text: 'Type "welcome" to get started.',
          type: LineType.output,
        ),
        TerminalLine(
          text: 'Type "commands" to discover commands.',
          type: LineType.output,
        ),
        TerminalLine(
          text: 'Type "beta-known-limits" for current limits.',
          type: LineType.output,
        ),
      ]);
    }

    final session = TerminalSession(
      id: '${DateTime.now().microsecondsSinceEpoch}_${_sessionCounter++}',
      name: 'Session ${_sessions.length + 1}',
      lines: lines,
      commandHistory: [],
      historyIndex: -1,
      vfs: sessionVfs,
    );

    _attachSessionCallbacks(session);
    _sessions.add(session);
    _tabs.add(
      TerminalTabLayout(
        id: 'tab_${++_tabCounter}',
        name: session.name,
        root: TerminalPaneLeaf(session.id),
        focusedSessionId: session.id,
      ),
    );
    _trimSessionScrollback(session);
  }

  void _syncTabsInvariant() {
    final validIds = _sessions.map((s) => s.id).toSet();
    final mappedIds = <String>{};
    final validTabs = <TerminalTabLayout>[];

    for (final tab in _tabs) {
      TerminalPaneNode? root = tab.root;
      for (final id in tab.sessionIds) {
        if (!validIds.contains(id) || mappedIds.contains(id)) {
          root = root?.removeLeaf(id);
        } else {
          mappedIds.add(id);
        }
      }
      if (root != null && root.sessionIds.isNotEmpty) {
        tab.root = root;
        if (!root.containsSession(tab.focusedSessionId)) {
          tab.focusedSessionId = root.sessionIds.first;
        }
        validTabs.add(tab);
      }
    }

    _tabs
      ..clear()
      ..addAll(validTabs);

    for (final session in _sessions) {
      if (!mappedIds.contains(session.id)) {
        _tabs.add(
          TerminalTabLayout(
            id: 'tab_${++_tabCounter}',
            name: session.name,
            root: TerminalPaneLeaf(session.id),
            focusedSessionId: session.id,
          ),
        );
        mappedIds.add(session.id);
      }
    }

    if (_tabs.isEmpty && _sessions.isNotEmpty) {
      final first = _sessions.first;
      _tabs.add(
        TerminalTabLayout(
          id: 'tab_${++_tabCounter}',
          name: first.name,
          root: TerminalPaneLeaf(first.id),
          focusedSessionId: first.id,
        ),
      );
    }

    if (_activeTabIndex < 0 || _activeTabIndex >= _tabs.length) {
      _activeTabIndex = 0;
    }
    if (_sessions.isNotEmpty) {
      if (_activeSessionIndex < 0 || _activeSessionIndex >= _sessions.length) {
        _activeSessionIndex = 0;
      }
      final activeId = _sessions[_activeSessionIndex].id;
      final tabIdx = _tabs.indexWhere((t) => t.root.containsSession(activeId));
      if (tabIdx != -1) {
        _activeTabIndex = tabIdx;
        _tabs[tabIdx].focusedSessionId = activeId;
      }
    }
  }

  void _attachSessionCallbacks(TerminalSession session) {
    session.onPtyTitle = (_) {
      notifyListeners();
    };
    session.onPtyWorkingDirectory = (dir) {
      _applyWorkingDirectory(session, dir);
    };
  }

  /// Updates the active session's working directory and notifies listeners.
  bool updateActiveWorkingDirectory(
    String directory, {
    bool syncExplorer = true,
  }) {
    if (_sessions.isEmpty) return false;
    return _applyWorkingDirectory(
      activeSession,
      directory,
      syncExplorer: syncExplorer,
      notify: true,
    );
  }

  bool _applyWorkingDirectory(
    TerminalSession session,
    String directory, {
    bool syncExplorer = true,
    bool notify = true,
  }) {
    final normalized = directory.trim();
    if (normalized.isEmpty) return false;
    final changed = session.preferredWorkingDirectory != normalized ||
        session.lastKnownWorkingDirectory != normalized;
    session.preferredWorkingDirectory = normalized;
    session.lastKnownWorkingDirectory = normalized;
    if (syncExplorer &&
        _sessions.isNotEmpty &&
        activeSession.id == session.id) {
      final dirObj = Directory(normalized);
      if (dirObj.existsSync()) {
        FileExplorerService().setCurrentDirectory(dirObj);
      }
    }
    if (changed && notify) {
      _touchSession(session);
      notifyListeners();
    }
    return changed;
  }

  void _touchSession(TerminalSession session) {
    session.updatedAt = DateTime.now();
  }

  void _trimSessionScrollback(TerminalSession session) {
    final maxLines = SettingsService().maxScrollbackLines;
    if (session.lines.length > maxLines) {
      session.lines.removeRange(0, session.lines.length - maxLines);
    }
  }

  void _appendSessionLine(TerminalSession session, String text, LineType type) {
    session.lines.add(TerminalLine(text: text, type: type));
    session.isLastLinePty = false;
    _touchSession(session);
    _trimSessionScrollback(session);
  }

  void _recordHistory(TerminalSession session, String command) {
    final trimmed = command.trim();
    if (trimmed.isEmpty) return;
    if (session.commandHistory.isEmpty ||
        session.commandHistory.last != trimmed) {
      session.commandHistory.add(trimmed);
    }
    const maxHistory = 500;
    if (session.commandHistory.length > maxHistory) {
      session.commandHistory.removeRange(
        0,
        session.commandHistory.length - maxHistory,
      );
    }
    session.historyIndex = session.commandHistory.length;
    _touchSession(session);
  }

  Future<String?> syncPtyCwd(
    TerminalSession session, {
    bool syncExplorer = true,
  }) async {
    if (!session.isRealPtyActive && !session.isPtyInteractionActive) {
      return session.preferredWorkingDirectory;
    }
    try {
      final channel = const MethodChannel('com.termode/native_shell');
      final res = await channel.invokeMethod('realPtyGetCwd', {
        'sessionId': session.id,
      });
      if (res is String && res.isNotEmpty) {
        _applyWorkingDirectory(
          session,
          res,
          syncExplorer: syncExplorer,
        );
        return res;
      }
    } catch (_) {}
    return session.preferredWorkingDirectory;
  }

  void _trackPtyCd(TerminalSession session, String command) {
    try {
      final parts = command.split(RegExp(r'\s+'));
      if (parts.length < 2) {
        RuntimePrefixService().paths().then((paths) {
          final home = paths['home'];
          if (home != null) session.preferredWorkingDirectory = home;
        });
        return;
      }
      final target = parts[1].trim();
      RuntimePrefixService().paths().then((paths) {
        final home = paths['home'] ?? '';
        final current = session.preferredWorkingDirectory ?? home;
        if (target == '~' || target.isEmpty) {
          session.preferredWorkingDirectory = home;
        } else if (target == '..') {
          session.preferredWorkingDirectory = Directory(current).parent.path;
        } else if (target.startsWith('/')) {
          session.preferredWorkingDirectory = target;
        } else if (target.startsWith('~/')) {
          session.preferredWorkingDirectory = '$home/${target.substring(2)}';
        } else {
          session.preferredWorkingDirectory = '$current/$target';
        }
      });
    } catch (_) {}
  }

  void addSession() {
    _createNewSession();
    _activeSessionIndex = _sessions.length - 1;
    _activeTabIndex = _tabs.length - 1;
    notifyListeners();
    saveState();
    _autoStartShellForActiveSession();
  }

  TerminalSession? getSession(String id) {
    for (final s in _sessions) {
      if (s.id == id) return s;
    }
    return null;
  }

  TerminalSession createSession({
    String? name,
    String? workingDirectory,
    bool createTab = true,
  }) {
    final sessionVfs = VirtualFileSystem();
    final session = TerminalSession(
      id: '${DateTime.now().microsecondsSinceEpoch}_${_sessionCounter++}',
      name: name ?? 'Session ${_sessions.length + 1}',
      lines: <TerminalLine>[],
      commandHistory: [],
      historyIndex: -1,
      vfs: sessionVfs,
    );
    if (workingDirectory != null) {
      session.preferredWorkingDirectory = workingDirectory;
      session.lastKnownWorkingDirectory = workingDirectory;
    }
    _attachSessionCallbacks(session);
    _sessions.add(session);
    if (createTab) {
      _tabs.add(
        TerminalTabLayout(
          id: 'tab_${++_tabCounter}',
          name: session.name,
          root: TerminalPaneLeaf(session.id),
          focusedSessionId: session.id,
        ),
      );
    }
    notifyListeners();
    return session;
  }

  void _stopSessionPtys(TerminalSession session) {
    if (session.isShellActive) {
      try {
        const MethodChannel(
          'com.termode/native_shell',
        ).invokeMethod('ptyStop', {'sessionId': session.id});
      } catch (e) {
        debugPrint('Error stopping experimental shell: $e');
      }
    }
    if (session.isRealPtyActive) {
      try {
        const MethodChannel(
          'com.termode/native_shell',
        ).invokeMethod('realPtyStop', {'sessionId': session.id});
      } catch (e) {
        debugPrint('Error stopping real PTY: $e');
      }
    }
  }

  void removeSession(int index) {
    if (index < 0 || index >= _sessions.length) return;
    final session = _sessions[index];
    _stopSessionPtys(session);
    _sessions.removeAt(index);

    for (var i = 0; i < _tabs.length; i++) {
      final tab = _tabs[i];
      if (tab.root.containsSession(session.id)) {
        final nextRoot = tab.root.removeLeaf(session.id);
        if (nextRoot == null) {
          _tabs.removeAt(i);
          if (_activeTabIndex >= _tabs.length && _tabs.isNotEmpty) {
            _activeTabIndex = _tabs.length - 1;
          }
        } else {
          tab.root = nextRoot;
          if (tab.focusedSessionId == session.id) {
            tab.focusedSessionId = nextRoot.sessionIds.first;
          }
        }
        break;
      }
    }

    if (_sessions.isEmpty) {
      _createNewSession();
      _activeSessionIndex = 0;
      _activeTabIndex = 0;
    } else {
      _syncTabsInvariant();
      final activeTabFocused = _tabs[_activeTabIndex].focusedSessionId;
      final focusedIdx = _sessions.indexWhere((s) => s.id == activeTabFocused);
      _activeSessionIndex = focusedIdx != -1 ? focusedIdx : 0;
    }
    notifyListeners();
    saveState();
  }

  void setActiveSession(int index) {
    if (index >= 0 && index < _sessions.length) {
      final prevSession = _sessions[_activeSessionIndex];
      _activeSessionIndex = index;
      final session = _sessions[index];
      _notifyFocusTransfer(prevSession, session);
      final tabIdx = _tabs.indexWhere((t) => t.root.containsSession(session.id));
      if (tabIdx != -1) {
        _activeTabIndex = tabIdx;
        _tabs[tabIdx].focusedSessionId = session.id;
      }
      final cwd = session.activeWorkingDirectory;
      if (cwd != null && cwd.isNotEmpty) {
        final dir = Directory(cwd);
        if (dir.existsSync()) {
          FileExplorerService().setCurrentDirectory(dir);
        }
      }
      if (session.isRealPtyActive || session.isPtyInteractionActive) {
        syncPtyCwd(session);
      }
      if (!activeTab.isSplit &&
          _lastViewportCols != null &&
          _lastViewportRows != null) {
        resizeRealPty(session.id, _lastViewportCols!, _lastViewportRows!);
      }
      notifyListeners();
      saveState();
    }
  }

  void _notifyFocusTransfer(TerminalSession previous, TerminalSession next) {
    if (previous.id == next.id) return;
    if (previous.isRealPtyActive &&
        previous.isPtyInteractionActive &&
        previous.ansiBuffer.focusEventMode) {
      sendRawRealPtyInputForSession(previous.id, '\u001B[O');
    }
    if (next.isRealPtyActive &&
        next.isPtyInteractionActive &&
        next.ansiBuffer.focusEventMode) {
      sendRawRealPtyInputForSession(next.id, '\u001B[I');
    }
  }

  /// Switches the active tab by [tabIndex] and focuses its remembered pane.
  void setActiveTab(int tabIndex) {
    if (tabIndex < 0 || tabIndex >= _tabs.length) return;
    _activeTabIndex = tabIndex;
    final focusedId = _tabs[tabIndex].focusedSessionId;
    final idx = _sessions.indexWhere((s) => s.id == focusedId);
    if (idx != -1) {
      setActiveSession(idx);
    }
  }

  /// Closes the tab at [tabIndex] and all pane sessions within it.
  void closeTab(int tabIndex) {
    if (tabIndex < 0 || tabIndex >= _tabs.length) return;
    final tab = _tabs[tabIndex];
    final ids = tab.sessionIds;
    for (final id in ids) {
      final sIdx = _sessions.indexWhere((s) => s.id == id);
      if (sIdx != -1) {
        _stopSessionPtys(_sessions[sIdx]);
        _sessions.removeAt(sIdx);
      }
    }
    _tabs.removeAt(tabIndex);
    if (_sessions.isEmpty) {
      _createNewSession();
      _activeSessionIndex = 0;
      _activeTabIndex = 0;
    } else {
      if (_activeTabIndex >= _tabs.length) {
        _activeTabIndex = _tabs.length - 1;
      }
      _syncTabsInvariant();
      final focusedId = _tabs[_activeTabIndex].focusedSessionId;
      final focusedIdx = _sessions.indexWhere((s) => s.id == focusedId);
      _activeSessionIndex = focusedIdx != -1 ? focusedIdx : 0;
    }
    notifyListeners();
    saveState();
  }

  /// Splits the currently focused pane along [axis] (`Axis.horizontal` = side-by-side,
  /// `Axis.vertical` = top/bottom) and focuses the new pane.
  Future<TerminalSession?> splitActivePane(Axis axis) async {
    if (_sessions.isEmpty) return null;
    _syncTabsInvariant();
    final tab = activeTab;
    final current = activeSession;
    final newSession = createSession(
      name: 'Pane ${_sessions.length + 1}',
      workingDirectory: current.activeWorkingDirectory,
      createTab: false,
    );
    final replacement = TerminalPaneSplit(
      axis: axis,
      ratio: 0.5,
      first: TerminalPaneLeaf(current.id),
      second: TerminalPaneLeaf(newSession.id),
    );
    tab.root = tab.root.replaceLeaf(current.id, replacement);
    tab.focusedSessionId = newSession.id;
    _activeSessionIndex = _sessions.length - 1;
    _notifyFocusTransfer(current, newSession);
    notifyListeners();
    saveState();

    if (SettingsService().startInRealShell) {
      newSession.hasAttemptedAutoStart = true;
      await startRealPty(newSession.id);
    }
    return newSession;
  }

  /// Focuses the pane with [sessionId] (switching tabs if necessary).
  bool focusPane(String sessionId) {
    final idx = _sessions.indexWhere((s) => s.id == sessionId);
    if (idx == -1) return false;
    setActiveSession(idx);
    return true;
  }

  /// Cycles focus across panes inside the active tab.
  void cyclePaneFocus({bool reverse = false}) {
    final ids = activeTab.sessionIds;
    if (ids.length <= 1) return;
    final currentIdx = ids.indexOf(activeSession.id);
    final nextIdx = currentIdx == -1
        ? 0
        : (reverse
              ? (currentIdx - 1 + ids.length) % ids.length
              : (currentIdx + 1) % ids.length);
    focusPane(ids[nextIdx]);
  }

  /// Closes the pane with [sessionId]. If it was the last pane in its tab,
  /// closes the tab cleanly (creating a fresh session if no tabs remain).
  bool closePane(String sessionId) {
    final idx = _sessions.indexWhere((s) => s.id == sessionId);
    if (idx == -1) return false;
    removeSession(idx);
    return true;
  }

  /// Closes the currently focused pane.
  bool closeActivePane() {
    if (_sessions.isEmpty) return false;
    return closePane(activeSession.id);
  }

  /// Updates the split ratio of [splitNode] (clamped to `[0.15, 0.85]`).
  void updateSplitRatio(TerminalPaneSplit splitNode, double newRatio) {
    final clamped = newRatio.clamp(0.15, 0.85).toDouble();
    if ((splitNode.ratio - clamped).abs() < 0.001) return;
    splitNode.ratio = clamped;
    notifyListeners();
    saveState();
  }

  String panesOutput() {
    final ids = activeTab.sessionIds;
    final sb = StringBuffer('=== Active Tab Panes (${activeTab.name}) ===\n');
    for (var i = 0; i < ids.length; i++) {
      final s = getSession(ids[i]);
      if (s == null) continue;
      final marker = s.id == activeSession.id ? '*' : ' ';
      final mode = s.isRealPtyActive ? 'REAL PTY' : 'NORMAL';
      final cwd = s.activeWorkingDirectory ?? '(home)';
      sb.writeln('$marker ${i + 1}. ${s.name} [$mode] ($cwd)');
    }
    return sb.toString().trimRight();
  }

  String tuiStatusOutput() {
    final buf = activeSession.ansiBuffer;
    return '=== TUI Protocol Status (${activeSession.name}) ===\n'
        'Alternate screen: ${buf.isAlternateScreen ? "on" : "off"}\n'
        'Bracketed paste (?2004): ${buf.bracketedPasteMode ? "on" : "off"}\n'
        'App cursor keys (?1 DECCKM): ${buf.applicationCursorKeys ? "on" : "off"}\n'
        'Mouse tracking: ${buf.mouseTrackingMode.name}\n'
        'SGR mouse (?1006): ${buf.sgrMouseMode ? "on" : "off"}\n'
        'Focus events (?1004): ${buf.focusEventMode ? "on" : "off"}';
  }

  Future<void> stopAllPtys() async {
    final channel = const MethodChannel('com.termode/native_shell');
    for (final session in _sessions) {
      if (session.isShellActive) {
        try {
          await channel.invokeMethod('ptyStop', {'sessionId': session.id});
        } catch (e) {
          debugPrint('Error stopping PTY during dispose: $e');
        }
        session.isShellActive = false;
      }
      if (session.isRealPtyActive) {
        try {
          await channel.invokeMethod('realPtyStop', {'sessionId': session.id});
        } catch (e) {
          debugPrint('Error stopping real PTY during dispose: $e');
        }
        session.isRealPtyActive = false;
        session.isPtyInteractionActive = false;
      }
    }
    notifyListeners();
    await saveState();
    unawaited(BackgroundExecutionService().stopForegroundService());
  }

  String tabsOutput() {
    _syncTabsInvariant();
    final sb = StringBuffer('=== Tabs ===\n');
    for (var i = 0; i < _tabs.length; i++) {
      final tab = _tabs[i];
      final marker = i == _activeTabIndex ? '*' : ' ';
      final session = getSession(tab.focusedSessionId);
      final mode = session != null && session.isRealPtyActive
          ? 'REAL PTY'
          : (session != null && session.isShellActive ? 'PTY' : 'NORMAL');
      final paneSuffix = tab.isSplit ? ' (${tab.sessionIds.length} panes)' : '';
      sb.writeln('$marker ${i + 1}. ${tab.name} [$mode]$paneSuffix');
    }
    return sb.toString().trimRight();
  }

  Future<String> newTab() async {
    addSession();
    return 'Created ${activeSession.name}.';
  }

  String closeActiveTab() {
    final oldName = activeTab.name;
    closeTab(_activeTabIndex);
    return 'Closed $oldName.';
  }

  String renameActiveTab(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      return 'Usage: tab-rename <name>';
    }
    activeSession.name = trimmed;
    activeTab.name = trimmed;
    _touchSession(activeSession);
    notifyListeners();
    saveState();
    return 'Renamed tab to $trimmed.';
  }

  String switchTab(int oneBasedIndex) {
    final index = oneBasedIndex - 1;
    if (index < 0 || index >= _tabs.length) {
      return 'tab-switch: invalid tab number';
    }
    setActiveTab(index);
    return 'Switched to ${activeTab.name}.';
  }

  String sessionInfo() {
    final session = activeSession;
    final mode = session.isRealPtyActive
        ? 'REAL PTY'
        : session.isShellActive
        ? 'PTY'
        : 'NORMAL';
    final pty = session.isRealPtyActive || session.isShellActive
        ? 'running'
        : 'stopped';
    final sb = StringBuffer();
    sb.writeln('Session: ${session.name}');
    sb.writeln('Mode: $mode');
    sb.writeln('PTY: $pty');
    sb.writeln('Scrollback: ${session.lines.length} / $maxScrollbackLines');
    sb.writeln('History: ${session.commandHistory.length}');
    sb.writeln(
      'Preferred cwd: ${session.preferredWorkingDirectory ?? "(home)"}',
    );
    sb.writeln(
      'Tracked cwd: ${session.lastKnownWorkingDirectory ?? "(unknown)"}',
    );
    sb.writeln('Created: ${session.createdAt.toIso8601String()}');
    sb.write('Updated: ${session.updatedAt.toIso8601String()}');
    return sb.toString();
  }

  void setPreferredWorkingDirectory(String directory) {
    activeSession.preferredWorkingDirectory = directory;
    activeSession.lastKnownWorkingDirectory = directory;
    _touchSession(activeSession);
    notifyListeners();
    saveState();
  }

  Future<String> _safeInitialWorkingDirectory(TerminalSession session) async {
    final home = Directory(await _runtimeHomePath()).absolute;
    if (!home.existsSync()) {
      home.createSync(recursive: true);
    }
    final preferred = session.preferredWorkingDirectory;
    if (preferred == null || preferred.trim().isEmpty) {
      return home.path;
    }
    final dir = Directory(preferred).absolute;
    final dirPath = _normalizeHostPath(dir.path);
    final homePath = _normalizeHostPath(home.path);
    final safe =
        dirPath == homePath ||
        dirPath.startsWith('$homePath${Platform.pathSeparator}');
    if (safe && dir.existsSync()) {
      return dir.path;
    }
    session.preferredWorkingDirectory = home.path;
    session.lastKnownWorkingDirectory = home.path;
    return home.path;
  }

  Future<String> _runtimeHomePath() async {
    const channel = MethodChannel('com.termode/native_shell');
    try {
      final Map<dynamic, dynamic>? paths = await channel.invokeMethod(
        'getPaths',
      );
      final home = paths?['home']?.toString();
      if (home != null && home.isNotEmpty) return home;
    } catch (_) {
      // Fall back to Dart runtime paths below.
    }
    try {
      final paths = await RuntimeBootstrapService().getPaths();
      return paths['home']!;
    } catch (_) {
      return Directory.current.path;
    }
  }

  Future<void> sendCdToRealPty(String directory) async {
    final channel = const MethodChannel('com.termode/native_shell');
    final quoted = _shellQuote(directory);
    await channel.invokeMethod('realPtySend', {
      'sessionId': activeSession.id,
      'text': 'cd $quoted\n',
    });
    _applyWorkingDirectory(activeSession, directory, notify: true);
    await saveState();
  }

  String _shellQuote(String value) {
    return "'${value.replaceAll("'", "'\"'\"'")}'";
  }

  String _normalizeHostPath(String path) {
    if (Platform.pathSeparator == r'\') {
      return path.replaceAll('/', r'\');
    }
    return path.replaceAll(r'\', '/');
  }

  void clearActiveTranscript() {
    activeSession.lines.clear();
    activeSession.ansiBuffer.clearScreen();
    activeSession.ansiParser.clearPending();
    _touchSession(activeSession);
    notifyListeners();
    saveState();
  }

  String historyOutput({bool clear = false}) {
    if (clear) {
      activeSession.commandHistory.clear();
      activeSession.historyIndex = 0;
      _touchSession(activeSession);
      saveState();
      return 'History cleared.';
    }
    if (activeSession.commandHistory.isEmpty) {
      return 'No command history.';
    }
    final sb = StringBuffer('=== History ===\n');
    for (var i = 0; i < activeSession.commandHistory.length; i++) {
      sb.writeln('${i + 1}. ${activeSession.commandHistory[i]}');
    }
    return sb.toString().trimRight();
  }

  String sessionDoctor({bool verbose = false}) {
    final activeValid =
        _activeSessionIndex >= 0 && _activeSessionIndex < _sessions.length;
    final duplicateIds =
        _sessions.map((s) => s.id).toSet().length != _sessions.length;
    final scrollbackOk = _sessions.every(
      (session) => session.lines.length <= maxScrollbackLines,
    );
    final historyOk = _sessions.every(
      (session) => session.commandHistory.length <= 500,
    );
    final ptyOk = !duplicateIds;
    final healthy = activeValid && ptyOk && scrollbackOk && historyOk;
    final sb = StringBuffer();
    sb.writeln('=== Session Doctor ===');
    sb.writeln('Sessions: ${_sessions.length}');
    sb.writeln('Active: ${activeValid ? _activeSessionIndex + 1 : "INVALID"}');
    sb.writeln('PTY: ${ptyOk ? "OK" : "CHECK"}');
    sb.writeln('Persistence: OK');
    sb.writeln('Scrollback: ${scrollbackOk ? "OK" : "CHECK"}');
    sb.writeln('History: ${historyOk ? "OK" : "CHECK"}');
    if (verbose) {
      sb.writeln('Max Scrollback: $maxScrollbackLines');
      for (final session in _sessions) {
        sb.writeln(
          '${session.id}: ${session.name}, lines=${session.lines.length}, history=${session.commandHistory.length}',
        );
      }
    }
    sb.write('Overall: ${healthy ? "HEALTHY" : "UNHEALTHY"}');
    return sb.toString();
  }

  String keyboardTestOutput() {
    final mode = activeSession.isPtyInteractionActive ? 'REAL PTY' : 'NORMAL';
    return '=== Keyboard Test ===\n'
        'CTRL: available\n'
        'ESC: available\n'
        'TAB: available\n'
        'Arrows: available\n'
        'Paste: available\n'
        'Mode: $mode';
  }

  String keyboardSettingsOutput() {
    final settings = SettingsService();
    return '=== Keyboard Settings ===\n'
        'CTRL toggle: available\n'
        'Paste warning: ${settings.pasteWarningThreshold}\n'
        'Paste limit: ${settings.pasteHardLimit}\n'
        'Mode: ${activeSession.isPtyInteractionActive ? "REAL PTY" : "NORMAL"}';
  }

  String terminalSettingsOutput() {
    final settings = SettingsService();
    return 'Font size: ${settings.fontSize.toStringAsFixed(1)}\n'
        'Line height: ${settings.lineHeight.toStringAsFixed(2)}\n'
        'Cursor: ${settings.cursorStyle}\n'
        'Blink: ${settings.blinkingCursor ? "yes" : "no"}\n'
        'Scrollback: ${settings.maxScrollbackLines}\n'
        'ANSI renderer: ${settings.enableAnsiRenderer ? "on" : "off"}\n'
        'ANSI debug: ${settings.ansiDebugMode ? "on" : "off"}';
  }

  String inputTestOutput() {
    return '=== Input Test ===\n'
        '- Type text\n'
        '- Backspace\n'
        '- Press Enter\n'
        '- Try arrows\n'
        '- Try Ctrl+C\n'
        '- Try paste';
  }

  String ansiTestOutput() {
    return '=== ANSI Test ===\n'
        'normal text\n'
        '\u001B[1mbold text\u001B[0m\n'
        '\u001B[4munderline text\u001B[0m\n'
        '\u001B[31mred\u001B[0m \u001B[32mgreen\u001B[0m \u001B[94mbright blue\u001B[0m\n'
        '\u001B[43mbackground yellow\u001B[0m\n'
        '\u001B[38;5;208m256-color orange\u001B[0m\n'
        '\u001B[38;2;120;200;255mtruecolor sky\u001B[0m\n'
        'wrap sample: abcdefghijklmnopqrstuvwxyz abcdefghijklmnopqrstuvwxyz';
  }

  String resizeInfoOutput() {
    final session = activeSession;
    return 'Cols: ${session.lastResizeCols ?? session.ansiBuffer.cols}\n'
        'Rows: ${session.lastResizeRows ?? session.ansiBuffer.visibleRows}\n'
        'Last resize: ${session.lastResizeAt?.toIso8601String() ?? "never"}\n'
        'PTY notified: ${session.lastResizeNotified ? "yes" : "no"}';
  }

  String scrollTestOutput(int requestedLines) {
    final count = requestedLines.clamp(1, 5000).toInt();
    final width = count < 1000 ? 3 : 4;
    return List.generate(
      count,
      (index) => '${(index + 1).toString().padLeft(width, '0')} test line',
    ).join('\n');
  }

  String handlePasteText(String text) {
    final settings = SettingsService();
    if (text.isEmpty) return 'Clipboard is empty.';
    if (text.length > settings.pasteHardLimit) {
      activeSession.blockedPasteText = null;
      return 'Paste too large. Limit: ${settings.pasteHardLimit} chars.';
    }
    if (text.length > settings.pasteWarningThreshold) {
      activeSession.blockedPasteText = text;
      return 'Paste is large: ${text.length} chars.\nUse paste-force to send it.';
    }
    activeSession.blockedPasteText = null;
    return '';
  }

  Future<String> pasteForce() async {
    final text = activeSession.blockedPasteText;
    if (text == null || text.isEmpty) return 'No blocked paste.';
    activeSession.blockedPasteText = null;
    if (activeSession.isPtyInteractionActive) {
      await sendPasteToRealPty(text);
      return 'Pasted ${text.length} chars.';
    }
    return 'Paste ready: ${text.length} chars.';
  }

  /// Formats [text] with bracketed paste delimiters (`ESC[200~...ESC[201~`) if
  /// the active session has DECSET 2004 enabled.
  String formatPasteForActiveSession(String text) {
    if (_sessions.isEmpty) return text;
    return activeSession.ansiBuffer.formatPastePayload(text);
  }

  /// Sends clipboard paste text to the target PTY, wrapping in bracketed paste
  /// sequences when DECSET 2004 is enabled.
  Future<void> sendPasteToRealPty(String text, {String? sessionId}) async {
    final targetId = sessionId ?? activeSession.id;
    final target = getSession(targetId) ?? activeSession;
    final payload = target.ansiBuffer.formatPastePayload(text);
    await sendRawRealPtyInputForSession(target.id, payload);
  }

  Future<String> copyLastOutputLine() async {
    for (final line in activeSession.lines.reversed) {
      if (line.type != LineType.input && line.text.trim().isNotEmpty) {
        await Clipboard.setData(ClipboardData(text: line.text));
        return 'Copied 1 line.';
      }
    }
    return 'No output line to copy.';
  }

  Future<String> copySessionLines([int? requested]) async {
    final maxLines = requested == null ? 100 : requested.clamp(1, 5000).toInt();
    final transcript = activeSession.lines
        .map((line) => line.text)
        .where((line) => line.trim().isNotEmpty)
        .toList();
    final selected = transcript.length > maxLines
        ? transcript.sublist(transcript.length - maxLines)
        : transcript;
    await Clipboard.setData(ClipboardData(text: selected.join('\n')));
    return 'Copied ${selected.length} lines.';
  }

  Future<void> executeCommand(String command) async {
    final trimmed = command.trim();

    // Intercept host commands if PTY interaction is active
    if (activeSession.isPtyInteractionActive) {
      final parts = trimmed.split(RegExp(r'\s+'));
      final firstToken = parts.isNotEmpty ? parts[0] : '';
      const hostCommands = {
        'welcome',
        'guide',
        'user-guide',
        'android-guide',
        'getting-started',
        'first-run',
        'commands',
        'examples',
        'glossary',
        'onboarding-doctor',
        'doctor',
        'beta',
        'beta-status',
        'beta-doctor',
        'beta-score',
        'beta-checklist',
        'beta-known-limits',
        'beta-next',
        'beta-candidate',
        'build-info',
        'feedback',
        'rc-checklist',
        'rc-status',
        'prefix-info',
        'prefix-init',
        'prefix-doctor',
        'prefix-status',
        'path-info',
        'path-status',
        'path-preview',
        'path-doctor',
        'env-info',
        'env-status',
        'env-preview',
        'env-doctor',
        'env-check',
        'env-script',
        'bin-list',
        'bin-which',
        'bin-doctor',
        'shim-info',
        'shim-list',
        'shim-doctor',
        'runtime-pkg',
        'runtime-abi',
        'hello-bin',
        'git',
        'git-status',
        'git-info',
        'termode-git',
        'ssh-keygen',
        'node',
        'node-status',
        'node-info',
        'node-doctor',
        'node-artifact',
        'npm',
        'npx',
        'npm-doctor',
        'npm-status',
        'npm-info',
        'npm-init',
        'npm-run',
        'npm-cache',
        'npm-pkg',
        'npm-install',
        'npm-i',
        'npm-audit',
        'npm-view',
        'npm-update',
        'python',
        'python3',
        'python-doctor',
        'python-env',
        'python-status',
        'python-setup',
        'pip',
        'pip3',
        'pip-doctor',
        'pip-setup',
        'pip-list',
        'pip-show',
        'pip-install',
        'pip-uninstall',
        'pip-freeze',
        'pip-upgrade',
        'pip-outdated',
        'registry-doctor',
        'pkg-doctor',
        'osint-doctor',
        'osint-setup',
        'sherlock',
        'maigret',
        'stack-list',
        'stack-init',
        'stack-info',
        'stack-doctor',
        'git-plan',
        'git-version',
        'git-doctor',
        'git-test-plan',
        'git-workspace-smoke-plan',
        'git-build-status',
        'git-build-host-strategy',
        'git-build-plan',
        'git-build-requirements',
        'git-build-next',
        'git-source-status',
        'git-source-plan',
        'git-deps-status',
        'git-deps-plan',
        'git-build-inputs',
        'git-build-blockers',
        'git-perl-status',
        'git-source-version',
        'git-source-checklist',
        'git-deps-minimal',
        'git-build-next-steps',
        'git-build-readiness',
        'git-artifact',
        'git-exec-probe',
        'git-smoke-test',
        'toolchain-status',
        'toolchain-doctor',
        'toolchain-plan',
        'toolchain-list',
        'toolchain-info',
        'toolchain-eval',
        'plugins',
        'plugin-list',
        'plugin-scan',
        'plugin-info',
        'plugin-enable',
        'plugin-disable',
        'plugin-verify',
        'plugin-trust',
        'wakelock',
        'bg-status',
        'foreground-status',
        'git-conflicts',
        'git-workflow-status',
        'git-stash-list',
        'hardening-status',
        'hardening-doctor',
        'storage-audit',
        'cache-clean',
        'rc-gate',
        'rc-qa',
        'termode',
        'runtime-install',
        'dev-setup',
        'dev-doctor',
        'settings-summary',
        'settings-doctor',
        'settings-reset-safe',
        'theme-test',
        'status',
        'version',
        'release-notes',
        'changelog',
        'bug-report',
        'qa-checklist',
        'qa-run',
        'qa-status',
        'qa-report',
        'qa-reset',
        'pkg',
        'runtime-tools',
        'runtime-doctor',
        'runtime-capabilities',
        'runtime-exec-test',
        'runtime-plan',
        'runtime-freeze',
        'runtime-candidates',
        'runtime-candidate',
        'runtime-decision',
        'runtime-risks',
        'runtime-next',
        'runtime-research-doctor',
        'bundled-runtime-info',
        'bundled-runtime-test',
        'bundled-runtime-doctor',
        'bundled-runtime-paths',
        'bundled-runtime-plan',
        'native-tool',
        'js-proof',
        'js-engine-candidates',
        'js-engine-candidate',
        'js-engine-decision',
        'js-engine-risks',
        'js-engine-next',
        'js-engine-doctor',
        'quickjs',
        'duktape',
        'localhost-doctor',
        'localhost-capabilities',
        'port-check',
        'http-test',
        'preview-url',
        'preview',
        'preview-copy',
        'preview-open',
        'preview-check',
        'preview-history',
        'preview-clear-history',
        'preview-settings',
        'preview-doctor',
        'preview-help',
        'devserver-help',
        'dev-server',
        'server',
        'server-list',
        'server-stop',
        'server-logs',
        'server-open',
        'server-doctor',
        'storage-status',
        'storage',
        'storage-link',
        'storage-unlink',
        'storage-list',
        'storage-read',
        'storage-write',
        'storage-delete',
        'storage-mkdir',
        'storage-projects',
        'storage-test',
        'storage-help',
        'workspace',
        'workspace-info',
        'workspace-init',
        'workspace-list',
        'workspace-cd',
        'workspace-open',
        'workspace-remove',
        'workspace-doctor',
        'workspace-import-storage',
        'workspace-export-storage',
        'pwd-host',
        'host-pwd',
        'host-ls',
        'host-cat',
        'host-write',
        'host-touch',
        'host-mkdir',
        'host-rm',
        'shell-doctor',
        'keyboard-help',
        'real-pty-help',
        'normal-mode',
        'stop-shell',
        'mode',
        'whereami',
        'default-shell',
        'termode-shell',
        'host-help',
        'reload-helpers',
        'tabs',
        'tab-new',
        'tab-close',
        'tab-rename',
        'tab-switch',
        'session-info',
        'session-clear',
        'session-doctor',
        'history',
        'keyboard-test',
        'keyboard-settings',
        'terminal-settings',
        'input-test',
        'ansi-test',
        'resize-info',
        'scroll-test',
        'copy-last',
        'copy-session',
        'paste-force',
        'raw-mode',
        'split-h',
        'split-v',
        'pane-close',
        'pane-next',
        'pane-list',
        'tui-status',
      };

      bool isHostCommand = hostCommands.contains(firstToken);
      if (activeSession.isPtyInteractionActive &&
          isHostCommand &&
          (firstToken == 'python' ||
              firstToken == 'python3' ||
              firstToken == 'pip' ||
              firstToken == 'pip3' ||
              firstToken == 'node' ||
              firstToken == 'npm' ||
              firstToken == 'npx' ||
              firstToken == 'git')) {
        final prefixPaths = await RuntimePrefixService().paths();
        if (firstToken == 'python' ||
            firstToken == 'python3' ||
            firstToken == 'pip' ||
            firstToken == 'pip3') {
          final pyBin = File(prefixPaths['pythonBin']!);
          if (pyBin.existsSync()) {
            isHostCommand = false;
          }
        } else if (firstToken == 'node') {
          final nodeBin = File('${prefixPaths['bin']}/node');
          if (nodeBin.existsSync()) {
            isHostCommand = false;
          }
        } else if (firstToken == 'npm' || firstToken == 'npx') {
          final nodeBin = File('${prefixPaths['bin']}/node');
          final npmCli = File(
            '${prefixPaths['lib']}/node_modules/npm/bin/npm-cli.js',
          );
          if (nodeBin.existsSync() && npmCli.existsSync()) {
            isHostCommand = false;
          }
        } else if (firstToken == 'git') {
          final gitBin = File('${prefixPaths['bin']}/git');
          final subcommand = _extractGitSubcommand(parts);
          if (gitBin.existsSync() &&
              (subcommand == null ||
                  !_remoteGitSubcommands.contains(subcommand))) {
            isHostCommand = false;
          }
        }
      }

      if (isHostCommand) {
        _recordHistory(activeSession, trimmed);
        // Log the command locally so it shows on screen
        _appendHostInterceptionOutput(activeSession, '$trimmed\n');

        // Execute host command via CommandService
        final commandService = CommandService(vfs, activeSession.id);
        final result = await commandService.execute(trimmed);

        if (result.shouldClear) {
          activeSession.lines.clear();
          activeSession.ansiBuffer.clearScreen();
        } else if (result.output.isNotEmpty) {
          _appendHostInterceptionOutput(
            activeSession,
            '${result.output}\n',
            isError: result.isError,
          );
        }

        if (!result.isError &&
            result.shouldReloadShellHelpers &&
            activeSession.isPtyInteractionActive) {
          final reloaded = await reloadShellHelpersForSession(
            activeSession.id,
            silent: true,
          );
          if (reloaded) {
            final message = result.helperReloadSuccessMessage;
            if (message != null && message.isNotEmpty) {
              _appendHostInterceptionOutput(activeSession, '$message\n');
            }
          } else {
            _appendHostInterceptionOutput(
              activeSession,
              '${result.helperReloadFailureMessage ?? 'Helper reload failed. Run: reload-helpers'}\n',
              isError: true,
            );
          }
        }

        // If interaction mode is still active, trigger new PTY prompt
        if (activeSession.isPtyInteractionActive) {
          final channel = const MethodChannel('com.termode/native_shell');
          try {
            await channel.invokeMethod('realPtySend', {
              'sessionId': activeSession.id,
              'text': '',
            });
          } catch (e) {
            debugPrint('Error triggering prompt refresh: $e');
          }
        }
        notifyListeners();
        saveState();
        return;
      }

      // Not a host command, forward directly to PTY
      final channel = const MethodChannel('com.termode/native_shell');
      try {
        _recordHistory(activeSession, command);
        _clearHelperReloadState(activeSession.id);

        if (firstToken == 'cd') {
          _trackPtyCd(activeSession, trimmed);
        }

        await channel.invokeMethod('realPtySend', {
          'sessionId': activeSession.id,
          'text': command,
        });

        if (firstToken == 'cd' ||
            trimmed.contains('cd ') ||
            trimmed.contains('pushd') ||
            trimmed.contains('popd')) {
          Future.delayed(const Duration(milliseconds: 180), () {
            syncPtyCwd(activeSession);
          });
        }
        saveState();
      } catch (e) {
        _appendSessionLine(
          activeSession,
          'Error sending PTY input: $e',
          LineType.error,
        );
        notifyListeners();
      }
      return;
    }

    activeSession.isLastLinePty = false;
    if (SettingsService().enableAnsiRenderer) {
      final parser = AnsiParser(activeSession.ansiBuffer);
      parser.write('$currentPrompt$command\n');
    }

    // Guard against concurrent native executions in the same session
    if (activeSession.isExecutingNativeCommand) {
      activeSession.lines.add(
        TerminalLine(
          text:
              'android-shell: A native command is already executing in this session.',
          type: LineType.error,
        ),
      );
      notifyListeners();
      return;
    }

    // Add input prompt (with active directory) to terminal logs
    _appendSessionLine(activeSession, '$currentPrompt$command', LineType.input);

    if (trimmed.isNotEmpty) {
      _recordHistory(activeSession, trimmed);

      final isNative = trimmed.startsWith('android-shell');
      if (isNative) {
        activeSession.isExecutingNativeCommand = true;
        notifyListeners();
      }

      try {
        // Run execution asynchronously
        final commandService = CommandService(vfs, activeSession.id);
        final result = await commandService.execute(trimmed);

        if (result.shouldClear) {
          activeSession.lines.clear();
          activeSession.ansiBuffer.clearScreen();
        } else if (result.output.isNotEmpty) {
          if (SettingsService().enableAnsiRenderer) {
            final parser = AnsiParser(activeSession.ansiBuffer);
            if (result.isError) {
              parser.write('\u001B[31m${result.output}\u001B[0m\n');
            } else {
              parser.write('${result.output}\n');
            }
          }
          _appendSessionLine(
            activeSession,
            result.output,
            result.isError ? LineType.error : LineType.output,
          );
        }
      } finally {
        if (isNative) {
          activeSession.isExecutingNativeCommand = false;
          notifyListeners();
        }
      }
    }

    notifyListeners();
    saveState();
  }

  Future<void> cancelActiveNativeCommand() async {
    if (activeSession.isExecutingNativeCommand) {
      final nativeService = NativeCommandService();
      await nativeService.cancel(activeSession.id);
    }
  }

  String? navigateHistoryUp() {
    if (activeSession.commandHistory.isEmpty) return null;

    if (activeSession.historyIndex > 0) {
      activeSession.historyIndex--;
      return activeSession.commandHistory[activeSession.historyIndex];
    } else if (activeSession.historyIndex == 0) {
      return activeSession.commandHistory[0];
    }

    return null;
  }

  String? navigateHistoryDown() {
    if (activeSession.commandHistory.isEmpty) return null;

    if (activeSession.historyIndex < activeSession.commandHistory.length - 1) {
      activeSession.historyIndex++;
      return activeSession.commandHistory[activeSession.historyIndex];
    } else {
      activeSession.historyIndex = activeSession.commandHistory.length;
      return ''; // Clear input field
    }
  }

  void clearTerminal() {
    clearActiveTranscript();
  }

  // Persistence Operations

  /// Schedules a debounced `saveState()` to coalesce bursty UI/settings writes.
  void scheduleSaveState({
    Duration delay = const Duration(milliseconds: 350),
  }) {
    _saveDebounceTimer?.cancel();
    _saveDebounceTimer = Timer(delay, () {
      unawaited(saveState());
    });
  }

  Future<void> saveState() async {
    _saveDebounceTimer?.cancel();
    _saveDebounceTimer = null;
    final settings = SettingsService();
    for (final session in _sessions) {
      _trimSessionScrollback(session);
    }
    _syncTabsInvariant();
    final state = {
      'settings': settings.toJson(),
      'activeSessionIndex': _activeSessionIndex,
      'activeTabIndex': _activeTabIndex,
      'sessions': _sessions.map((s) => s.toJson()).toList(),
      'tabs': _tabs.map((t) => t.toJson()).toList(),
      'previewHistory': PreviewService().historyToJson(),
    };
    await _persistenceService.saveState(state);
  }

  Future<void> loadPersistedState() async {
    final state = await _persistenceService.loadState();
    if (state != null) {
      try {
        final settingsJson = state['settings'] as Map<String, dynamic>?;
        SettingsService().loadFromJson(settingsJson);

        PreviewService().loadHistoryFromJson(
          state['previewHistory'] as List<dynamic>?,
        );

        final sessionsJson = state['sessions'] as List<dynamic>?;
        if (sessionsJson != null && sessionsJson.isNotEmpty) {
          _sessions.clear();
          _tabs.clear();
          for (final sessionJson in sessionsJson) {
            final session = TerminalSession.fromJson(
              sessionJson as Map<String, dynamic>,
            );
            session.isRealPtyActive = false;
            session.isPtyInteractionActive = false;
            session.isShellActive = false;
            session.isExecutingNativeCommand = false;
            session.isLastLinePty = false;
            session.isPtyInitializing = false;
            session.hasAttemptedAutoStart = false;
            session.ansiBuffer.clearScreen();
            session.ansiParser.clearPending();
            _attachSessionCallbacks(session);
            _trimSessionScrollback(session);
            _sessions.add(session);
          }
          final tabsJson = state['tabs'] as List<dynamic>?;
          if (tabsJson != null) {
            for (final tabJson in tabsJson) {
              _tabs.add(
                TerminalTabLayout.fromJson(
                  Map<String, dynamic>.from(tabJson as Map),
                ),
              );
            }
          }
          _activeSessionIndex = state['activeSessionIndex'] as int? ?? 0;
          if (_activeSessionIndex >= _sessions.length) {
            _activeSessionIndex = 0;
          }
          _activeTabIndex = state['activeTabIndex'] as int? ?? 0;
          _syncTabsInvariant();
        }
      } catch (e) {
        debugPrint('Error loading persisted state: $e');
        _sessions.clear();
        _tabs.clear();
        _createNewSession();
        _activeSessionIndex = 0;
        _activeTabIndex = 0;
      }
      notifyListeners();
    }
    await _autoStartShellForActiveSession();
  }

  Future<void> resetState() async {
    await _persistenceService.clearState();

    SettingsService().loadFromJson({'fontSize': 14.0, 'themeColor': 'Green'});

    _sessions.clear();
    _tabs.clear();
    _createNewSession();
    _activeSessionIndex = 0;
    _activeTabIndex = 0;

    notifyListeners();
  }

  void clearMemoryStateForTesting() {
    _saveDebounceTimer?.cancel();
    _saveDebounceTimer = null;
    _sessions.clear();
    _tabs.clear();
    _lastViewportCols = null;
    _lastViewportRows = null;
    _createNewSession();
    _activeSessionIndex = 0;
    _activeTabIndex = 0;
    for (final state in _pendingHelperReloads.values) {
      state.timeout?.cancel();
    }
    _pendingHelperReloads.clear();
    _orphanHelperMarkerBuffers.clear();
    notifyListeners();
  }

  String exportState() {
    final settings = SettingsService();
    _syncTabsInvariant();
    final state = {
      'settings': settings.toJson(),
      'activeSessionIndex': _activeSessionIndex,
      'activeTabIndex': _activeTabIndex,
      'sessions': _sessions.map((s) => s.toJson()).toList(),
      'tabs': _tabs.map((t) => t.toJson()).toList(),
    };
    return jsonEncode(state);
  }

  Future<bool> importState(String jsonString) async {
    try {
      final decoded = jsonDecode(jsonString) as Map<String, dynamic>;

      final settingsJson = decoded['settings'] as Map<String, dynamic>?;
      SettingsService().loadFromJson(settingsJson);

      final sessionsJson = decoded['sessions'] as List<dynamic>?;
      if (sessionsJson != null && sessionsJson.isNotEmpty) {
        _sessions.clear();
        _tabs.clear();
        for (final sessionJson in sessionsJson) {
          _sessions.add(
            TerminalSession.fromJson(sessionJson as Map<String, dynamic>),
          );
        }
        for (final session in _sessions) {
          session.isRealPtyActive = false;
          session.isPtyInteractionActive = false;
          session.isShellActive = false;
          session.isExecutingNativeCommand = false;
          session.isLastLinePty = false;
          session.isPtyInitializing = false;
          session.hasAttemptedAutoStart = false;
          _trimSessionScrollback(session);
        }
        final tabsJson = decoded['tabs'] as List<dynamic>?;
        if (tabsJson != null) {
          for (final tabJson in tabsJson) {
            _tabs.add(
              TerminalTabLayout.fromJson(
                Map<String, dynamic>.from(tabJson as Map),
              ),
            );
          }
        }
        _activeSessionIndex = decoded['activeSessionIndex'] as int? ?? 0;
        if (_activeSessionIndex >= _sessions.length) {
          _activeSessionIndex = 0;
        }
        _activeTabIndex = decoded['activeTabIndex'] as int? ?? 0;
        _syncTabsInvariant();
      }

      notifyListeners();
      await saveState();
      return true;
    } catch (e) {
      debugPrint('Import state error: $e');
      return false;
    }
  }

  void setShellActive(String sessionId, bool active) {
    final sessionIndex = _sessions.indexWhere((s) => s.id == sessionId);
    if (sessionIndex != -1) {
      _sessions[sessionIndex].isShellActive = active;
      notifyListeners();
    }
  }

  void setPtyInteractionActive(String sessionId, bool active) {
    final sessionIndex = _sessions.indexWhere((s) => s.id == sessionId);
    if (sessionIndex != -1) {
      final session = _sessions[sessionIndex];
      session.isPtyInteractionActive = active;
      if (active) {
        session.isLastLinePty = false;
      } else {
        session.isRawInputMode = false;
      }
      notifyListeners();
    }
  }

  void setRawInputMode(String sessionId, bool enabled) {
    final sessionIndex = _sessions.indexWhere((s) => s.id == sessionId);
    if (sessionIndex != -1) {
      _sessions[sessionIndex].isRawInputMode = enabled;
      notifyListeners();
    }
  }

  void toggleActiveRawInputMode() {
    if (_sessions.isEmpty) return;
    final session = activeSession;
    session.isRawInputMode = !session.isRawInputMode;
    notifyListeners();
  }

  String sanitizePtyOutput(String text, {bool preserveBell = false}) {
    final settings = SettingsService();
    final debugMode = settings.showControlCharsHex;

    final buffer = StringBuffer();
    for (int i = 0; i < text.length; i++) {
      final codeUnit = text.codeUnitAt(i);
      // Useful characters to preserve:
      // - BEL (0x07) only when requested for OSC termination before ANSI parsing
      // - backspace (0x08)
      // - tab (0x09)
      // - newline (0x0A)
      // - carriage return (0x0D)
      // - ESC (0x1B)
      // - normal printable characters (0x20 to 0x7E)
      // - UTF-8 / multi-byte characters (codeUnit >= 0x80)
      if ((preserveBell && !debugMode && codeUnit == 0x07) ||
          codeUnit == 0x08 ||
          codeUnit == 0x09 ||
          codeUnit == 0x0A ||
          codeUnit == 0x0D ||
          codeUnit == 0x1B ||
          (codeUnit >= 0x20 && codeUnit != 0x7F)) {
        buffer.writeCharCode(codeUnit);
      } else {
        if (debugMode) {
          final hexStr = codeUnit
              .toRadixString(16)
              .toUpperCase()
              .padLeft(2, '0');
          buffer.write('[0x$hexStr]');
        } else {
          // Filter out (do nothing)
        }
      }
    }
    return buffer.toString();
  }

  void _processPtyOutput(
    String sessionId,
    String text, {
    required bool isRealPty,
  }) {
    final sessionIndex = _sessions.indexWhere((s) => s.id == sessionId);
    if (sessionIndex == -1) return;
    final session = _sessions[sessionIndex];
    if (isRealPty) {
      session.isRealPtyActive = true;
    } else {
      session.isShellActive = true;
    }

    String sanitized = sanitizePtyOutput(text, preserveBell: true);

    if (isRealPty) {
      final filtered = _filterHelperReloadOutput(sessionId, sanitized);
      if (filtered == null) {
        notifyListeners();
        return;
      }
      if (filtered == _helperReloadFailureMessage) {
        _appendHelperReloadFailure(session);
        notifyListeners();
        return;
      }
      sanitized = filtered;

      final markerFiltered = _filterOrphanHelperReloadMarkers(
        sessionId,
        sanitized,
      );
      if (markerFiltered == null) {
        notifyListeners();
        return;
      }
      sanitized = markerFiltered;
    }

    if (SettingsService().enableAnsiRenderer) {
      try {
        session.ansiParser.writeChunk(sanitized);
      } catch (e, stackTrace) {
        debugPrint('ANSI parsing error in _processPtyOutput: $e\n$stackTrace');
      }
    }

    if (!SettingsService().showControlCharsHex && sanitized.contains('\u0007')) {
      sanitized = sanitized.replaceAll('\u0007', '');
    }

    // 2. Normalize CRLF and standalone CR to LF
    sanitized = sanitized.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

    // 3. Split by LF
    final parts = sanitized.split('\n');

    // 4. Remove echoed command if applicable
    if (!session.isPtyInteractionActive) {
      final lastSentInput = isRealPty
          ? session.lastSentRealPtyInput
          : session.lastSentPtyInput;
      if (lastSentInput != null) {
        if (parts.isNotEmpty && parts.first == lastSentInput) {
          parts.removeAt(0);
          if (isRealPty) {
            session.lastSentRealPtyInput = null;
          } else {
            session.lastSentPtyInput = null;
          }
        } else if (parts.isNotEmpty && parts.first.startsWith(lastSentInput)) {
          parts[0] = parts[0].substring(lastSentInput.length).trim();
          if (parts[0].isEmpty) {
            parts.removeAt(0);
          }
          if (isRealPty) {
            session.lastSentRealPtyInput = null;
          } else {
            session.lastSentPtyInput = null;
          }
        }
      }
    }

    // 5. Remove trailing shell prompt to avoid duplicate prompts
    if (!session.isPtyInteractionActive) {
      if (parts.isNotEmpty && !text.endsWith('\n') && !text.endsWith('\r')) {
        final lastPart = parts.last;
        final promptRegex = RegExp(r'^(?:.*[\$#]\s*)$');
        if (promptRegex.hasMatch(lastPart)) {
          parts.removeLast();
        }
      }
    }

    if (parts.isEmpty) {
      return;
    }

    if (session.lines.isEmpty) {
      session.lines.add(TerminalLine(text: '', type: LineType.output));
    }

    final lastLine = session.lines.last;
    if (lastLine.type == LineType.output && session.isLastLinePty) {
      session.lines[session.lines.length - 1] = TerminalLine(
        text: lastLine.text + parts.first,
        type: LineType.output,
      );
    } else {
      session.lines.add(TerminalLine(text: parts.first, type: LineType.output));
    }

    for (int i = 1; i < parts.length; i++) {
      session.lines.add(TerminalLine(text: parts[i], type: LineType.output));
    }

    session.isLastLinePty = true;
    _touchSession(session);
    _trimSessionScrollback(session);
    notifyListeners();
  }

  void appendPtyOutput(String sessionId, String text) {
    _processPtyOutput(sessionId, text, isRealPty: false);
  }

  void _handlePtyExit(String sessionId) {
    final sessionIndex = _sessions.indexWhere((s) => s.id == sessionId);
    if (sessionIndex == -1) return;
    final session = _sessions[sessionIndex];
    session.isShellActive = false;
    session.lastExitMessage = '[shell exited]';
    _appendSessionLine(session, '[shell exited]', LineType.output);
    notifyListeners();
  }

  void setRealPtyActive(String sessionId, bool active) {
    final sessionIndex = _sessions.indexWhere((s) => s.id == sessionId);
    if (sessionIndex != -1) {
      _sessions[sessionIndex].isRealPtyActive = active;
      notifyListeners();
    }
  }

  void appendRealPtyOutput(String sessionId, String text) {
    _processPtyOutput(sessionId, text, isRealPty: true);
  }

  Future<void> sendRawRealPtyInput(String text) async {
    if (_sessions.isEmpty) return;
    await sendRawRealPtyInputForSession(activeSession.id, text);
  }

  Future<void> sendRawRealPtyInputForSession(
    String sessionId,
    String text,
  ) async {
    final channel = const MethodChannel('com.termode/native_shell');
    final target = getSession(sessionId);
    try {
      _clearHelperReloadState(sessionId);
      await channel.invokeMethod('realPtySendRaw', {
        'sessionId': sessionId,
        'text': text,
      });
    } catch (e) {
      if (target != null) {
        _appendSessionLine(
          target,
          'Error sending raw PTY input: $e',
          LineType.error,
        );
        notifyListeners();
      }
    }
  }

  static const shellHelperReloadCommand =
      'printf "$helperReloadBeginMarker\\n"; '
      'if [ -f "\$TERMODE_USR/termode-shell-helpers.sh" ]; then '
      'if . "\$TERMODE_USR/termode-shell-helpers.sh" >/dev/null 2>&1; then '
      'printf "$helperReloadStatusMarker:0\\n"; '
      'else '
      'printf "$helperReloadStatusMarker:1\\n"; '
      'fi; '
      'else '
      'printf "$helperReloadStatusMarker:1\\n"; '
      'fi; '
      'printf "$helperReloadEndMarker\\n"\n';

  Future<bool> reloadShellHelpersForSession(
    String sessionId, {
    bool silent = false,
    bool waitForCompletion = false,
    Duration completionTimeout = const Duration(seconds: 2),
  }) async {
    final sessionIndex = _sessions.indexWhere((s) => s.id == sessionId);
    if (sessionIndex == -1) {
      return false;
    }
    final session = _sessions[sessionIndex];
    if (!session.isRealPtyActive) {
      return false;
    }

    final channel = const MethodChannel('com.termode/native_shell');
    final completer = waitForCompletion ? Completer<bool>() : null;
    try {
      if (silent || waitForCompletion) {
        _startHelperReloadTracking(
          sessionId,
          completer: completer,
          appendFailureOnFailure: !waitForCompletion,
        );
      }
      final bool? success = await channel.invokeMethod('realPtySendRaw', {
        'sessionId': sessionId,
        'text': shellHelperReloadCommand,
      });
      final reloaded = success ?? true;
      if (!reloaded) {
        _completeHelperReload(sessionId, false, appendFailure: false);
        return false;
      }
      if (waitForCompletion && completer != null) {
        return completer.future.timeout(
          completionTimeout,
          onTimeout: () {
            _completeHelperReload(sessionId, false);
            return false;
          },
        );
      }
      return reloaded;
    } catch (e) {
      _completeHelperReload(sessionId, false, appendFailure: false);
      debugPrint('Error reloading shell helpers: $e');
      return false;
    }
  }

  void _startHelperReloadTracking(
    String sessionId, {
    Completer<bool>? completer,
    required bool appendFailureOnFailure,
  }) {
    _clearHelperReloadState(sessionId);
    _pendingHelperReloads[sessionId] = _HelperReloadState(
      completer: completer,
      appendFailureOnFailure: appendFailureOnFailure,
    );
    _startHelperReloadTimeout(sessionId, _pendingHelperReloads[sessionId]!);
  }

  void _clearHelperReloadState(String sessionId) {
    final state = _pendingHelperReloads.remove(sessionId);
    state?.timeout?.cancel();
  }

  bool _isPromptOnlyLine(String line) {
    final trimmed = line
        .replaceAll(RegExp(r'\x1B\[[0-9;?]*[ -/]*[@-~]'), '')
        .trim();
    if (trimmed.isEmpty) {
      return true;
    }
    return RegExp(r'^[^\n]*[$#]\s*$').hasMatch(trimmed);
  }

  List<String> get _helperReloadMarkers => const [
    helperReloadBeginMarker,
    helperReloadStatusMarker,
    helperReloadEndMarker,
  ];

  String _stripCompleteHelperReloadMarkerLines(String text) {
    final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final hadTrailingNewline = normalized.endsWith('\n');
    final parts = normalized.split('\n');
    if (hadTrailingNewline && parts.isNotEmpty && parts.last.isEmpty) {
      parts.removeLast();
    }
    final kept = parts.where((line) {
      return !_helperReloadMarkers.any(line.contains);
    }).toList();
    if (kept.isEmpty) {
      return '';
    }
    return '${kept.join('\n')}${hadTrailingNewline ? '\n' : ''}';
  }

  bool _isHelperReloadMarkerPrefix(String text) {
    if (text.isEmpty) {
      return false;
    }
    return _helperReloadMarkers.any((marker) {
      final maxLen = text.length < marker.length ? text.length : marker.length;
      for (var len = 6; len <= maxLen; len++) {
        if (marker.startsWith(text.substring(text.length - len))) {
          return true;
        }
      }
      return false;
    });
  }

  String? _filterOrphanHelperReloadMarkers(String sessionId, String text) {
    final existing = _orphanHelperMarkerBuffers[sessionId];
    final combined = existing == null ? text : '${existing.toString()}$text';
    _orphanHelperMarkerBuffers.remove(sessionId);

    if (_helperReloadMarkers.any(combined.contains)) {
      final stripped = _stripCompleteHelperReloadMarkerLines(combined);
      if (stripped.isEmpty || _isHelperReloadMarkerPrefix(stripped)) {
        if (_isHelperReloadMarkerPrefix(stripped)) {
          _orphanHelperMarkerBuffers[sessionId] = StringBuffer(stripped);
        }
        return null;
      }
      return stripped;
    }

    if (_isHelperReloadMarkerPrefix(combined)) {
      _orphanHelperMarkerBuffers[sessionId] = StringBuffer(combined);
      return null;
    }

    return combined;
  }

  bool _isClearHelperReloadShellError(String text) {
    final lowered = text.toLowerCase();
    return lowered.contains('cannot open') ||
        lowered.contains('can\'t open') ||
        lowered.contains('permission denied') ||
        lowered.contains('syntax error') ||
        lowered.contains('not found');
  }

  void _startHelperReloadTimeout(String sessionId, _HelperReloadState state) {
    state.timeout?.cancel();
    state.timeout = Timer(const Duration(seconds: 2), () {
      _completeHelperReload(sessionId, false);
    });
  }

  void _completeHelperReload(
    String sessionId,
    bool success, {
    bool appendFailure = true,
  }) {
    final state = _pendingHelperReloads.remove(sessionId);
    if (state == null || state.completed) {
      return;
    }
    state.completed = true;
    state.timeout?.cancel();
    if (state.completer != null && !state.completer!.isCompleted) {
      state.completer!.complete(success);
    }
    if (!success && appendFailure && state.appendFailureOnFailure) {
      final sessionIndex = _sessions.indexWhere((s) => s.id == sessionId);
      if (sessionIndex != -1) {
        _appendHelperReloadFailure(_sessions[sessionIndex]);
        notifyListeners();
      }
    }
  }

  String? _filterHelperReloadOutput(String sessionId, String text) {
    final state = _pendingHelperReloads[sessionId];
    if (state == null) {
      return text;
    }

    final normalizedText = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

    if (_isClearHelperReloadShellError(normalizedText)) {
      state.statusCode = 1;
      _startHelperReloadTimeout(sessionId, state);
    }

    state.sawInternalOutput = true;
    final previousLength = state.buffer.length;
    state.buffer.write(normalizedText);
    _startHelperReloadTimeout(sessionId, state);

    final buffered = state.buffer.toString();
    final statusMatch = RegExp(
      '(?:^|\\n)\\s*${RegExp.escape(helperReloadStatusMarker)}\\s*:?\\s*(\\d+)\\s*(?=\\n|\$)',
    ).firstMatch(buffered);
    if (statusMatch != null) {
      state.statusCode = int.tryParse(statusMatch.group(1) ?? '1') ?? 1;
    }
    final endMatch = RegExp(
      '(?:^|\\n)\\s*${RegExp.escape(helperReloadEndMarker)}\\s*(?=\\n|\$)',
    ).firstMatch(buffered);
    if (endMatch != null) {
      final afterEndIndex = endMatch.end;
      var remainderStart = afterEndIndex - previousLength;
      if (remainderStart < 0) {
        remainderStart = 0;
      }
      if (remainderStart > normalizedText.length) {
        remainderStart = normalizedText.length;
      }
      _completeHelperReload(sessionId, state.statusCode == 0);
      var remainder = normalizedText.substring(remainderStart);
      remainder = remainder.replaceFirst(RegExp(r'^\n'), '');
      if (remainder.isEmpty || remainder.split('\n').every(_isPromptOnlyLine)) {
        return null;
      }
      return _stripCompleteHelperReloadMarkerLines(remainder);
    }

    return null;
  }

  void _appendHelperReloadFailure(TerminalSession session) {
    if (SettingsService().enableAnsiRenderer) {
      try {
        session.ansiParser.write('\u001B[31m$_helperReloadFailureMessage\u001B[0m\n');
      } catch (e) {
        debugPrint('ANSI parsing error: $e');
      }
    }
    _appendSessionLine(session, _helperReloadFailureMessage, LineType.error);
    session.isLastLinePty = false;
  }

  Future<void> sendRealPtyCtrlC() async {
    final channel = const MethodChannel('com.termode/native_shell');
    try {
      await channel.invokeMethod('realPtySendCtrlC', {
        'sessionId': activeSession.id,
      });
    } catch (e) {
      _appendSessionLine(
        activeSession,
        'Error sending Ctrl-C to PTY: $e',
        LineType.error,
      );
      notifyListeners();
    }
  }

  Future<void> sendRealPtyCtrlD() async {
    final channel = const MethodChannel('com.termode/native_shell');
    try {
      await channel.invokeMethod('realPtySendCtrlD', {
        'sessionId': activeSession.id,
      });
    } catch (e) {
      _appendSessionLine(
        activeSession,
        'Error sending Ctrl-D to PTY: $e',
        LineType.error,
      );
      notifyListeners();
    }
  }

  static const Set<String> _remoteGitSubcommands = {
    'clone',
    'fetch',
    'pull',
    'push',
    'remote',
    'submodule',
  };

  static String? _extractGitSubcommand(List<String> parts) {
    int i = 1;
    while (i < parts.length) {
      final token = parts[i];
      if (token == '-C' ||
          token == '-c' ||
          token == '--git-dir' ||
          token == '--work-tree' ||
          token == '--namespace') {
        i += 2;
        continue;
      }
      if (token.startsWith('-')) {
        i += 1;
        continue;
      }
      return token;
    }
    return null;
  }

  void _handleRealPtyExit(String sessionId) {
    final sessionIndex = _sessions.indexWhere((s) => s.id == sessionId);
    if (sessionIndex == -1) return;
    final session = _sessions[sessionIndex];
    session.isRealPtyActive = false;
    session.isPtyInteractionActive = false;
    session.isRawInputMode = false;
    session.isLastLinePty = false;
    session.ptyTitle = null;
    session.ansiParser.clearPending();
    if (session.ansiBuffer.isAlternateScreen) {
      session.ansiBuffer.exitAlternateScreen();
    }
    session.ansiBuffer.resetTuiModes();
    session.lastExitMessage = '[shell exited]';
    _appendSessionLine(session, '[shell exited]', LineType.output);
    notifyListeners();
  }

  Future<bool> startRealPty(
    String sessionId, {
    int? cols,
    int? rows,
  }) async {
    final sessionIndex = _sessions.indexWhere((s) => s.id == sessionId);
    if (sessionIndex == -1) return false;
    final session = _sessions[sessionIndex];
    if (session.isRealPtyActive) return true;
    if (session.isPtyInitializing) return false;

    if (Platform.isAndroid) {
      await RuntimeBinaryPackageService().ensureCoreCliInstalled();
      await RuntimeBinaryPackageService().ensureOpenSshInstalled();
      await RuntimeBinaryPackageService().ensureEditorMuxInstalled();
    }

    final effectiveCols =
        (cols ?? session.lastResizeCols ?? _lastViewportCols ?? 80).clamp(
          20,
          400,
        );
    final effectiveRows =
        (rows ?? session.lastResizeRows ?? _lastViewportRows ?? 24).clamp(
          8,
          200,
        );
    session.lastResizeCols = effectiveCols;
    session.lastResizeRows = effectiveRows;
    session.ansiBuffer.resize(effectiveCols, effectiveRows);

    session.isPtyInitializing = true;
    notifyListeners();

    final channel = const MethodChannel('com.termode/native_shell');
    try {
      final bool? started = await channel.invokeMethod('realPtyStart', {
        'sessionId': sessionId,
        'cols': effectiveCols,
        'rows': effectiveRows,
        'workingDirectory': await _safeInitialWorkingDirectory(session),
      });
      if (started == true) {
        session.lastKnownWorkingDirectory = await _safeInitialWorkingDirectory(
          session,
        );
        setRealPtyActive(sessionId, true);
        setPtyInteractionActive(sessionId, true);
        return true;
      }
    } catch (e) {
      debugPrint('Error starting real PTY: $e');
    } finally {
      session.isPtyInitializing = false;
      notifyListeners();
    }
    return false;
  }

  Future<bool> resizeRealPty(String sessionId, int cols, int rows) async {
    final sessionIndex = _sessions.indexWhere((s) => s.id == sessionId);
    if (sessionIndex == -1) return false;
    final session = _sessions[sessionIndex];
    final clampedCols = cols.clamp(20, 400);
    final clampedRows = rows.clamp(8, 200);
    if (session.lastResizeCols == clampedCols &&
        session.lastResizeRows == clampedRows) {
      return true;
    }
    session.lastResizeCols = clampedCols;
    session.lastResizeRows = clampedRows;
    session.ansiBuffer.resize(clampedCols, clampedRows);

    if (!session.isRealPtyActive) {
      notifyListeners();
      return false;
    }

    final channel = const MethodChannel('com.termode/native_shell');
    try {
      final bool? resized = await channel.invokeMethod('realPtyResize', {
        'sessionId': sessionId,
        'cols': clampedCols,
        'rows': clampedRows,
      });
      if (resized == true) {
        session.lastResizeAt = DateTime.now();
        session.lastResizeNotified = true;
      }
      notifyListeners();
      return resized == true;
    } catch (e) {
      debugPrint('Error resizing real PTY: $e');
      notifyListeners();
      return false;
    }
  }

  Future<void> notifyViewportSize(int cols, int rows) async {
    _lastViewportCols = cols.clamp(20, 400);
    _lastViewportRows = rows.clamp(8, 200);
    if (_sessions.isEmpty) return;
    await resizeRealPty(activeSession.id, _lastViewportCols!, _lastViewportRows!);
  }

  void appendErrorToSession(String sessionId, String error) {
    final sessionIndex = _sessions.indexWhere((s) => s.id == sessionId);
    if (sessionIndex != -1) {
      _appendSessionLine(_sessions[sessionIndex], error, LineType.error);
      notifyListeners();
    }
  }

  Future<void> _autoStartShellForActiveSession() async {
    final settings = SettingsService();
    if (settings.startInRealShell) {
      final session = activeSession;
      if (!session.hasAttemptedAutoStart) {
        session.hasAttemptedAutoStart = true;
        if (!session.isRealPtyActive && !session.isPtyInitializing) {
          final success = await startRealPty(session.id);
          if (!success) {
            appendErrorToSession(
              session.id,
              'Error: Failed to start real PTY shell. Falling back to NORMAL mode.',
            );
            session.isRealPtyActive = false;
            session.isPtyInteractionActive = false;
            notifyListeners();
          }
        }
      }
    }
  }

  void _appendHostInterceptionOutput(
    TerminalSession session,
    String text, {
    bool isError = false,
  }) {
    if (SettingsService().enableAnsiRenderer) {
      try {
        if (isError) {
          session.ansiParser.write('\u001B[31m$text\u001B[0m');
        } else {
          session.ansiParser.write(text);
        }
      } catch (e) {
        debugPrint('ANSI parsing error: $e');
      }
    }

    final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final parts = normalized.split('\n');
    if (parts.isNotEmpty && parts.last.isEmpty && normalized.endsWith('\n')) {
      parts.removeLast();
    }

    for (final part in parts) {
      session.lines.add(
        TerminalLine(
          text: part,
          type: isError ? LineType.error : LineType.output,
        ),
      );
    }
    session.isLastLinePty = false;
    _touchSession(session);
    _trimSessionScrollback(session);
    notifyListeners();
  }
}
