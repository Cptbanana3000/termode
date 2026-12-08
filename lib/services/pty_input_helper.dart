import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'command_catalog.dart';
import 'terminal_session_service.dart';

/// Shared keyboard, modifier (`CTRL` / `ALT`), and raw-character streaming
/// controller for both [TerminalScreen] and [TermodeEmbeddableTerminal].
class PtyInputHelper {
  /// Sentinel kept inside the hidden PTY [TextEditingController] while
  /// raw-keystroke streaming is active so soft-keyboard Backspace (`Del`) can
  /// detect deletion when text length drops from 1 to 0.
  static const String rawSentinel = ' ';

  static final Map<LogicalKeyboardKey, String> _functionKeySequences = {
    LogicalKeyboardKey.f1: '\u001BOP',
    LogicalKeyboardKey.f2: '\u001BOQ',
    LogicalKeyboardKey.f3: '\u001BOR',
    LogicalKeyboardKey.f4: '\u001BOS',
    LogicalKeyboardKey.f5: '\u001B[15~',
    LogicalKeyboardKey.f6: '\u001B[17~',
    LogicalKeyboardKey.f7: '\u001B[18~',
    LogicalKeyboardKey.f8: '\u001B[19~',
    LogicalKeyboardKey.f9: '\u001B[20~',
    LogicalKeyboardKey.f10: '\u001B[21~',
    LogicalKeyboardKey.f11: '\u001B[23~',
    LogicalKeyboardKey.f12: '\u001B[24~',
  };

  bool _isSyncing = false;
  Offset? _pointerDownPosition;
  DateTime? _pointerDownTime;

  bool get isSyncing => _isSyncing;

  /// Strips the internal [rawSentinel] when rendering inline prompt preview text.
  static String visiblePromptText(String text, {required bool isRawActive}) {
    if (!isRawActive || text.isEmpty) return text;
    if (text == rawSentinel) return '';
    if (text.startsWith(rawSentinel)) return text.substring(1);
    if (text.endsWith(rawSentinel)) {
      return text.substring(0, text.length - 1);
    }
    return text;
  }

  /// Synchronizes [controller] to hold [rawSentinel] in raw mode (or clears an
  /// unused sentinel when returning to line-buffered mode).
  void syncControllerForMode(
    TextEditingController controller, {
    required bool isRawActive,
  }) {
    if (_isSyncing) return;
    _isSyncing = true;
    try {
      if (isRawActive) {
        if (controller.text.isEmpty) {
          controller.value = const TextEditingValue(
            text: rawSentinel,
            selection: TextSelection.collapsed(offset: 1),
          );
        }
      } else if (controller.text == rawSentinel) {
        controller.clear();
      }
    } finally {
      _isSyncing = false;
    }
  }

  void _restoreRawSentinel(TextEditingController controller) {
    _isSyncing = true;
    try {
      controller.value = const TextEditingValue(
        text: rawSentinel,
        selection: TextSelection.collapsed(offset: 1),
      );
    } finally {
      _isSyncing = false;
    }
  }

  void _sendModifiedChar(
    String ch, {
    required TerminalSessionService sessionService,
    required bool isCtrlActive,
    required bool isAltActive,
  }) {
    if (isCtrlActive) {
      final lower = ch.toLowerCase();
      if (lower == 'c') {
        sessionService.sendRealPtyCtrlC();
      } else if (lower == 'd') {
        sessionService.sendRealPtyCtrlD();
      } else if (lower.length == 1 &&
          lower.codeUnitAt(0) >= 97 &&
          lower.codeUnitAt(0) <= 122) {
        sessionService.sendRawRealPtyInput(
          String.fromCharCode(lower.codeUnitAt(0) - 96),
        );
      } else {
        sessionService.sendRawRealPtyInput(ch);
      }
      return;
    }

    if (isAltActive) {
      sessionService.sendRawRealPtyInput('\u001B$ch');
      return;
    }

    sessionService.sendRawRealPtyInput(ch);
  }

  /// Handles soft-IME changes from [controller].
  void handleTextChanged({
    required TextEditingController controller,
    required TerminalSessionService sessionService,
    required bool isCtrlActive,
    required bool isAltActive,
    required VoidCallback clearModifiers,
  }) {
    if (_isSyncing || sessionService.sessions.isEmpty) return;
    final session = sessionService.activeSession;
    if (!session.isPtyInteractionActive) return;

    final isRawActive = session.effectiveRawInput;
    final text = controller.text;

    if (isRawActive) {
      if (text == rawSentinel) return;

      if (text.isEmpty) {
        // Soft keyboard Backspace deleted the sentinel character.
        if (isAltActive) {
          sessionService.sendRawRealPtyInput('\u001B\x7f');
          clearModifiers();
        } else {
          sessionService.sendRawRealPtyInput('\x7f');
        }
        _restoreRawSentinel(controller);
        return;
      }

      String payload = text;
      if (text.startsWith(rawSentinel)) {
        payload = text.substring(1);
      } else if (text.endsWith(rawSentinel)) {
        payload = text.substring(0, text.length - 1);
      }

      if (payload.isEmpty) {
        _restoreRawSentinel(controller);
        return;
      }

      if (payload.contains('\n') && session.ansiBuffer.bracketedPasteMode) {
        sessionService.sendPasteToRealPty(payload);
        _restoreRawSentinel(controller);
        return;
      }

      if (isCtrlActive || isAltActive) {
        final chars = payload.characters.toList();
        _sendModifiedChar(
          chars.first,
          sessionService: sessionService,
          isCtrlActive: isCtrlActive,
          isAltActive: isAltActive,
        );
        if (chars.length > 1) {
          sessionService.sendRawRealPtyInput(chars.skip(1).join());
        }
        clearModifiers();
      } else {
        sessionService.sendRawRealPtyInput(payload);
      }
      _restoreRawSentinel(controller);
      return;
    }

    // Line-buffered PTY mode: intercept single modified character when CTRL or ALT is latched.
    if ((isCtrlActive || isAltActive) && text.isNotEmpty) {
      final lastChar = text.characters.last;
      _sendModifiedChar(
        lastChar,
        sessionService: sessionService,
        isCtrlActive: isCtrlActive,
        isAltActive: isAltActive,
      );
      _isSyncing = true;
      try {
        controller.clear();
      } finally {
        _isSyncing = false;
      }
      clearModifiers();
    }
  }

  /// Handles hardware keyboard events and latched modifier chords.
  KeyEventResult handleKeyEvent({
    required KeyEvent event,
    required TerminalSessionService sessionService,
    required bool isCtrlActive,
    required bool isAltActive,
    required VoidCallback clearModifiers,
  }) {
    if (sessionService.sessions.isEmpty) return KeyEventResult.ignored;
    final session = sessionService.activeSession;
    if (!session.isPtyInteractionActive) return KeyEventResult.ignored;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    final isRawActive = session.effectiveRawInput;
    final hwCtrl = HardwareKeyboard.instance.isControlPressed;
    final hwAlt = HardwareKeyboard.instance.isAltPressed;
    final hwShift = HardwareKeyboard.instance.isShiftPressed;
    final ctrl = hwCtrl || isCtrlActive;
    final alt = hwAlt || isAltActive;

    if (hwCtrl && hwShift && key == LogicalKeyboardKey.keyV) {
      Clipboard.getData(Clipboard.kTextPlain).then((data) {
        final clip = data?.text ?? '';
        if (clip.isEmpty) return;
        final err = sessionService.handlePasteText(clip);
        if (err.isEmpty) {
          sessionService.sendPasteToRealPty(clip);
        }
      });
      return KeyEventResult.handled;
    }

    if (ctrl) {
      if (key == LogicalKeyboardKey.keyC) {
        sessionService.sendRealPtyCtrlC();
        if (isCtrlActive || isAltActive) clearModifiers();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyD) {
        sessionService.sendRealPtyCtrlD();
        if (isCtrlActive || isAltActive) clearModifiers();
        return KeyEventResult.handled;
      }
      final keyId = key.keyId;
      if (keyId >= LogicalKeyboardKey.keyA.keyId &&
          keyId <= LogicalKeyboardKey.keyZ.keyId) {
        final controlCode = (keyId - LogicalKeyboardKey.keyA.keyId) + 1;
        sessionService.sendRawRealPtyInput(String.fromCharCode(controlCode));
        if (isCtrlActive || isAltActive) clearModifiers();
        return KeyEventResult.handled;
      }
    }

    if (alt) {
      if (key == LogicalKeyboardKey.backspace) {
        sessionService.sendRawRealPtyInput('\u001B\x7f');
        if (isCtrlActive || isAltActive) clearModifiers();
        return KeyEventResult.handled;
      }
      final keyId = key.keyId;
      if (keyId >= LogicalKeyboardKey.keyA.keyId &&
          keyId <= LogicalKeyboardKey.keyZ.keyId) {
        final shift = HardwareKeyboard.instance.isShiftPressed;
        final base = shift ? 65 : 97;
        final ch = String.fromCharCode(
          base + (keyId - LogicalKeyboardKey.keyA.keyId),
        );
        sessionService.sendRawRealPtyInput('\u001B$ch');
        if (isCtrlActive || isAltActive) clearModifiers();
        return KeyEventResult.handled;
      }
    }

    if (isRawActive) {
      if (key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter) {
        sessionService.sendRawRealPtyInput('\r');
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.backspace) {
        sessionService.sendRawRealPtyInput('\x7f');
        return KeyEventResult.handled;
      }
    }

    if (key == LogicalKeyboardKey.escape) {
      sessionService.sendRawRealPtyInput('\u001B');
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.tab) {
      sessionService.sendRawRealPtyInput(
        HardwareKeyboard.instance.isShiftPressed ? '\u001B[Z' : '\t',
      );
      return KeyEventResult.handled;
    }
    final fnSeq = _functionKeySequences[key];
    if (fnSeq != null) {
      sessionService.sendRawRealPtyInput(fnSeq);
      return KeyEventResult.handled;
    }
    final appCursor = session.ansiBuffer.applicationCursorKeys;
    if (key == LogicalKeyboardKey.arrowUp) {
      sessionService.sendRawRealPtyInput(appCursor ? '\u001BOA' : '\u001B[A');
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      sessionService.sendRawRealPtyInput(appCursor ? '\u001BOB' : '\u001B[B');
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      sessionService.sendRawRealPtyInput(appCursor ? '\u001BOD' : '\u001B[D');
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      sessionService.sendRawRealPtyInput(appCursor ? '\u001BOC' : '\u001B[C');
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.home) {
      sessionService.sendRawRealPtyInput(appCursor ? '\u001BOH' : '\u001B[H');
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.end) {
      sessionService.sendRawRealPtyInput(appCursor ? '\u001BOF' : '\u001B[F');
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageUp) {
      sessionService.sendRawRealPtyInput('\u001B[5~');
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageDown) {
      sessionService.sendRawRealPtyInput('\u001B[6~');
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.delete) {
      sessionService.sendRawRealPtyInput('\u001B[3~');
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  /// Handles `Send` / `Enter` from the terminal [TextField].
  void handleSubmit({
    required String value,
    required TextEditingController controller,
    required FocusNode focusNode,
    required TerminalSessionService sessionService,
    required ValueChanged<String> onLineSubmit,
  }) {
    if (sessionService.sessions.isNotEmpty &&
        sessionService.activeSession.effectiveRawInput) {
      final remaining = visiblePromptText(value, isRawActive: true);
      if (remaining.isNotEmpty) {
        sessionService.sendRawRealPtyInput(remaining);
      }
      sessionService.sendRawRealPtyInput('\r');
      _restoreRawSentinel(controller);
      focusNode.requestFocus();
      return;
    }

    onLineSubmit(value);
    _isSyncing = true;
    try {
      controller.clear();
    } finally {
      _isSyncing = false;
    }
    focusNode.requestFocus();
  }

  /// Navigates command history in line-buffered mode and updates [controller].
  void navigateHistory(
    TextEditingController controller,
    TerminalSessionService sessionService, {
    required bool up,
  }) {
    if (sessionService.activeSession.isPtyInteractionActive) return;
    final command = up
        ? sessionService.navigateHistoryUp()
        : sessionService.navigateHistoryDown();
    if (command != null) {
      controller.text = command;
      controller.selection = TextSelection.collapsed(offset: command.length);
    }
  }

  /// Completes the last token in [controller] when it uniquely matches a
  /// known Termode command in line-buffered mode.
  void applyTabCompletion(
    TextEditingController controller,
    TerminalSessionService sessionService,
  ) {
    if (sessionService.activeSession.isPtyInteractionActive) return;
    final text = controller.text.trim();
    if (text.isEmpty) return;

    final parts = text.split(RegExp(r'\s+'));
    final lastWord = parts.last.toLowerCase();
    final matches = kTermodeCommands
        .where((cmd) => cmd.startsWith(lastWord))
        .toList();

    if (matches.length == 1) {
      parts[parts.length - 1] = matches[0];
      final newText = parts.join(' ');
      controller.text = '$newText ';
      controller.selection = TextSelection.collapsed(
        offset: controller.text.length,
      );
    }
  }

  /// Scrolls [scrollController] by one viewport height up or down.
  void scrollByPage(
    ScrollController scrollController, {
    required bool up,
  }) {
    if (!scrollController.hasClients) return;
    final viewportHeight = scrollController.position.viewportDimension;
    final delta = up ? -viewportHeight : viewportHeight;
    final newOffset = (scrollController.offset + delta).clamp(
      0.0,
      scrollController.position.maxScrollExtent,
    );
    scrollController.animateTo(
      newOffset,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
  }

  /// Records a pointer-down inside the terminal viewport to distinguish quick
  /// taps from scroll drags and long-press text selection.
  void recordPointerDown(Offset position) {
    _pointerDownPosition = position;
    _pointerDownTime = DateTime.now();
  }

  /// Clears tap tracking when the pointer drags beyond the touch slop.
  void updatePointerMove(Offset position) {
    if (_pointerDownPosition != null &&
        (position - _pointerDownPosition!).distance > 10.0) {
      _pointerDownPosition = null;
      _pointerDownTime = null;
    }
  }

  /// Requests focus and shows the soft keyboard only for short taps (< 300 ms).
  void handlePointerUp(Offset position, FocusNode focusNode) {
    final downPos = _pointerDownPosition;
    final downTime = _pointerDownTime;
    _pointerDownPosition = null;
    _pointerDownTime = null;
    if (downPos == null || downTime == null) return;
    final distance = (position - downPos).distance;
    final elapsed = DateTime.now().difference(downTime);
    if (distance < 10.0 && elapsed < const Duration(milliseconds: 300)) {
      Future.delayed(const Duration(milliseconds: 50), () {
        if (!focusNode.canRequestFocus) return;
        focusNode.requestFocus();
        SystemChannels.textInput.invokeMethod('TextInput.show');
      });
    }
  }
}
