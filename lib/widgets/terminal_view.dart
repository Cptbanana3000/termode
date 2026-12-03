import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/terminal_line.dart';
import '../services/settings_service.dart';

import '../models/terminal_cell.dart';
import '../services/pty_input_helper.dart';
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

  const TerminalView({
    super.key,
    required this.lines,
    required this.scrollController,
    required this.showInput,
    required this.textController,
    required this.focusNode,
    required this.prompt,
    required this.onSubmit,
  });

  @override
  State<TerminalView> createState() => _TerminalViewState();
}

class _TerminalViewState extends State<TerminalView> {
  final GlobalKey _ptyInputKey = GlobalKey();
  bool _wasAltScreen = false;

  Widget _buildPtyTextField(TextStyle baseStyle) {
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
          final sessionService = TerminalSessionService();
          final isRawActive = sessionService.sessions.isNotEmpty &&
              sessionService.activeSession.effectiveRawInput;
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
  }) {
    if (row.isEmpty) {
      if (cursorCol == 0) {
        return RichText(
          text: TextSpan(
            text: ' ',
            style: baseStyle.copyWith(
              color: settings.backgroundColor,
              backgroundColor: settings.primaryColor,
            ),
          ),
        );
      }
      return RichText(
        text: TextSpan(text: ' ', style: baseStyle),
      );
    }

    final List<TextSpan> spans = [];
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

      spans.add(
        TextSpan(
          text: text,
          style: baseStyle.copyWith(
            color: effectiveColor,
            backgroundColor: bg,
            fontWeight: fontWeight,
            decoration: style.underline ? TextDecoration.underline : null,
          ),
        ),
      );

      start = end;
    }

    return RichText(
      text: TextSpan(style: baseStyle, children: spans),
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
        final ansiBuffer = sessionService.sessions.isNotEmpty
            ? sessionService.activeSession.ansiBuffer
            : null;

        return LayoutBuilder(
          builder: (context, constraints) {
            final availableWidth = constraints.maxWidth - 12;
            final availableHeight = constraints.maxHeight - 12;
            if (availableWidth.isFinite &&
                availableHeight.isFinite &&
                availableWidth > 0 &&
                availableHeight > 0) {
              final painter = TextPainter(
                text: TextSpan(text: 'M', style: baseStyle),
                textDirection: TextDirection.ltr,
              )..layout();
              final charWidth = painter.width > 0
                  ? painter.width
                  : settings.fontSize * 0.6;
              final rowHeight =
                  (painter.height > 0
                      ? painter.height
                      : settings.fontSize * settings.lineHeight) +
                  4.0;
              final cols = (availableWidth / charWidth).floor().clamp(20, 400);
              final rows = (availableHeight / rowHeight).floor().clamp(8, 200);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                sessionService.notifyViewportSize(cols, rows);
              });
            }

            final isAltScreen =
                useAnsi && ansiBuffer != null && ansiBuffer.isAlternateScreen;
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
              return GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () => widget.focusNode.requestFocus(),
                child: Container(
                  color: settings.backgroundColor,
                  padding: const EdgeInsets.fromLTRB(6, 4, 6, 8),
                  child: Stack(
                    children: [
                      ListView.builder(
                        primary: false,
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
                      if (widget.showInput)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: _buildPtyTextField(baseStyle),
                        ),
                    ],
                  ),
                ),
              );
            }

            final rowCount = useAnsi && ansiBuffer != null
                ? ansiBuffer.rows.length
                : widget.lines.length;

            return GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () => widget.focusNode.requestFocus(),
              child: Container(
                color: settings.backgroundColor,
                padding: const EdgeInsets.fromLTRB(6, 4, 6, 8),
                child: SelectionArea(
                  child: CustomScrollView(
                    controller: widget.scrollController,
                    slivers: [
                      SliverList(
                        delegate: SliverChildBuilderDelegate(
                          (context, index) {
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
                                padding:
                                    const EdgeInsets.symmetric(vertical: 2.0),
                                child: GestureDetector(
                                  onLongPress: () {
                                    final plainText = visibleCells
                                        .map((c) => c.char)
                                        .join('')
                                        .trimRight();
                                    Clipboard.setData(
                                        ClipboardData(text: plainText));
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          'Copied: "${plainText.length > 30 ? '${plainText.substring(0, 30)}...' : plainText}"',
                                          style: const TextStyle(
                                            fontFamily: 'monospace',
                                          ),
                                        ),
                                        backgroundColor: settings.primaryColor,
                                        duration:
                                            const Duration(milliseconds: 800),
                                        behavior: SnackBarBehavior.floating,
                                        width: 250,
                                      ),
                                    );
                                  },
                                  child: _buildAnsiRowText(
                                    visibleCells,
                                    baseStyle,
                                    settings,
                                  ),
                                ),
                              );
                            } else {
                              final line = widget.lines[index];
                              return Padding(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 2.0),
                                child: GestureDetector(
                                  onLongPress: () {
                                    Clipboard.setData(
                                        ClipboardData(text: line.text));
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          'Copied: "${line.text.length > 30 ? '${line.text.substring(0, 30)}...' : line.text}"',
                                          style: const TextStyle(
                                            fontFamily: 'monospace',
                                          ),
                                        ),
                                        backgroundColor: settings.primaryColor,
                                        duration:
                                            const Duration(milliseconds: 800),
                                        behavior: SnackBarBehavior.floating,
                                        width: 250,
                                      ),
                                    );
                                  },
                                  child: _buildLineText(
                                    context,
                                    line,
                                    baseStyle,
                                    settings,
                                  ),
                                ),
                              );
                            }
                          },
                          childCount: rowCount,
                        ),
                      ),
                      if (widget.showInput)
                        SliverToBoxAdapter(
                          child: _buildActivePromptLine(
                            context,
                            settings,
                            baseStyle,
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
  ) {
    final sessionService = TerminalSessionService();
    final isPty =
        sessionService.sessions.isNotEmpty &&
        sessionService.activeSession.isPtyInteractionActive;

    if (isPty) {
      final isRawActive = sessionService.activeSession.effectiveRawInput;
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
                _buildPtyTextField(baseStyle),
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
    SettingsService settings,
  ) {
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
        for (int i = 0; i < parts.length; i++) {
          final part = parts[i];
          final isDirectory = part.endsWith('/');

          spans.add(
            TextSpan(
              text: part,
              style: TextStyle(
                color: isDirectory
                    ? const Color(0xFF62A0EA) // Accent blue for folders
                    : settings.textColor,
                fontWeight: isDirectory ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          );

          if (i < parts.length - 1) {
            spans.add(const TextSpan(text: '  '));
          }
        }
        return RichText(
          text: TextSpan(style: baseStyle, children: spans),
        );
      }
    }

    return Text(line.text, style: baseStyle.copyWith(color: color));
  }
}
