import 'package:flutter/material.dart';

import '../models/terminal_pane.dart';
import '../services/terminal_search_controller.dart';
import '../services/terminal_session_service.dart';
import 'terminal_view.dart';

/// Recursively renders a [TerminalPaneNode] split-pane tree for a terminal tab.
class TerminalPaneTree extends StatelessWidget {
  final TerminalPaneNode node;
  final TerminalSessionService sessionService;
  final bool isSplit;
  final ScrollController Function(String sessionId) scrollControllerFor;
  final TextEditingController textController;
  final FocusNode focusNode;
  final TerminalSearchController? searchController;
  final ValueChanged<String> onSubmit;
  final Color accentColor;
  final Color backgroundColor;
  final String fontFamily;
  final double fontSize;
  final ValueChanged<String>? onPaneFocused;
  final ValueChanged<String>? onPaneClosed;

  const TerminalPaneTree({
    super.key,
    required this.node,
    required this.sessionService,
    required this.isSplit,
    required this.scrollControllerFor,
    required this.textController,
    required this.focusNode,
    required this.onSubmit,
    required this.accentColor,
    required this.backgroundColor,
    this.searchController,
    this.fontFamily = 'monospace',
    this.fontSize = 11.0,
    this.onPaneFocused,
    this.onPaneClosed,
  });

  @override
  Widget build(BuildContext context) {
    final current = node;
    if (current is TerminalPaneLeaf) {
      return _buildLeaf(context, current);
    }
    if (current is TerminalPaneSplit) {
      return _buildSplit(context, current);
    }
    return const SizedBox.shrink();
  }

  Widget _buildSplit(BuildContext context, TerminalPaneSplit split) {
    const double dividerThickness = 6.0;
    return LayoutBuilder(
      builder: (context, constraints) {
        final isHorizontal = split.axis == Axis.horizontal;
        final totalSpan = isHorizontal
            ? constraints.maxWidth
            : constraints.maxHeight;
        final usableSpan = (totalSpan - dividerThickness).clamp(1.0, 100000.0);
        final firstFlex = (split.ratio * 1000).round().clamp(150, 850);
        final secondFlex = 1000 - firstFlex;

        final divider = MouseRegion(
          cursor: isHorizontal
              ? SystemMouseCursors.resizeColumn
              : SystemMouseCursors.resizeRow,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragUpdate: isHorizontal
                ? (details) {
                    final nextRatio = split.ratio + (details.delta.dx / usableSpan);
                    sessionService.updateSplitRatio(split, nextRatio);
                  }
                : null,
            onVerticalDragUpdate: !isHorizontal
                ? (details) {
                    final nextRatio = split.ratio + (details.delta.dy / usableSpan);
                    sessionService.updateSplitRatio(split, nextRatio);
                  }
                : null,
            child: Container(
              width: isHorizontal ? dividerThickness : double.infinity,
              height: isHorizontal ? double.infinity : dividerThickness,
              color: const Color(0xFF18181B),
              alignment: Alignment.center,
              child: Container(
                width: isHorizontal ? 2 : 28,
                height: isHorizontal ? 28 : 2,
                decoration: BoxDecoration(
                  color: const Color(0xFF3F3F46),
                  borderRadius: BorderRadius.circular(1),
                ),
              ),
            ),
          ),
        );

        final firstChild = Expanded(
          flex: firstFlex,
          child: TerminalPaneTree(
            node: split.first,
            sessionService: sessionService,
            isSplit: isSplit,
            scrollControllerFor: scrollControllerFor,
            textController: textController,
            focusNode: focusNode,
            searchController: searchController,
            onSubmit: onSubmit,
            accentColor: accentColor,
            backgroundColor: backgroundColor,
            fontFamily: fontFamily,
            fontSize: fontSize,
            onPaneFocused: onPaneFocused,
            onPaneClosed: onPaneClosed,
          ),
        );

        final secondChild = Expanded(
          flex: secondFlex,
          child: TerminalPaneTree(
            node: split.second,
            sessionService: sessionService,
            isSplit: isSplit,
            scrollControllerFor: scrollControllerFor,
            textController: textController,
            focusNode: focusNode,
            searchController: searchController,
            onSubmit: onSubmit,
            accentColor: accentColor,
            backgroundColor: backgroundColor,
            fontFamily: fontFamily,
            fontSize: fontSize,
            onPaneFocused: onPaneFocused,
            onPaneClosed: onPaneClosed,
          ),
        );

        return isHorizontal
            ? Row(children: [firstChild, divider, secondChild])
            : Column(children: [firstChild, divider, secondChild]);
      },
    );
  }

  Widget _buildLeaf(BuildContext context, TerminalPaneLeaf leaf) {
    final session = sessionService.getSession(leaf.sessionId) ??
        sessionService.activeSession;
    final isFocused = session.id == sessionService.activeSession.id;
    final scrollController = scrollControllerFor(session.id);

    void handleFocus() {
      if (!isFocused) {
        sessionService.focusPane(session.id);
        onPaneFocused?.call(session.id);
      }
      focusNode.requestFocus();
    }

    final terminalView = TerminalView(
      key: ValueKey('pane_${session.id}'),
      session: session,
      isFocused: isFocused,
      onFocusRequested: handleFocus,
      lines: session.lines,
      scrollController: scrollController,
      showInput: isFocused && !session.isExecutingNativeCommand,
      textController: textController,
      focusNode: focusNode,
      prompt: session.isPtyInteractionActive
          ? ''
          : 'user@termode:${session.vfs.getPromptPath()}\$ ',
      searchController: isFocused ? searchController : null,
      onSubmit: onSubmit,
    );

    if (!isSplit) {
      return terminalView;
    }

    final subtitle = session.ptyTitle ?? session.cwdBasename;
    final buf = session.ansiBuffer;

    return Container(
      decoration: BoxDecoration(
        color: backgroundColor,
        border: Border.all(
          color: isFocused ? accentColor : const Color(0xFF27272A),
          width: isFocused ? 1.5 : 1.0,
        ),
      ),
      child: Column(
        children: [
          GestureDetector(
            onTap: handleFocus,
            child: Container(
              height: 24,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                color: isFocused
                    ? const Color(0xFF18181B)
                    : const Color(0xFF111113),
                border: const Border(
                  bottom: BorderSide(color: Color(0xFF27272A)),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: isFocused ? accentColor : const Color(0xFF52525B),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      subtitle != null
                          ? '${session.name} · $subtitle'
                          : session.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: isFocused ? Colors.white : Colors.white54,
                        fontFamily: fontFamily,
                        fontSize: fontSize,
                        fontWeight: isFocused
                            ? FontWeight.bold
                            : FontWeight.normal,
                      ),
                    ),
                  ),
                  if (buf.isAlternateScreen)
                    _buildPaneTag('ALT', const Color(0xFF5AF78E)),
                  if (buf.isMouseReportingEnabled)
                    _buildPaneTag('MOUSE', const Color(0xFF38BDF8)),
                  if (buf.bracketedPasteMode)
                    _buildPaneTag('PASTE', const Color(0xFFFBBF24)),
                  const SizedBox(width: 4),
                  GestureDetector(
                    onTap: () {
                      if (onPaneClosed != null) {
                        onPaneClosed!(session.id);
                      } else {
                        sessionService.closePane(session.id);
                      }
                    },
                    child: const Padding(
                      padding: EdgeInsets.all(2),
                      child: Icon(
                        Icons.close,
                        size: 13,
                        color: Colors.white54,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Expanded(child: terminalView),
        ],
      ),
    );
  }

  Widget _buildPaneTag(String label, Color color) {
    return Container(
      margin: const EdgeInsets.only(left: 4),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(3),
        border: Border.all(color: color.withValues(alpha: 0.45), width: 0.8),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontFamily: fontFamily,
          fontSize: 8,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}
