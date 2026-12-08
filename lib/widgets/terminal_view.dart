import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/terminal_emulator_buffer.dart';
import '../models/terminal_line.dart';
import '../models/terminal_session.dart';
import '../services/settings_service.dart';

import '../models/terminal_cell.dart';
import '../services/pty_input_helper.dart';
import '../services/terminal_search_controller.dart';
import '../services/terminal_session_service.dart';
import 'blinking_cursor.dart';

class TerminalView extends StatefulWidget {
  final List<TerminalLine> lines;
  final ScrollController scrollController;
  final bool showInput;
  final TextEditingController textController;
  final FocusNode focusNode;
  final String prompt;
  final ValueChanged<String> onSubmit;
  final TerminalSearchController? searchController;
  final TerminalSession? session;
  final bool isFocused;
  final VoidCallback? onFocusRequested;

  const TerminalView({
    super.key,
    required this.lines,
    required this.scrollController,
    required this.showInput,
    required this.textController,
    required this.focusNode,
    required this.prompt,
    required this.onSubmit,
    this.searchController,
    this.session,
    this.isFocused = true,
    this.onFocusRequested,
  });

  @override
  State<TerminalView> createState() => _TerminalViewState();
}

class _TerminalViewState extends State<TerminalView> {
  final GlobalKey _ptyInputKey = GlobalKey();
  final GlobalKey _activeMatchKey = GlobalKey();
  bool _wasAltScreen = false;
  bool _showJumpToBottom = false;
  TerminalSearchMatch? _lastScrolledMatch;
  double _lastCharWidth = 8.4;
  double _lastRowHeight = 20.0;
  int _lastCols = 80;
  int _lastRows = 24;
  int? _activeMouseButton;
  int? _lastMouseCol;
  int? _lastMouseRow;
  double _touchScrollAccum = 0.0;

  @override
  void initState() {
    super.initState();
    widget.scrollController.addListener(_onScrollChanged);
    widget.searchController?.addListener(_onSearchChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onScrollChanged());
  }

  @override
  void didUpdateWidget(TerminalView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrollController != widget.scrollController) {
      oldWidget.scrollController.removeListener(_onScrollChanged);
      widget.scrollController.addListener(_onScrollChanged);
      WidgetsBinding.instance.addPostFrameCallback((_) => _onScrollChanged());
    }
    if (oldWidget.searchController != widget.searchController) {
      oldWidget.searchController?.removeListener(_onSearchChanged);
      widget.searchController?.addListener(_onSearchChanged);
      _lastScrolledMatch = null;
    }
  }

  @override
  void dispose() {
    widget.scrollController.removeListener(_onScrollChanged);
    widget.searchController?.removeListener(_onSearchChanged);
    super.dispose();
  }

  void _onScrollChanged() {
    if (!widget.scrollController.hasClients) return;
    final pos = widget.scrollController.position;
    final shouldShow = pos.maxScrollExtent - pos.pixels > 80.0;
    if (shouldShow != _showJumpToBottom && mounted) {
      setState(() {
        _showJumpToBottom = shouldShow;
      });
    }
  }

  void _onSearchChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _jumpToBottom() {
    if (!widget.scrollController.hasClients) return;
    widget.scrollController.animateTo(
      widget.scrollController.position.maxScrollExtent,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
    );
  }

  void _scrollToMatchIfNeeded(
    TerminalSearchMatch? activeMatch,
    int rowCount,
  ) {
    if (activeMatch == null || activeMatch == _lastScrolledMatch) return;
    _lastScrolledMatch = activeMatch;
    if (_activeMatchKey.currentContext != null) {
      Scrollable.ensureVisible(
        _activeMatchKey.currentContext!,
        alignment: 0.4,
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
      );
      return;
    }
    if (widget.scrollController.hasClients && rowCount > 1) {
      final fraction = (activeMatch.rowIndex / (rowCount - 1)).clamp(0.0, 1.0);
      widget.scrollController.jumpTo(
        fraction * widget.scrollController.position.maxScrollExtent,
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _activeMatchKey.currentContext != null) {
          Scrollable.ensureVisible(
            _activeMatchKey.currentContext!,
            alignment: 0.4,
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOut,
          );
        }
      });
    }
  }

  List<InlineSpan> _applySearchHighlights(
    String text,
    TextStyle style,
    List<TerminalSearchMatch> rowMatches,
    TerminalSearchMatch? activeMatch,
    SettingsService settings, {
    int baseOffset = 0,
  }) {
    if (rowMatches.isEmpty || text.isEmpty) {
      return [TextSpan(text: text, style: style)];
    }

    final int spanEnd = baseOffset + text.length;
    final List<InlineSpan> result = [];
    int cursor = baseOffset;

    for (final match in rowMatches) {
      if (match.endCol <= cursor) continue;
      if (match.startCol >= spanEnd) break;

      final int mStart = match.startCol > cursor ? match.startCol : cursor;
      final int mEnd = match.endCol < spanEnd ? match.endCol : spanEnd;

      if (mStart > cursor) {
        result.add(
          TextSpan(
            text: text.substring(cursor - baseOffset, mStart - baseOffset),
            style: style,
          ),
        );
      }

      final isActive = match == activeMatch;
      result.add(
        TextSpan(
          text: text.substring(mStart - baseOffset, mEnd - baseOffset),
          style: style.copyWith(
            backgroundColor:
                isActive ? settings.primaryColor : const Color(0x55FFB000),
            color: isActive ? settings.backgroundColor : style.color,
            fontWeight: isActive ? FontWeight.bold : style.fontWeight,
          ),
        ),
      );
      cursor = mEnd;
    }

    if (cursor < spanEnd) {
      result.add(
        TextSpan(
          text: text.substring(cursor - baseOffset),
          style: style,
        ),
      );
    }
    return result;
  }

  TerminalSession? _resolveSession(TerminalSessionService sessionService) {
    if (widget.session != null) return widget.session;
    return sessionService.sessions.isNotEmpty
        ? sessionService.activeSession
        : null;
  }

  (int col, int row) _cellFromLocalPosition(Offset localPosition) {
    final col = ((localPosition.dx - 6.0) / _lastCharWidth)
        .floor()
        .clamp(0, _lastCols - 1);
    final row = ((localPosition.dy - 4.0) / _lastRowHeight)
        .floor()
        .clamp(0, _lastRows - 1);
    return (col, row);
  }

  int _mouseButtonCode(int buttons) {
    if ((buttons & kSecondaryMouseButton) != 0) return 2;
    if ((buttons & kMiddleMouseButton) != 0) return 1;
    return 0;
  }

  void _sendMouseSequence(
    TerminalSession session,
    TerminalSessionService sessionService,
    String seq,
  ) {
    if (seq.isEmpty) return;
    sessionService.sendRawRealPtyInputForSession(session.id, seq);
  }

  void _handleMousePointerDown(
    PointerDownEvent event,
    TerminalSession? session,
    TerminalSessionService sessionService,
  ) {
    widget.onFocusRequested?.call();
    if (session == null) return;
    final buf = session.ansiBuffer;
    if (!session.isPtyInteractionActive || !buf.isMouseReportingEnabled) {
      return;
    }
    final (col, row) = _cellFromLocalPosition(event.localPosition);
    final btn = _mouseButtonCode(event.buttons);
    _activeMouseButton = btn;
    _lastMouseCol = col;
    _lastMouseRow = row;
    _touchScrollAccum = 0.0;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    final alt = HardwareKeyboard.instance.isAltPressed;
    final ctrl = HardwareKeyboard.instance.isControlPressed;
    _sendMouseSequence(
      session,
      sessionService,
      buf.encodeMouseEvent(
        button: btn,
        col: col,
        row: row,
        pressed: true,
        shift: shift,
        alt: alt,
        ctrl: ctrl,
      ),
    );
  }

  void _handleMousePointerMove(
    PointerMoveEvent event,
    TerminalSession? session,
    TerminalSessionService sessionService,
  ) {
    if (session == null) return;
    final buf = session.ansiBuffer;
    if (!session.isPtyInteractionActive || !buf.isMouseReportingEnabled) {
      return;
    }
    final (col, row) = _cellFromLocalPosition(event.localPosition);
    final mode = buf.mouseTrackingMode;
    if (mode == MouseTrackingMode.buttonEvent ||
        mode == MouseTrackingMode.anyEvent) {
      if (_lastMouseCol == col && _lastMouseRow == row) return;
      _lastMouseCol = col;
      _lastMouseRow = row;
      _sendMouseSequence(
        session,
        sessionService,
        buf.encodeMouseEvent(
          button: _activeMouseButton ?? 0,
          col: col,
          row: row,
          pressed: true,
          motion: true,
          shift: HardwareKeyboard.instance.isShiftPressed,
          alt: HardwareKeyboard.instance.isAltPressed,
          ctrl: HardwareKeyboard.instance.isControlPressed,
        ),
      );
      return;
    }

    if (event.kind == PointerDeviceKind.touch && buf.isAlternateScreen) {
      _touchScrollAccum += event.delta.dy;
      while (_touchScrollAccum.abs() >= _lastRowHeight) {
        final wheelUp = _touchScrollAccum > 0;
        _touchScrollAccum += wheelUp ? -_lastRowHeight : _lastRowHeight;
        _sendMouseSequence(
          session,
          sessionService,
          buf.encodeMouseEvent(
            button: wheelUp ? 64 : 65,
            col: col,
            row: row,
            pressed: true,
          ),
        );
      }
    }
  }

  void _handleMousePointerUp(
    PointerUpEvent event,
    TerminalSession? session,
    TerminalSessionService sessionService,
  ) {
    if (session == null) return;
    final buf = session.ansiBuffer;
    if (!session.isPtyInteractionActive || !buf.isMouseReportingEnabled) {
      _activeMouseButton = null;
      return;
    }
    final btn = _activeMouseButton ?? 0;
    _activeMouseButton = null;
    _lastMouseCol = null;
    _lastMouseRow = null;
    if (buf.mouseTrackingMode == MouseTrackingMode.x10) {
      return;
    }
    final (col, row) = _cellFromLocalPosition(event.localPosition);
    _sendMouseSequence(
      session,
      sessionService,
      buf.encodeMouseEvent(
        button: btn,
        col: col,
        row: row,
        pressed: false,
        shift: HardwareKeyboard.instance.isShiftPressed,
        alt: HardwareKeyboard.instance.isAltPressed,
        ctrl: HardwareKeyboard.instance.isControlPressed,
      ),
    );
  }

  void _handleMousePointerHover(
    PointerHoverEvent event,
    TerminalSession? session,
    TerminalSessionService sessionService,
  ) {
    if (session == null) return;
    final buf = session.ansiBuffer;
    if (!session.isPtyInteractionActive ||
        buf.mouseTrackingMode != MouseTrackingMode.anyEvent) {
      return;
    }
    final (col, row) = _cellFromLocalPosition(event.localPosition);
    if (_lastMouseCol == col && _lastMouseRow == row) return;
    _lastMouseCol = col;
    _lastMouseRow = row;
    _sendMouseSequence(
      session,
      sessionService,
      buf.encodeMouseEvent(
        button: 3,
        col: col,
        row: row,
        pressed: true,
        motion: true,
      ),
    );
  }

  void _handleMousePointerSignal(
    PointerSignalEvent event,
    TerminalSession? session,
    TerminalSessionService sessionService,
  ) {
    if (event is! PointerScrollEvent || session == null) return;
    final buf = session.ansiBuffer;
    if (!session.isPtyInteractionActive || !buf.isMouseReportingEnabled) {
      return;
    }
    final (col, row) = _cellFromLocalPosition(event.localPosition);
    final button = event.scrollDelta.dy < 0 ? 64 : 65;
    _sendMouseSequence(
      session,
      sessionService,
      buf.encodeMouseEvent(
        button: button,
        col: col,
        row: row,
        pressed: true,
        shift: HardwareKeyboard.instance.isShiftPressed,
        alt: HardwareKeyboard.instance.isAltPressed,
        ctrl: HardwareKeyboard.instance.isControlPressed,
      ),
    );
  }

  Widget _buildPtyTextField(
    TextStyle baseStyle,
    TerminalSession? targetSession,
  ) {
    return KeyedSubtree(
      key: _ptyInputKey,
      child: TextField(
        controller: widget.textController,
        focusNode: widget.focusNode,
        showCursor: false,
        autocorrect: false,
        enableSuggestions: false,
        style: baseStyle.copyWith(color: Colors.transparent),
        decoration: const InputDecoration(
          border: InputBorder.none,
          isDense: true,
          contentPadding: EdgeInsets.zero,
        ),
        textInputAction: TextInputAction.send,
        onEditingComplete: () {},
        onSubmitted: (value) {
          final isRawActive = targetSession?.effectiveRawInput ?? false;
          widget.onSubmit(value);
          if (!isRawActive) {
            widget.textController.clear();
          }
          widget.focusNode.requestFocus();
        },
      ),
    );
  }

  Widget _buildAnsiRowText(
    List<TerminalCell> row,
    TextStyle baseStyle,
    SettingsService settings, {
    int? cursorCol,
    List<TerminalSearchMatch> rowMatches = const [],
    TerminalSearchMatch? activeMatch,
  }) {
    if (row.isEmpty) {
      if (cursorCol == 0) {
        return Text.rich(
          TextSpan(
            text: ' ',
            style: baseStyle.copyWith(
              color: settings.backgroundColor,
              backgroundColor: settings.primaryColor,
            ),
          ),
        );
      }
      return Text.rich(
        TextSpan(text: ' ', style: baseStyle),
      );
    }

    final List<InlineSpan> spans = [];
    int start = 0;
    while (start < row.length) {
      final style = row[start].style;
      final isCursorStart = cursorCol != null && start == cursorCol;
      int end = start + 1;
      if (!isCursorStart) {
        while (end < row.length &&
            row[end].style == style &&
            (cursorCol == null || end != cursorCol)) {
          end++;
        }
      }

      final text = row.sublist(start, end).map((c) => c.char).join('');
      Color fg = style.foregroundColor ?? settings.textColor;
      Color? bg = style.backgroundColor;
      if (style.inverse) {
        final swappedFg = bg ?? settings.backgroundColor;
        bg = fg;
        fg = swappedFg;
      }
      if (isCursorStart) {
        fg = settings.backgroundColor;
        bg = settings.primaryColor;
      }
      FontWeight fontWeight = style.bold ? FontWeight.bold : FontWeight.normal;
      final effectiveColor = style.dim && !isCursorStart
          ? fg.withValues(alpha: 0.65)
          : fg;

      final runStyle = baseStyle.copyWith(
        color: effectiveColor,
        backgroundColor: bg,
        fontWeight: fontWeight,
        decoration: style.underline ? TextDecoration.underline : null,
      );

      if (isCursorStart || rowMatches.isEmpty) {
        spans.add(TextSpan(text: text, style: runStyle));
      } else {
        spans.addAll(
          _applySearchHighlights(
            text,
            runStyle,
            rowMatches,
            activeMatch,
            settings,
            baseOffset: start,
          ),
        );
      }

      start = end;
    }

    return Text.rich(
      TextSpan(style: baseStyle, children: spans),
      softWrap: false,
      overflow: TextOverflow.clip,
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = SettingsService();

    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final baseStyle = TextStyle(
          fontFamily: 'monospace',
          fontSize: settings.fontSize,
          height: settings.lineHeight,
          color: settings.textColor,
        );

        final useAnsi = settings.enableAnsiRenderer;
        final sessionService = TerminalSessionService();
        final targetSession = _resolveSession(sessionService);
        final ansiBuffer = targetSession?.ansiBuffer;

        return LayoutBuilder(
          builder: (context, constraints) {
            final availableWidth = constraints.maxWidth - 12;
            final availableHeight = constraints.maxHeight - 12;
            if (availableWidth.isFinite &&
                availableHeight.isFinite &&
                availableWidth > 0 &&
                availableHeight > 0) {
              final textScaler = MediaQuery.textScalerOf(context);
              final painter = TextPainter(
                text: TextSpan(text: 'M', style: baseStyle),
                textDirection: TextDirection.ltr,
                textScaler: textScaler,
              )..layout();
              final charWidth = painter.width > 0
                  ? painter.width
                  : textScaler.scale(settings.fontSize) * 0.6;
              final rowHeight =
                  (painter.height > 0
                      ? painter.height
                      : textScaler.scale(settings.fontSize) *
                            settings.lineHeight) +
                  4.0;
              final cols = ((availableWidth / charWidth).floor() - 1).clamp(
                20,
                400,
              );
              final rows = (availableHeight / rowHeight).floor().clamp(8, 200);
              _lastCharWidth = charWidth;
              _lastRowHeight = rowHeight;
              _lastCols = cols;
              _lastRows = rows;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (widget.session != null) {
                  sessionService.resizeRealPty(widget.session!.id, cols, rows);
                } else {
                  sessionService.notifyViewportSize(cols, rows);
                }
              });
            }

            final isAltScreen =
                useAnsi && ansiBuffer != null && ansiBuffer.isAlternateScreen;
            final isMouseReporting =
                targetSession != null &&
                targetSession.isPtyInteractionActive &&
                ansiBuffer != null &&
                ansiBuffer.isMouseReportingEnabled;
            if (_wasAltScreen && !isAltScreen) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (widget.scrollController.hasClients) {
                  widget.scrollController.jumpTo(
                    widget.scrollController.position.maxScrollExtent,
                  );
                }
              });
            }
            _wasAltScreen = isAltScreen;

            if (useAnsi && ansiBuffer != null && ansiBuffer.isAlternateScreen) {
              final viewportStart = ansiBuffer.viewportStart;
              final visibleRows = ansiBuffer.rows.sublist(viewportStart);
              final cursorRowInViewport = ansiBuffer.cursorY - viewportStart;
              return Listener(
                behavior: HitTestBehavior.translucent,
                onPointerDown: (event) =>
                    _handleMousePointerDown(event, targetSession, sessionService),
                onPointerMove: (event) =>
                    _handleMousePointerMove(event, targetSession, sessionService),
                onPointerUp: (event) =>
                    _handleMousePointerUp(event, targetSession, sessionService),
                onPointerCancel: (_) => _activeMouseButton = null,
                onPointerHover: (event) =>
                    _handleMousePointerHover(event, targetSession, sessionService),
                onPointerSignal: (event) =>
                    _handleMousePointerSignal(event, targetSession, sessionService),
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: () {
                    widget.onFocusRequested?.call();
                    widget.focusNode.requestFocus();
                  },
                  child: Container(
                    color: settings.backgroundColor,
                    padding: const EdgeInsets.fromLTRB(6, 4, 6, 8),
                    child: Stack(
                      children: [
                        ListView.builder(
                          primary: false,
                          physics: isMouseReporting
                              ? const NeverScrollableScrollPhysics()
                              : null,
                          itemCount: visibleRows.length,
                          itemBuilder: (context, index) {
                            final row = visibleRows[index];
                            int lastNonSpace = row.length - 1;
                            while (lastNonSpace >= 0 &&
                                row[lastNonSpace].char == ' ' &&
                                row[lastNonSpace].style.backgroundColor == null &&
                                !row[lastNonSpace].style.inverse) {
                              lastNonSpace--;
                            }
                            final cursorCol =
                                widget.isFocused &&
                                    ansiBuffer.cursorVisible &&
                                    index == cursorRowInViewport
                                ? ansiBuffer.cursorX
                                : null;
                            final maxCell = cursorCol != null
                                ? (cursorCol > lastNonSpace
                                      ? cursorCol
                                      : lastNonSpace)
                                : lastNonSpace;
                            final endIndex = (maxCell + 1).clamp(0, row.length);
                            final visibleCells = endIndex > 0
                                ? row.sublist(0, endIndex)
                                : <TerminalCell>[];
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 2.0),
                              child: _buildAnsiRowText(
                                visibleCells,
                                baseStyle,
                                settings,
                                cursorCol: cursorCol,
                              ),
                            );
                          },
                        ),
                        if (widget.showInput && widget.isFocused)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: _buildPtyTextField(baseStyle, targetSession),
                          ),
                      ],
                    ),
                  ),
                ),
              );
            }

            final rowCount = useAnsi && ansiBuffer != null
                ? ansiBuffer.rows.length
                : widget.lines.length;

            final sc = widget.searchController;
            Map<int, List<TerminalSearchMatch>> matchesByRow = const {};
            TerminalSearchMatch? activeMatch;
            if (sc != null && sc.isOpen) {
              final rowTexts = useAnsi && ansiBuffer != null
                  ? ansiBuffer.rows
                        .map((r) => r.map((c) => c.char).join('').trimRight())
                        .toList()
                  : widget.lines.map((l) => l.text).toList();
              final matchesChanged = sc.updateMatchesFromRows(rowTexts);
              activeMatch = sc.activeMatch;
              if (sc.matches.isNotEmpty) {
                final grouped = <int, List<TerminalSearchMatch>>{};
                for (final m in sc.matches) {
                  grouped.putIfAbsent(m.rowIndex, () => []).add(m);
                }
                matchesByRow = grouped;
              }
              if (matchesChanged ||
                  (activeMatch != null && activeMatch != _lastScrolledMatch)) {
                final target = activeMatch;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (!mounted) return;
                  if (matchesChanged) {
                    sc.refreshNotifications();
                  }
                  _scrollToMatchIfNeeded(target, rowCount);
                });
              }
            }

            return Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (event) =>
                  _handleMousePointerDown(event, targetSession, sessionService),
              onPointerMove: (event) =>
                  _handleMousePointerMove(event, targetSession, sessionService),
              onPointerUp: (event) =>
                  _handleMousePointerUp(event, targetSession, sessionService),
              onPointerCancel: (_) => _activeMouseButton = null,
              onPointerHover: (event) =>
                  _handleMousePointerHover(event, targetSession, sessionService),
              onPointerSignal: (event) =>
                  _handleMousePointerSignal(event, targetSession, sessionService),
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () {
                  widget.onFocusRequested?.call();
                  widget.focusNode.requestFocus();
                },
                child: Container(
                  color: settings.backgroundColor,
                  padding: const EdgeInsets.fromLTRB(6, 4, 6, 8),
                  child: Stack(
                    children: [
                      SelectionArea(
                        child: CustomScrollView(
                          controller: widget.scrollController,
                          slivers: [
                            SliverList(
                              delegate: SliverChildBuilderDelegate(
                                (context, index) {
                                  final rowMatches =
                                      matchesByRow[index] ?? const [];
                                  final isTargetRow =
                                      activeMatch != null &&
                                      activeMatch.rowIndex == index;
                                  final rowKey = isTargetRow
                                      ? _activeMatchKey
                                      : null;

                                  if (useAnsi && ansiBuffer != null) {
                                    final row = ansiBuffer.rows[index];
                                    int lastNonSpace = row.length - 1;
                                    while (lastNonSpace >= 0 &&
                                        row[lastNonSpace].char == ' ') {
                                      lastNonSpace--;
                                    }
                                    final visibleCells = lastNonSpace >= 0
                                        ? row.sublist(0, lastNonSpace + 1)
                                        : <TerminalCell>[];

                                    return Padding(
                                      key: rowKey,
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 2.0,
                                      ),
                                      child: _buildAnsiRowText(
                                        visibleCells,
                                        baseStyle,
                                        settings,
                                        rowMatches: rowMatches,
                                        activeMatch: activeMatch,
                                      ),
                                    );
                                  } else {
                                    final line = widget.lines[index];
                                    return Padding(
                                      key: rowKey,
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 2.0,
                                      ),
                                      child: _buildLineText(
                                        context,
                                        line,
                                        baseStyle,
                                        settings,
                                        rowMatches: rowMatches,
                                        activeMatch: activeMatch,
                                      ),
                                    );
                                  }
                                },
                                childCount: rowCount,
                              ),
                            ),
                            if (widget.showInput && widget.isFocused)
                              SliverToBoxAdapter(
                                child: _buildActivePromptLine(
                                  context,
                                  settings,
                                  baseStyle,
                                  targetSession,
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (_showJumpToBottom)
                        Positioned(
                          right: 10,
                          bottom: 10,
                          child: Material(
                            color: const Color(0xFF1E1E1E),
                            borderRadius: BorderRadius.circular(16),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(16),
                              onTap: _jumpToBottom,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(
                                    color: const Color(0xFF3A3A3A),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.arrow_downward,
                                      size: 14,
                                      color: settings.primaryColor,
                                    ),
                                    const SizedBox(width: 4),
                                    const Text(
                                      'Bottom',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontFamily: 'monospace',
                                        fontSize: 11,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildActivePromptLine(
    BuildContext context,
    SettingsService settings,
    TextStyle baseStyle,
    TerminalSession? targetSession,
  ) {
    final isPty = targetSession?.isPtyInteractionActive ?? false;

    if (isPty) {
      final isRawActive = targetSession?.effectiveRawInput ?? false;
      return ListenableBuilder(
        listenable: Listenable.merge([widget.textController, widget.focusNode]),
        builder: (context, _) {
          final hasFocus = widget.focusNode.hasFocus;
          final rawText = widget.textController.text;
          final displayText = PtyInputHelper.visiblePromptText(
            rawText,
            isRawActive: isRawActive,
          );
          final isEmpty = displayText.isEmpty;
          final selection = widget.textController.selection;

          String leftText = displayText;
          String rightText = '';
          if (!isRawActive &&
              selection.isValid &&
              selection.baseOffset >= 0 &&
              selection.baseOffset <= rawText.length) {
            leftText = rawText.substring(0, selection.baseOffset);
            rightText = rawText.substring(selection.baseOffset);
          }

          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 2.0),
            child: Stack(
              children: [
                IgnorePointer(
                  child: RichText(
                    text: TextSpan(
                      style: baseStyle.copyWith(color: Colors.white),
                      children: [
                        TextSpan(text: leftText),
                        WidgetSpan(
                          alignment: PlaceholderAlignment.bottom,
                          child: BlinkingCursor(
                            color: settings.primaryColor,
                            style: settings.cursorStyle,
                            blink: settings.blinkingCursor && hasFocus,
                            fontSize: settings.fontSize,
                          ),
                        ),
                        TextSpan(text: rightText),
                        if (!hasFocus && isEmpty)
                          TextSpan(
                            text: 'Tap terminal to type',
                            style: baseStyle.copyWith(
                              color: Colors.white30,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                _buildPtyTextField(baseStyle, targetSession),
              ],
            ),
          );
        },
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.prompt,
            style: baseStyle.copyWith(
              color: settings.primaryColor,
              fontWeight: FontWeight.bold,
            ),
          ),
          Expanded(
            child: TextField(
              controller: widget.textController,
              focusNode: widget.focusNode,
              cursorColor: settings.primaryColor,
              style: baseStyle.copyWith(color: Colors.white),
              decoration: const InputDecoration(
                border: InputBorder.none,
                isDense: true,
                contentPadding: EdgeInsets.zero,
              ),
              textInputAction: TextInputAction.send,
              onEditingComplete: () {},
              onSubmitted: (value) {
                widget.onSubmit(value);
                widget.textController.clear();
                widget.focusNode.requestFocus();
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLineText(
    BuildContext context,
    TerminalLine line,
    TextStyle baseStyle,
    SettingsService settings, {
    List<TerminalSearchMatch> rowMatches = const [],
    TerminalSearchMatch? activeMatch,
  }) {
    Color color = settings.textColor;
    if (line.type == LineType.input) {
      color = settings.primaryColor;
    } else if (line.type == LineType.error) {
      color = const Color(0xFFFF5C5C); // Pastelly red for errors
    }

    // High-fidelity coloring for directories on standard outputs (from ls)
    if (line.type == LineType.output) {
      final parts = line.text.split('  ');
      if (parts.length > 1 || line.text.endsWith('/')) {
        final List<InlineSpan> spans = [];
        int offset = 0;
        for (int i = 0; i < parts.length; i++) {
          final part = parts[i];
          final isDirectory = part.endsWith('/');
          final partStyle = baseStyle.copyWith(
            color: isDirectory
                ? const Color(0xFF62A0EA) // Accent blue for folders
                : settings.textColor,
            fontWeight: isDirectory ? FontWeight.bold : FontWeight.normal,
          );

          spans.addAll(
            _applySearchHighlights(
              part,
              partStyle,
              rowMatches,
              activeMatch,
              settings,
              baseOffset: offset,
            ),
          );
          offset += part.length;

          if (i < parts.length - 1) {
            spans.addAll(
              _applySearchHighlights(
                '  ',
                baseStyle,
                rowMatches,
                activeMatch,
                settings,
                baseOffset: offset,
              ),
            );
            offset += 2;
          }
        }
        return Text.rich(
          TextSpan(style: baseStyle, children: spans),
        );
      }
    }

    final lineStyle = baseStyle.copyWith(color: color);
    if (rowMatches.isEmpty) {
      return Text(line.text, style: lineStyle);
    }
    return Text.rich(
      TextSpan(
        style: lineStyle,
        children: _applySearchHighlights(
          line.text,
          lineStyle,
          rowMatches,
          activeMatch,
          settings,
        ),
      ),
    );
  }
}
