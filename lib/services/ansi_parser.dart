import 'package:flutter/material.dart';

import '../models/terminal_emulator_buffer.dart';
import '../models/terminal_style.dart';
import 'settings_service.dart';

class AnsiParser {
  final TerminalEmulatorBuffer buffer;
  final void Function(String title)? onTitleChanged;
  final void Function(String workingDirectory)? onWorkingDirectoryChanged;
  String _pendingEscape = '';

  AnsiParser(
    this.buffer, {
    this.onTitleChanged,
    this.onWorkingDirectoryChanged,
  });

  void clearPending() {
    _pendingEscape = '';
  }

  /// Processes a streaming PTY chunk, buffering incomplete ESC/CSI/OSC sequences
  /// across chunk boundaries.
  void writeChunk(String text) {
    final combined = _pendingEscape.isEmpty ? text : '$_pendingEscape$text';
    _pendingEscape = '';
    _process(combined, bufferIncomplete: true);
  }

  /// Processes a complete string synchronously. Incomplete trailing escape
  /// sequences are ignored (unless `ansiDebugMode` is enabled) to preserve
  /// deterministic single-shot parsing.
  void write(String text) {
    _pendingEscape = '';
    _process(text, bufferIncomplete: false);
  }

  void _process(String text, {required bool bufferIncomplete}) {
    int i = 0;
    try {
      while (i < text.length) {
        final char = text[i];
        if (char == '\u001B') {
          if (i + 1 >= text.length) {
            if (bufferIncomplete && !SettingsService().ansiDebugMode) {
              _pendingEscape = text.substring(i);
              return;
            }
            if (SettingsService().ansiDebugMode) {
              buffer.writeChar(char);
            }
            i++;
            continue;
          }

          final next = text[i + 1];
          // CSI sequence: ESC [ ... <final byte 0x40..0x7E>
          if (next == '[') {
            int start = i + 2;
            int end = start;
            while (end < text.length) {
              final code = text.codeUnitAt(end);
              if (code >= 0x40 && code <= 0x7E) {
                break;
              }
              end++;
            }
            if (end < text.length) {
              final sequenceStr = text.substring(start, end);
              final command = text[end];
              _handleSequence(sequenceStr, command);
              i = end + 1;
              continue;
            }
            if (bufferIncomplete && !SettingsService().ansiDebugMode) {
              _pendingEscape = text.substring(i);
              return;
            }
            if (!SettingsService().ansiDebugMode) {
              i = text.length;
              continue;
            }
          } else if (next == ']') {
            // OSC sequence: ESC ] ... (BEL 0x07 or ST ESC \)
            int pos = i + 2;
            int? seqEnd;
            int? bodyEnd;
            while (pos < text.length) {
              final code = text.codeUnitAt(pos);
              if (code == 0x07) {
                bodyEnd = pos;
                seqEnd = pos + 1;
                break;
              }
              if (code == 0x1B && pos + 1 < text.length && text[pos + 1] == '\\') {
                bodyEnd = pos;
                seqEnd = pos + 2;
                break;
              }
              pos++;
            }
            if (seqEnd != null && bodyEnd != null) {
              final body = text.substring(i + 2, bodyEnd);
              final isStandardOsc = RegExp(r'^\d+;').hasMatch(body);
              if (isStandardOsc) {
                _handleOscPayload(body);
              }
              if (isStandardOsc || !SettingsService().ansiDebugMode) {
                i = seqEnd;
                continue;
              }
            } else {
              if (bufferIncomplete && !SettingsService().ansiDebugMode) {
                _pendingEscape = text.substring(i);
                return;
              }
              if (!SettingsService().ansiDebugMode) {
                i = text.length;
                continue;
              }
            }
          } else if (next == '(' || next == ')' || next == '*' || next == '+') {
            // Charset designation ESC ( B etc. (3 bytes)
            if (i + 2 < text.length) {
              i += 3;
              continue;
            }
            if (bufferIncomplete && !SettingsService().ansiDebugMode) {
              _pendingEscape = text.substring(i);
              return;
            }
            i += 2;
            continue;
          } else {
            // 2-byte ESC sequence (7, 8, M, c, =, >, etc.)
            if (_handleEscCommand(next)) {
              i += 2;
              continue;
            }
          }

          if (SettingsService().ansiDebugMode) {
            buffer.writeChar(char);
          }
          i++;
          continue;
        }

        if (char == '\n') {
          buffer.writeChar('\n');
        } else if (char == '\r') {
          buffer.writeChar('\r');
        } else if (char == '\b') {
          buffer.writeChar('\b');
        } else if (char == '\t') {
          buffer.writeChar('\t');
        } else {
          final code = char.codeUnitAt(0);
          if (code >= 0x20 && code != 0x7F) {
            buffer.writeChar(char);
          }
        }
        i++;
      }
    } catch (e) {
      // Fallback: write remaining text as plain text, except hidden ANSI when
      // debug is disabled.
      while (i < text.length) {
        final char = text[i];
        if (char == '\u001B' && !SettingsService().ansiDebugMode) {
          if (i + 1 < text.length && text[i + 1] == '[') {
            i += 2;
            while (i < text.length) {
              final code = text.codeUnitAt(i);
              if (code >= 0x40 && code <= 0x7E) {
                i++;
                break;
              }
              i++;
            }
          } else {
            i++;
          }
          continue;
        }
        if (char == '\n') {
          buffer.writeChar('\n');
        } else if (char == '\r') {
          buffer.writeChar('\r');
        } else if (char == '\b') {
          buffer.writeChar('\b');
        } else if (char == '\t') {
          buffer.writeChar('\t');
        } else {
          final code = char.codeUnitAt(0);
          if (code >= 0x20 && code != 0x7F) {
            buffer.writeChar(char);
          }
        }
        i++;
      }
    }
  }

  void _handleOscPayload(String body) {
    final semi = body.indexOf(';');
    if (semi <= 0) return;
    final code = body.substring(0, semi);
    final value = body.substring(semi + 1).trim();
    if (code == '0' || code == '2') {
      onTitleChanged?.call(value);
    } else if (code == '7' && value.isNotEmpty) {
      String? decodedPath;
      final uri = Uri.tryParse(value);
      if (uri != null && uri.scheme == 'file') {
        decodedPath = Uri.decodeFull(uri.path);
      } else if (value.startsWith('/')) {
        decodedPath = Uri.decodeFull(value);
      }
      if (decodedPath != null && decodedPath.isNotEmpty) {
        onWorkingDirectoryChanged?.call(decodedPath);
      }
    }
  }

  bool _handleEscCommand(String cmd) {
    switch (cmd) {
      case '7':
        buffer.saveCursor();
        return true;
      case '8':
        buffer.restoreCursor();
        return true;
      case 'M':
        buffer.reverseIndex();
        return true;
      case 'c':
        buffer.reset();
        return true;
      case '=':
      case '>':
      case '\\':
      case 'E':
      case 'D':
      case 'H':
        if (cmd == 'E') {
          buffer.writeChar('\n');
        } else if (cmd == 'D') {
          buffer.writeChar('\n');
        }
        return true;
      default:
        return false;
    }
  }

  int _parseSingleParam(String paramsStr, int defaultValue) {
    if (paramsStr.isEmpty) return defaultValue;
    return int.tryParse(paramsStr) ?? defaultValue;
  }

  List<int> _parseMultiParams(String paramsStr, int defaultValue) {
    if (paramsStr.isEmpty) return [defaultValue, defaultValue];
    final parts = paramsStr.split(';');
    final p1 = parts.isNotEmpty && parts[0].isNotEmpty
        ? (int.tryParse(parts[0]) ?? defaultValue)
        : defaultValue;
    final p2 = parts.length > 1 && parts[1].isNotEmpty
        ? (int.tryParse(parts[1]) ?? defaultValue)
        : defaultValue;
    return [p1, p2];
  }

  void _handleDecPrivateMode(String paramsStr, bool enable) {
    final modes = paramsStr.substring(1).split(';');
    for (final raw in modes) {
      final mode = int.tryParse(raw);
      if (mode == null) continue;
      if (mode == 1049 || mode == 47 || mode == 1047) {
        if (enable) {
          buffer.enterAlternateScreen(clear: mode != 47);
        } else {
          buffer.exitAlternateScreen();
        }
      } else if (mode == 25) {
        buffer.setCursorVisible(enable);
      } else if (mode == 2004) {
        buffer.setBracketedPasteMode(enable);
      } else if (mode == 1) {
        buffer.setApplicationCursorKeys(enable);
      } else if (mode == 1006) {
        buffer.setSgrMouseMode(enable);
      } else if (mode == 1004) {
        buffer.setFocusEventMode(enable);
      } else if (mode == 9) {
        if (enable) {
          buffer.setMouseTrackingMode(MouseTrackingMode.x10);
        } else if (buffer.mouseTrackingMode == MouseTrackingMode.x10) {
          buffer.setMouseTrackingMode(MouseTrackingMode.none);
        }
      } else if (mode == 1000) {
        if (enable) {
          buffer.setMouseTrackingMode(MouseTrackingMode.normal);
        } else if (buffer.mouseTrackingMode == MouseTrackingMode.normal) {
          buffer.setMouseTrackingMode(MouseTrackingMode.none);
        }
      } else if (mode == 1002) {
        if (enable) {
          buffer.setMouseTrackingMode(MouseTrackingMode.buttonEvent);
        } else if (buffer.mouseTrackingMode == MouseTrackingMode.buttonEvent) {
          buffer.setMouseTrackingMode(MouseTrackingMode.none);
        }
      } else if (mode == 1003) {
        if (enable) {
          buffer.setMouseTrackingMode(MouseTrackingMode.anyEvent);
        } else if (buffer.mouseTrackingMode == MouseTrackingMode.anyEvent) {
          buffer.setMouseTrackingMode(MouseTrackingMode.none);
        }
      }
    }
  }

  void _handleSequence(String paramsStr, String command) {
    if (paramsStr.startsWith('?')) {
      if (command == 'h') {
        _handleDecPrivateMode(paramsStr, true);
      } else if (command == 'l') {
        _handleDecPrivateMode(paramsStr, false);
      }
      return;
    }

    if (command == 'm') {
      // Style / Color sequence
      final params = paramsStr
          .split(';')
          .map((p) => int.tryParse(p) ?? 0)
          .toList();
      if (params.isEmpty || (params.length == 1 && paramsStr.isEmpty)) {
        params.add(0); // Default to reset
      }

      TerminalStyle currentStyle = buffer.currentStyle;
      for (var idx = 0; idx < params.length; idx++) {
        final param = params[idx];
        if (param == 0) {
          currentStyle = const TerminalStyle();
        } else if (param == 1) {
          currentStyle = currentStyle.copyWith(bold: true);
        } else if (param == 2) {
          currentStyle = currentStyle.copyWith(dim: true);
        } else if (param == 4) {
          currentStyle = currentStyle.copyWith(underline: true);
        } else if (param == 7) {
          currentStyle = currentStyle.copyWith(inverse: true);
        } else if (param == 22) {
          currentStyle = currentStyle.copyWith(bold: false, dim: false);
        } else if (param == 24) {
          currentStyle = currentStyle.copyWith(underline: false);
        } else if (param == 27) {
          currentStyle = currentStyle.copyWith(inverse: false);
        } else if (param >= 30 && param <= 37) {
          final colorCode = param - 30;
          currentStyle = currentStyle.copyWith(
            foregroundColor: ansiColors[colorCode],
            clearForeground: false,
          );
        } else if (param >= 90 && param <= 97) {
          final colorCode = param - 90;
          currentStyle = currentStyle.copyWith(
            foregroundColor: brightAnsiColors[colorCode],
            clearForeground: false,
          );
        } else if (param >= 40 && param <= 47) {
          final colorCode = param - 40;
          currentStyle = currentStyle.copyWith(
            backgroundColor: ansiColors[colorCode],
            clearBackground: false,
          );
        } else if (param >= 100 && param <= 107) {
          final colorCode = param - 100;
          currentStyle = currentStyle.copyWith(
            backgroundColor: brightAnsiColors[colorCode],
            clearBackground: false,
          );
        } else if (param == 39) {
          currentStyle = currentStyle.copyWith(clearForeground: true);
        } else if (param == 49) {
          currentStyle = currentStyle.copyWith(clearBackground: true);
        } else if ((param == 38 || param == 48) && idx + 1 < params.length) {
          final color = _parseExtendedColor(params, idx + 1);
          if (color != null) {
            if (param == 38) {
              currentStyle = currentStyle.copyWith(
                foregroundColor: color.color,
                clearForeground: false,
              );
            } else {
              currentStyle = currentStyle.copyWith(
                backgroundColor: color.color,
                clearBackground: false,
              );
            }
            idx += color.paramsConsumed;
          }
        }
      }
      buffer.setStyle(currentStyle);
    } else if (command == 'A') {
      buffer.cursorUp(_parseSingleParam(paramsStr, 1));
    } else if (command == 'B') {
      buffer.cursorDown(_parseSingleParam(paramsStr, 1));
    } else if (command == 'C') {
      buffer.cursorForward(_parseSingleParam(paramsStr, 1));
    } else if (command == 'D') {
      buffer.cursorBackward(_parseSingleParam(paramsStr, 1));
    } else if (command == 'E') {
      buffer.cursorNextLine(_parseSingleParam(paramsStr, 1));
    } else if (command == 'F') {
      buffer.cursorPreviousLine(_parseSingleParam(paramsStr, 1));
    } else if (command == 'G') {
      buffer.setColumn(_parseSingleParam(paramsStr, 1));
    } else if (command == 'd') {
      buffer.setRow(_parseSingleParam(paramsStr, 1));
    } else if (command == 'H' || command == 'f') {
      final coords = _parseMultiParams(paramsStr, 1);
      buffer.cursorPosition(coords[0], coords[1]);
    } else if (command == 'K') {
      final mode = _parseSingleParam(paramsStr, 0);
      if (mode == 0) {
        buffer.clearLineFromCursor();
      } else if (mode == 1) {
        buffer.clearLineToCursor();
      } else if (mode == 2) {
        buffer.clearLine();
      }
    } else if (command == 'J') {
      final mode = _parseSingleParam(paramsStr, 0);
      if (mode == 0) {
        buffer.clearScreenFromCursor();
      } else if (mode == 1) {
        buffer.clearScreenToCursor();
      } else if (mode == 2 || mode == 3) {
        buffer.clearScreen();
      }
    } else if (command == 'P') {
      buffer.deleteChars(_parseSingleParam(paramsStr, 1));
    } else if (command == '@') {
      buffer.insertChars(_parseSingleParam(paramsStr, 1));
    } else if (command == 'X') {
      buffer.eraseChars(_parseSingleParam(paramsStr, 1));
    } else if (command == 'L') {
      buffer.insertLines(_parseSingleParam(paramsStr, 1));
    } else if (command == 'M') {
      buffer.deleteLines(_parseSingleParam(paramsStr, 1));
    } else if (command == 'S') {
      buffer.scrollUp(_parseSingleParam(paramsStr, 1));
    } else if (command == 'T') {
      buffer.scrollDown(_parseSingleParam(paramsStr, 1));
    } else if (command == 's') {
      buffer.saveCursor();
    } else if (command == 'u') {
      buffer.restoreCursor();
    } else if (command == 'r') {
      final coords = _parseMultiParams(paramsStr, 0);
      buffer.setScrollRegion(coords[0], coords[1]);
    }
  }

  _ExtendedColor? _parseExtendedColor(List<int> params, int start) {
    final mode = params[start];
    if (mode == 5 && start + 1 < params.length) {
      return _ExtendedColor(_xterm256Color(params[start + 1]), 2);
    }
    if (mode == 2 && start + 3 < params.length) {
      return _ExtendedColor(
        Color.fromARGB(
          255,
          params[start + 1].clamp(0, 255),
          params[start + 2].clamp(0, 255),
          params[start + 3].clamp(0, 255),
        ),
        4,
      );
    }
    return null;
  }

  Color _xterm256Color(int value) {
    final n = value.clamp(0, 255);
    if (n < 8) return ansiColors[n] ?? Colors.white;
    if (n < 16) return brightAnsiColors[n - 8] ?? Colors.white;
    if (n >= 232) {
      final level = 8 + (n - 232) * 10;
      return Color.fromARGB(255, level, level, level);
    }
    final idx = n - 16;
    final r = idx ~/ 36;
    final g = (idx % 36) ~/ 6;
    final b = idx % 6;
    int channel(int v) => v == 0 ? 0 : 55 + v * 40;
    return Color.fromARGB(255, channel(r), channel(g), channel(b));
  }
}

class _ExtendedColor {
  final Color color;
  final int paramsConsumed;

  _ExtendedColor(this.color, this.paramsConsumed);
}
