import 'package:flutter/material.dart';

import '../services/settings_service.dart';
import '../services/terminal_search_controller.dart';

/// Compact in-terminal scrollback search bar with match counter and prev/next navigation.
class TerminalSearchBar extends StatefulWidget {
  final TerminalSearchController controller;
  final VoidCallback? onClose;

  const TerminalSearchBar({
    super.key,
    required this.controller,
    this.onClose,
  });

  @override
  State<TerminalSearchBar> createState() => _TerminalSearchBarState();
}

class _TerminalSearchBarState extends State<TerminalSearchBar> {
  late final TextEditingController _textController;
  final FocusNode _focusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    _textController = TextEditingController(text: widget.controller.query);
    widget.controller.addListener(_syncFromController);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.controller.isOpen) {
        _focusNode.requestFocus();
      }
    });
  }

  void _syncFromController() {
    if (_textController.text != widget.controller.query) {
      _textController.value = TextEditingValue(
        text: widget.controller.query,
        selection: TextSelection.collapsed(
          offset: widget.controller.query.length,
        ),
      );
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_syncFromController);
    _textController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = SettingsService();
    final total = widget.controller.matches.length;
    final current = total > 0 ? widget.controller.activeMatchIndex + 1 : 0;
    final hasQuery = widget.controller.query.isNotEmpty;

    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: const BoxDecoration(
        color: Color(0xFF1E1E1E),
        border: Border(
          bottom: BorderSide(color: Color(0xFF2D2D2D), width: 1),
        ),
      ),
      child: Row(
        children: [
          const Icon(Icons.search, size: 16, color: Colors.white54),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _textController,
              focusNode: _focusNode,
              style: const TextStyle(
                color: Colors.white,
                fontFamily: 'monospace',
                fontSize: 12,
              ),
              cursorColor: settings.primaryColor,
              decoration: const InputDecoration(
                hintText: 'Search scrollback...',
                hintStyle: TextStyle(
                  color: Colors.white38,
                  fontFamily: 'monospace',
                  fontSize: 12,
                ),
                border: InputBorder.none,
                isDense: true,
                contentPadding: EdgeInsets.symmetric(vertical: 6),
              ),
              textInputAction: TextInputAction.search,
              onChanged: widget.controller.setQuery,
              onSubmitted: (_) => widget.controller.nextMatch(),
            ),
          ),
          if (hasQuery)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                '$current/$total',
                style: TextStyle(
                  color: total > 0 ? settings.primaryColor : Colors.white38,
                  fontFamily: 'monospace',
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          InkWell(
            onTap: widget.controller.toggleCaseSensitive,
            borderRadius: BorderRadius.circular(4),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              decoration: BoxDecoration(
                color: widget.controller.caseSensitive
                    ? settings.primaryColor.withValues(alpha: 0.16)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(
                  color: widget.controller.caseSensitive
                      ? settings.primaryColor
                      : Colors.white12,
                ),
              ),
              child: Text(
                'Aa',
                style: TextStyle(
                  color: widget.controller.caseSensitive
                      ? settings.primaryColor
                      : Colors.white54,
                  fontFamily: 'monospace',
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            icon: const Icon(Icons.keyboard_arrow_up, size: 18),
            color: total > 0 ? Colors.white : Colors.white24,
            tooltip: 'Previous match',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            onPressed: total > 0 ? widget.controller.previousMatch : null,
          ),
          IconButton(
            icon: const Icon(Icons.keyboard_arrow_down, size: 18),
            color: total > 0 ? Colors.white : Colors.white24,
            tooltip: 'Next match',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            onPressed: total > 0 ? widget.controller.nextMatch : null,
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 16, color: Colors.white70),
            tooltip: 'Close search',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            onPressed: () {
              widget.controller.close();
              widget.onClose?.call();
            },
          ),
        ],
      ),
    );
  }
}
