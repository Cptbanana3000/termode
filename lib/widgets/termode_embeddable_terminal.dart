import 'package:flutter/material.dart';

import '../models/terminal_line.dart';
import '../models/terminal_session.dart';
import '../services/pty_input_helper.dart';
import '../services/settings_service.dart';
import '../services/terminal_search_controller.dart';
import '../services/terminal_session_service.dart';
import 'extra_keyboard_row.dart';
import 'terminal_search_bar.dart';
import 'terminal_view.dart';

/// Styling configuration for [TermodeEmbeddableTerminal].
class TerminalThemeData {
  final Color? backgroundColor;
  final Color? textColor;
  final Color? primaryColor;
  final Color? cursorColor;
  final String fontFamily;
  final double fontSize;
  final EdgeInsetsGeometry padding;

  const TerminalThemeData({
    this.backgroundColor,
    this.textColor,
    this.primaryColor,
    this.cursorColor,
    this.fontFamily = 'monospace',
    this.fontSize = 13.0,
    this.padding = const EdgeInsets.all(8.0),
  });
}

/// External programmatic controller for [TermodeEmbeddableTerminal].
///
/// Allows external host applications (such as Calypso IDE) to send commands,
/// send raw keyboard input, manage working directories, and inspect session state.
class TermodeTerminalController extends ChangeNotifier {
  final TerminalSessionService _sessionService = TerminalSessionService();
  _TermodeEmbeddableTerminalState? _state;

  void _attach(_TermodeEmbeddableTerminalState state) {
    _state = state;
  }

  void _detach() {
    _state = null;
  }

  /// Requests keyboard focus on the embedded terminal.
  void requestFocus() {
    _state?._focusNode.requestFocus();
  }

  /// Active terminal session.
  TerminalSession get activeSession => _sessionService.activeSession;

  /// Active list of terminal output lines.
  List<TerminalLine> get lines => _sessionService.lines;

  /// Whether the real PTY interactive shell is currently active.
  bool get isPtyActive => activeSession.isPtyInteractionActive;

  /// Active session's current working directory, if known.
  String? get workingDirectory => activeSession.activeWorkingDirectory;

  /// Active session's OSC 0/2 window title, if set by the running program.
  String? get ptyTitle => activeSession.ptyTitle;

  /// Whether manual raw-keystroke mode is enabled on the active session.
  bool get isRawMode => activeSession.isRawInputMode;

  /// Whether the active session is currently rendering an alternate-screen TUI buffer.
  bool get isAlternateScreen => activeSession.ansiBuffer.isAlternateScreen;

  /// All terminal sessions managed by the underlying session service.
  List<TerminalSession> get sessions => _sessionService.sessions;

  /// Index of the currently active terminal session.
  int get activeSessionIndex => _sessionService.activeSessionIndex;

  void _notifyFromWidget() {
    notifyListeners();
  }

  /// Programmatically submits and executes a command string.
  Future<void> execute(String command) async {
    await _sessionService.executeCommand(command);
    if (_state?.widget.onCommandExecuted != null) {
      final active = _sessionService.activeSession;
      final lastLine = active.lines.isNotEmpty ? active.lines.last.text : '';
      _state!.widget.onCommandExecuted!(command, lastLine);
    }
    notifyListeners();
  }

  /// Programmatically sends raw input or escape sequences to the terminal.
  Future<void> sendRawInput(String text) async {
    if (activeSession.isPtyInteractionActive) {
      await _sessionService.sendRawRealPtyInput(text);
    } else {
      await _sessionService.executeCommand(text);
    }
    notifyListeners();
  }

  /// Sends a SIGINT (Ctrl+C) to the running PTY process.
  void sendCtrlC() {
    _sessionService.sendRealPtyCtrlC();
    notifyListeners();
  }

  /// Sends an EOF (Ctrl+D) to the running PTY process.
  void sendCtrlD() {
    _sessionService.sendRealPtyCtrlD();
    notifyListeners();
  }

  /// Clears the active session transcript history.
  void clear() {
    _sessionService.clearActiveTranscript();
    notifyListeners();
  }

  /// Updates the preferred working directory for the active session.
  void setWorkingDirectory(String path) {
    _sessionService.updateActiveWorkingDirectory(path);
    notifyListeners();
  }

  /// Navigates the active session to [path], sending `cd` to the live PTY if active.
  Future<void> navigateToDirectory(String path) async {
    if (activeSession.isRealPtyActive || activeSession.isPtyInteractionActive) {
      await _sessionService.sendCdToRealPty(path);
    } else {
      _sessionService.updateActiveWorkingDirectory(path);
    }
    notifyListeners();
  }

  /// Queries the live PTY process working directory and syncs session state.
  Future<String?> syncWorkingDirectory() async {
    final cwd = await _sessionService.syncPtyCwd(activeSession);
    notifyListeners();
    return cwd;
  }

  /// Toggles raw-keystroke input mode on the active session.
  void toggleRawMode() {
    _sessionService.toggleActiveRawInputMode();
    notifyListeners();
  }

  /// Creates a new terminal session and optionally switches to it.
  TerminalSession createSession({
    String? name,
    String? workingDirectory,
    bool activate = true,
  }) {
    final session = _sessionService.createSession(
      name: name,
      workingDirectory: workingDirectory,
    );
    if (activate) {
      _sessionService.setActiveSession(_sessionService.sessions.length - 1);
    }
    notifyListeners();
    return session;
  }

  /// Closes the terminal session at [index].
  void closeSession(int index) {
    _sessionService.removeSession(index);
    notifyListeners();
  }

  /// Whether the embedded scrollback search bar is currently open.
  bool get isSearchOpen => _state?._searchController.isOpen ?? false;

  /// Opens the embedded scrollback search bar.
  void openSearch() {
    _state?._searchController.open();
    notifyListeners();
  }

  /// Closes the embedded scrollback search bar.
  void closeSearch() {
    _state?._searchController.close();
    notifyListeners();
  }

  /// Toggles the embedded scrollback search bar.
  void toggleSearch() {
    _state?._searchController.toggle();
    notifyListeners();
  }

  /// Switches the active session by index.
  void setActiveSession(int index) {
    _sessionService.setActiveSession(index);
    notifyListeners();
  }
}

/// An embeddable terminal component designed to be dropped directly into
/// external IDEs (such as Calypso IDE) or multi-panel Flutter layouts.
///
/// Features:
/// - In-process execution: Zero intents, zero SSH keys, zero background daemons.
/// - Full programmatic control via [TermodeTerminalController].
/// - Configurable tabs: Host IDE can manage tabs externally or enable built-in tabs.
/// - Soft accessory keyboard row for mobile terminal navigation (ESC, CTRL, TAB, arrow keys).
/// - Dynamic working directory: binds directly to any project folder on disk.
/// - Customizable styling via [TerminalThemeData].
class TermodeEmbeddableTerminal extends StatefulWidget {
  final String? initialWorkingDirectory;
  final bool showTabs;
  final bool showExtraKeyboardRow;
  final void Function(String command, String output)? onCommandExecuted;
  final ValueChanged<String>? onWorkingDirectoryChanged;
  final ValueChanged<String>? onTitleChanged;
  final Color? backgroundColor;
  final TerminalThemeData? theme;
  final TermodeTerminalController? controller;

  const TermodeEmbeddableTerminal({
    super.key,
    this.initialWorkingDirectory,
    this.showTabs = false,
    this.showExtraKeyboardRow = true,
    this.onCommandExecuted,
    this.onWorkingDirectoryChanged,
    this.onTitleChanged,
    this.backgroundColor,
    this.theme,
    this.controller,
  });

  @override
  State<TermodeEmbeddableTerminal> createState() =>
      _TermodeEmbeddableTerminalState();
}

class _TermodeEmbeddableTerminalState extends State<TermodeEmbeddableTerminal> {
  final TerminalSessionService _sessionService = TerminalSessionService();
  final PtyInputHelper _ptyInputHelper = PtyInputHelper();
  final TerminalSearchController _searchController = TerminalSearchController();
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _textController = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  bool _isCtrlActive = false;
  bool _isAltActive = false;
  String? _lastReportedCwd;
  String? _lastReportedTitle;

  @override
  void initState() {
    super.initState();
    widget.controller?._attach(this);
    if (widget.initialWorkingDirectory != null) {
      _sessionService.activeSession.preferredWorkingDirectory =
          widget.initialWorkingDirectory;
      _sessionService.activeSession.lastKnownWorkingDirectory =
          widget.initialWorkingDirectory;
    }
    _lastReportedCwd = _sessionService.activeSession.activeWorkingDirectory;
    _lastReportedTitle = _sessionService.activeSession.ptyTitle;
    _sessionService.addListener(_onSessionChanged);
    _textController.addListener(_onTextChanged);
    _setupFocusNodeKeyListener();
  }

  void _onSessionChanged() {
    if (_sessionService.sessions.isNotEmpty) {
      final session = _sessionService.activeSession;
      _ptyInputHelper.syncControllerForMode(
        _textController,
        isRawActive: session.effectiveRawInput,
      );
      final currentCwd = session.activeWorkingDirectory;
      if (currentCwd != null &&
          currentCwd.isNotEmpty &&
          currentCwd != _lastReportedCwd) {
        _lastReportedCwd = currentCwd;
        widget.onWorkingDirectoryChanged?.call(currentCwd);
      }
      final currentTitle = session.ptyTitle;
      if (currentTitle != _lastReportedTitle) {
        _lastReportedTitle = currentTitle;
        if (currentTitle != null) {
          widget.onTitleChanged?.call(currentTitle);
        }
      }
      widget.controller?._notifyFromWidget();
    }
    _scrollToBottom();
  }

  @override
  void didUpdateWidget(TermodeEmbeddableTerminal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._detach();
      widget.controller?._attach(this);
    }
    if (widget.initialWorkingDirectory != null &&
        widget.initialWorkingDirectory != oldWidget.initialWorkingDirectory) {
      _sessionService.activeSession.preferredWorkingDirectory =
          widget.initialWorkingDirectory;
      _sessionService.activeSession.lastKnownWorkingDirectory =
          widget.initialWorkingDirectory;
    }
  }

  @override
  void dispose() {
    widget.controller?._detach();
    _sessionService.removeListener(_onSessionChanged);
    _textController.removeListener(_onTextChanged);
    _searchController.dispose();
    _scrollController.dispose();
    _textController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _clearLatchedModifiers() {
    if (_isCtrlActive || _isAltActive) {
      setState(() {
        _isCtrlActive = false;
        _isAltActive = false;
      });
    }
  }

  void _onTextChanged() {
    _ptyInputHelper.handleTextChanged(
      controller: _textController,
      sessionService: _sessionService,
      isCtrlActive: _isCtrlActive,
      isAltActive: _isAltActive,
      clearModifiers: _clearLatchedModifiers,
    );
  }

  void _setupFocusNodeKeyListener() {
    _focusNode.onKeyEvent = (FocusNode node, KeyEvent event) {
      return _ptyInputHelper.handleKeyEvent(
        event: event,
        sessionService: _sessionService,
        isCtrlActive: _isCtrlActive,
        isAltActive: _isAltActive,
        clearModifiers: _clearLatchedModifiers,
      );
    };
  }

  void _scrollToBottom() {
    if (_searchController.isOpen) return;
    if (_sessionService.activeSession.ansiBuffer.isAlternateScreen) return;
    if (_scrollController.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scrollController.hasClients) {
          _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
        }
      });
    }
  }

  Future<void> _handleCommandSubmit(String text) async {
    final active = _sessionService.activeSession;
    _ptyInputHelper.handleSubmit(
      value: text,
      controller: _textController,
      focusNode: _focusNode,
      sessionService: _sessionService,
      onLineSubmit: (line) {
        _sessionService.executeCommand(line);
      },
    );
    if (widget.onCommandExecuted != null) {
      final lastLine = active.lines.isNotEmpty ? active.lines.last.text : '';
      widget.onCommandExecuted!(text, lastLine);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([_sessionService, _searchController]),
      builder: (context, _) {
        final session = _sessionService.activeSession;
        final settings = SettingsService();
        final effectiveBg = widget.theme?.backgroundColor ??
            widget.backgroundColor ??
            settings.backgroundColor;

        return Container(
          color: effectiveBg,
          padding: widget.theme?.padding ?? EdgeInsets.zero,
          child: Column(
            children: [
              if (widget.showTabs) _buildTabBar(settings),
              if (_searchController.isOpen)
                TerminalSearchBar(
                  controller: _searchController,
                  onClose: () => _focusNode.requestFocus(),
                ),
              Expanded(
                child: Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: (event) =>
                      _ptyInputHelper.recordPointerDown(event.position),
                  onPointerMove: (event) =>
                      _ptyInputHelper.updatePointerMove(event.position),
                  onPointerUp: (event) => _ptyInputHelper.handlePointerUp(
                    event.position,
                    _focusNode,
                  ),
                  child: TerminalView(
                    lines: session.lines,
                    scrollController: _scrollController,
                    showInput: !session.isExecutingNativeCommand,
                    textController: _textController,
                    focusNode: _focusNode,
                    prompt: _sessionService.currentPrompt,
                    searchController: _searchController,
                    onSubmit: _handleCommandSubmit,
                  ),
                ),
              ),
              if (widget.showExtraKeyboardRow)
                ExtraKeyboardRow(
                  controller: _textController,
                  focusNode: _focusNode,
                  history: _sessionService.commandHistory,
                  onHistoryUp: () {
                    _ptyInputHelper.navigateHistory(
                      _textController,
                      _sessionService,
                      up: true,
                    );
                  },
                  onHistoryDown: () {
                    _ptyInputHelper.navigateHistory(
                      _textController,
                      _sessionService,
                      up: false,
                    );
                  },
                  onTabComplete: () {
                    _ptyInputHelper.applyTabCompletion(
                      _textController,
                      _sessionService,
                    );
                  },
                  onPageUp: () {
                    _ptyInputHelper.scrollByPage(_scrollController, up: true);
                  },
                  onPageDown: () {
                    _ptyInputHelper.scrollByPage(_scrollController, up: false);
                  },
                  isPtyInteractionActive: session.isPtyInteractionActive,
                  isCtrlActive: _isCtrlActive,
                  onCtrlToggle: () {
                    setState(() {
                      _isCtrlActive = !_isCtrlActive;
                      if (_isCtrlActive) _isAltActive = false;
                    });
                  },
                  isAltActive: _isAltActive,
                  onAltToggle: () {
                    setState(() {
                      _isAltActive = !_isAltActive;
                      if (_isAltActive) _isCtrlActive = false;
                    });
                  },
                  isRawModeActive: session.isRawInputMode,
                  isAlternateScreen: session.ansiBuffer.isAlternateScreen,
                  onRawToggle: () {
                    _sessionService.toggleActiveRawInputMode();
                  },
                  onSendRawPtyInput: (val) {
                    _sessionService.sendRawRealPtyInput(val);
                  },
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildTabBar(SettingsService settings) {
    final activeColor = widget.theme?.primaryColor ?? settings.primaryColor;
    final textColor = widget.theme?.textColor ?? settings.textColor;
    final fontSize = widget.theme?.fontSize != null
        ? (widget.theme!.fontSize - 1)
        : 12.0;

    return Container(
      height: 36,
      color: widget.theme?.backgroundColor ?? settings.backgroundColor,
      child: Row(
        children: [
          Expanded(
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              itemCount: _sessionService.sessions.length,
              itemBuilder: (context, index) {
                final s = _sessionService.sessions[index];
                final isActive = index == _sessionService.activeSessionIndex;
                final subtitle = s.ptyTitle ?? s.cwdBasename;
                return InkWell(
                  onTap: () => _sessionService.setActiveSession(index),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: isActive ? activeColor : Colors.transparent,
                          width: 2,
                        ),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 160),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  s.name,
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: isActive ? textColor : Colors.grey,
                                    fontSize: fontSize,
                                    fontFamily: widget.theme?.fontFamily,
                                  ),
                                ),
                              ),
                              if (subtitle != null) ...[
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    '· $subtitle',
                                    maxLines: 1,
                                    softWrap: false,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: isActive
                                          ? textColor.withValues(alpha: 0.65)
                                          : Colors.grey.withValues(alpha: 0.65),
                                      fontSize: fontSize - 1,
                                      fontFamily: widget.theme?.fontFamily,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (_sessionService.sessions.length > 1) ...[
                          const SizedBox(width: 6),
                          GestureDetector(
                            onTap: () => _sessionService.removeSession(index),
                            child: Icon(
                              Icons.close,
                              size: 12,
                              color: isActive ? textColor : Colors.grey,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          IconButton(
            icon: Icon(Icons.add, size: 16, color: textColor),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            tooltip: 'New Tab',
            onPressed: () => _sessionService.addSession(),
          ),
        ],
      ),
    );
  }
}
