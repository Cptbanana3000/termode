import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/terminal_emulator_buffer.dart';
import '../services/terminal_session_service.dart';

class ExtraKeyboardRow extends StatefulWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final List<String> history;
  final VoidCallback onHistoryUp;
  final VoidCallback onHistoryDown;
  final VoidCallback onTabComplete;
  final VoidCallback onPageUp;
  final VoidCallback onPageDown;
  final bool isPtyInteractionActive;
  final bool isCtrlActive;
  final VoidCallback onCtrlToggle;
  final bool isAltActive;
  final VoidCallback? onAltToggle;
  final bool isRawModeActive;
  final VoidCallback? onRawToggle;
  final bool isAlternateScreen;
  final bool isBracketedPaste;
  final bool isApplicationCursorKeys;
  final ValueChanged<String>? onSendRawPtyInput;

  const ExtraKeyboardRow({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.history,
    required this.onHistoryUp,
    required this.onHistoryDown,
    required this.onTabComplete,
    required this.onPageUp,
    required this.onPageDown,
    required this.isPtyInteractionActive,
    required this.isCtrlActive,
    required this.onCtrlToggle,
    this.isAltActive = false,
    this.onAltToggle,
    this.isRawModeActive = false,
    this.onRawToggle,
    this.isAlternateScreen = false,
    this.isBracketedPaste = false,
    this.isApplicationCursorKeys = false,
    this.onSendRawPtyInput,
  });

  @override
  State<ExtraKeyboardRow> createState() => _ExtraKeyboardRowState();
}

class _ExtraKeyboardRowState extends State<ExtraKeyboardRow> {
  bool _showFnRow = false;

  static const List<(String, String)> _fnKeys = [
    ('F1', '\u001BOP'),
    ('F2', '\u001BOQ'),
    ('F3', '\u001BOR'),
    ('F4', '\u001BOS'),
    ('F5', '\u001B[15~'),
    ('F6', '\u001B[17~'),
    ('F7', '\u001B[18~'),
    ('F8', '\u001B[19~'),
    ('F9', '\u001B[20~'),
    ('F10', '\u001B[21~'),
    ('F11', '\u001B[23~'),
    ('F12', '\u001B[24~'),
  ];

  void _insertText(String val) {
    final text = widget.controller.text;
    final selection = widget.controller.selection;
    if (selection.isValid) {
      final start = selection.start;
      final end = selection.end;
      final newText = text.replaceRange(start, end, val);
      widget.controller.value = TextEditingValue(
        text: newText,
        selection: TextSelection.collapsed(offset: start + val.length),
      );
    } else {
      widget.controller.text += val;
    }
  }

  void _moveCursorLeft() {
    final selection = widget.controller.selection;
    if (selection.isValid &&
        selection.isCollapsed &&
        selection.baseOffset > 0) {
      widget.controller.selection = TextSelection.collapsed(
        offset: selection.baseOffset - 1,
      );
    }
  }

  void _moveCursorRight() {
    final text = widget.controller.text;
    final selection = widget.controller.selection;
    if (selection.isValid &&
        selection.isCollapsed &&
        selection.baseOffset < text.length) {
      widget.controller.selection = TextSelection.collapsed(
        offset: selection.baseOffset + 1,
      );
    }
  }

  void _pasteFromClipboard(BuildContext context) async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    final message = TerminalSessionService().handlePasteText(text);
    if (message.isNotEmpty) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            message,
            style: const TextStyle(fontFamily: 'monospace'),
          ),
          duration: const Duration(milliseconds: 1200),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }
    if (widget.isPtyInteractionActive &&
        (widget.isRawModeActive ||
            widget.isAlternateScreen ||
            widget.isBracketedPaste)) {
      final sessionService = TerminalSessionService();
      final payload = widget.isBracketedPaste
          ? TerminalEmulatorBuffer.wrapBracketedPaste(text)
          : sessionService.formatPasteForActiveSession(text);
      if (widget.onSendRawPtyInput != null) {
        widget.onSendRawPtyInput!(payload);
      } else {
        await sessionService.sendRawRealPtyInput(payload);
      }
      return;
    }
    _insertText(text);
  }

  void _showHistoryBottomSheet(BuildContext context) {
    if (widget.history.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No command history yet'),
          duration: Duration(milliseconds: 700),
          behavior: SnackBarBehavior.floating,
          width: 220,
        ),
      );
      return;
    }

    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1E1E1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
      ),
      builder: (context) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: Text(
                  'Command History',
                  style: TextStyle(
                    color: Colors.white,
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
              ),
              const Divider(color: Color(0xFF2D2D2D), height: 1),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: widget.history.length,
                  itemBuilder: (context, index) {
                    final cmd = widget.history[widget.history.length - 1 - index];
                    return ListTile(
                      dense: true,
                      title: Text(
                        cmd,
                        style: const TextStyle(
                          color: Color(0xFF5AF78E),
                          fontFamily: 'monospace',
                          fontSize: 14,
                        ),
                      ),
                      trailing: const Icon(
                        Icons.keyboard_arrow_right,
                        color: Colors.white24,
                        size: 16,
                      ),
                      onTap: () {
                        widget.controller.text = cmd;
                        widget.controller.selection = TextSelection.collapsed(
                          offset: cmd.length,
                        );
                        Navigator.pop(context);
                        widget.focusNode.requestFocus();
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_showFnRow)
          Container(
            height: 34,
            decoration: const BoxDecoration(
              color: Color(0xFF09090B),
              border: Border(top: BorderSide(color: Color(0xFF27272A))),
            ),
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 4),
              children: [
                for (final fn in _fnKeys)
                  _buildButton(context, fn.$1, () {
                    if (widget.isPtyInteractionActive) {
                      widget.onSendRawPtyInput?.call(fn.$2);
                    }
                  }),
              ],
            ),
          ),
        Container(
          color: Colors.black,
          height: 40,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 4),
            children: [
              _buildButton(context, 'ESC', () {
                if (widget.isPtyInteractionActive) {
                  widget.onSendRawPtyInput?.call('\u001B');
                } else {
                  widget.controller.clear();
                }
              }),
              _buildButton(
                context,
                widget.isCtrlActive ? 'CTRL*' : 'CTRL',
                widget.onCtrlToggle,
                textColor:
                    widget.isCtrlActive ? const Color(0xFF5AF78E) : Colors.white,
                backgroundColor:
                    widget.isCtrlActive ? const Color(0x223EEA7A) : null,
              ),
              _buildButton(
                context,
                widget.isAltActive ? 'ALT*' : 'ALT',
                widget.onAltToggle ?? () {},
                textColor:
                    widget.isAltActive ? const Color(0xFF5AF78E) : Colors.white,
                backgroundColor:
                    widget.isAltActive ? const Color(0x223EEA7A) : null,
              ),
              if (widget.isPtyInteractionActive && widget.onRawToggle != null)
                _buildButton(
                  context,
                  (widget.isRawModeActive || widget.isAlternateScreen)
                      ? 'RAW*'
                      : 'RAW',
                  widget.isAlternateScreen ? () {} : widget.onRawToggle!,
                  textColor: (widget.isRawModeActive || widget.isAlternateScreen)
                      ? const Color(0xFF5AF78E)
                      : Colors.white,
                  backgroundColor:
                      (widget.isRawModeActive || widget.isAlternateScreen)
                          ? const Color(0x223EEA7A)
                          : null,
                ),
              _buildButton(context, 'TAB', () {
                if (widget.isPtyInteractionActive) {
                  widget.onSendRawPtyInput?.call('\t');
                } else {
                  widget.onTabComplete();
                }
              }),
              _buildButton(context, 'HOME', () {
                if (widget.isPtyInteractionActive) {
                  widget.onSendRawPtyInput?.call(
                    widget.isApplicationCursorKeys ? '\u001BOH' : '\u001B[H',
                  );
                } else {
                  widget.controller.selection =
                      const TextSelection.collapsed(offset: 0);
                }
              }),
              _buildButton(context, 'END', () {
                if (widget.isPtyInteractionActive) {
                  widget.onSendRawPtyInput?.call(
                    widget.isApplicationCursorKeys ? '\u001BOF' : '\u001B[F',
                  );
                } else {
                  widget.controller.selection = TextSelection.collapsed(
                    offset: widget.controller.text.length,
                  );
                }
              }),
              _buildButton(context, 'PGUP', () {
                if (widget.isPtyInteractionActive && widget.isAlternateScreen) {
                  widget.onSendRawPtyInput?.call('\u001B[5~');
                } else {
                  widget.onPageUp();
                }
              }),
              _buildButton(context, 'PGDN', () {
                if (widget.isPtyInteractionActive && widget.isAlternateScreen) {
                  widget.onSendRawPtyInput?.call('\u001B[6~');
                } else {
                  widget.onPageDown();
                }
              }),
              _buildButton(context, 'PASTE', () => _pasteFromClipboard(context)),
              _buildButton(context, 'HIST', () => _showHistoryBottomSheet(context)),
              _buildButton(context, '/', () {
                if (widget.isPtyInteractionActive &&
                    (widget.isRawModeActive || widget.isAlternateScreen)) {
                  widget.onSendRawPtyInput?.call('/');
                } else {
                  _insertText('/');
                }
              }),
              _buildButton(context, '-', () {
                if (widget.isPtyInteractionActive &&
                    (widget.isRawModeActive || widget.isAlternateScreen)) {
                  widget.onSendRawPtyInput?.call('-');
                } else {
                  _insertText('-');
                }
              }),
              _buildButton(context, 'UP', () {
                if (widget.isPtyInteractionActive) {
                  widget.onSendRawPtyInput?.call(
                    widget.isApplicationCursorKeys ? '\u001BOA' : '\u001B[A',
                  );
                } else {
                  widget.onHistoryUp();
                }
              }),
              _buildButton(context, 'DN', () {
                if (widget.isPtyInteractionActive) {
                  widget.onSendRawPtyInput?.call(
                    widget.isApplicationCursorKeys ? '\u001BOB' : '\u001B[B',
                  );
                } else {
                  widget.onHistoryDown();
                }
              }),
              _buildButton(context, 'LT', () {
                if (widget.isPtyInteractionActive) {
                  widget.onSendRawPtyInput?.call(
                    widget.isApplicationCursorKeys ? '\u001BOD' : '\u001B[D',
                  );
                } else {
                  _moveCursorLeft();
                }
              }),
              _buildButton(context, 'RT', () {
                if (widget.isPtyInteractionActive) {
                  widget.onSendRawPtyInput?.call(
                    widget.isApplicationCursorKeys ? '\u001BOC' : '\u001B[C',
                  );
                } else {
                  _moveCursorRight();
                }
              }),
              _buildButton(context, 'DEL', () {
                if (widget.isPtyInteractionActive) {
                  widget.onSendRawPtyInput?.call('\u001B[3~');
                } else {
                  final text = widget.controller.text;
                  final sel = widget.controller.selection;
                  if (sel.isValid && sel.isCollapsed && sel.baseOffset < text.length) {
                    widget.controller.value = TextEditingValue(
                      text: text.replaceRange(sel.baseOffset, sel.baseOffset + 1, ''),
                      selection: TextSelection.collapsed(offset: sel.baseOffset),
                    );
                  }
                }
              }),
              if (widget.isPtyInteractionActive)
                _buildButton(context, 'S-TAB', () {
                  widget.onSendRawPtyInput?.call('\u001B[Z');
                }),
              _buildButton(
                context,
                _showFnRow ? 'FN*' : 'FN',
                () => setState(() => _showFnRow = !_showFnRow),
                textColor: _showFnRow ? const Color(0xFF5AF78E) : Colors.white,
                backgroundColor: _showFnRow ? const Color(0x223EEA7A) : null,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildButton(
    BuildContext context,
    String label,
    VoidCallback onPressed, {
    Color textColor = Colors.white,
    Color? backgroundColor,
  }) {
    return InkWell(
      onTap: () {
        onPressed();
        widget.focusNode.requestFocus();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        alignment: Alignment.center,
        color: backgroundColor,
        child: Text(
          label,
          style: TextStyle(
            color: textColor,
            fontFamily: 'monospace',
            fontSize: 12,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }
}
