import 'terminal_cell.dart';
import 'terminal_style.dart';

/// Active terminal mouse tracking mode requested via DEC private modes.
enum MouseTrackingMode {
  none,
  x10,
  normal,
  buttonEvent,
  anyEvent,
}

class TerminalEmulatorBuffer {
  int cols;
  int visibleRows;
  final int maxRows;
  final List<List<TerminalCell>> _rows = [];

  int _cursorX = 0;
  int _cursorY = 0;
  TerminalStyle _currentStyle = const TerminalStyle();
  bool _cursorVisible = true;
  bool _isAlternateScreen = false;
  bool _bracketedPasteMode = false;
  bool _applicationCursorKeys = false;
  bool _sgrMouseMode = false;
  bool _focusEventMode = false;
  MouseTrackingMode _mouseTrackingMode = MouseTrackingMode.none;

  // Scroll region offsets relative to viewportStart (0-based, inclusive)
  int _scrollTopOffset = 0;
  int? _scrollBottomOffset;

  // Saved cursor for main and alternate screens
  int _savedCursorX = 0;
  int _savedCursorY = 0;
  TerminalStyle _savedCursorStyle = const TerminalStyle();

  // Main screen snapshot when alternate screen is active
  List<List<TerminalCell>>? _savedMainRows;
  int _savedMainCursorX = 0;
  int _savedMainCursorY = 0;
  TerminalStyle _savedMainStyle = const TerminalStyle();

  TerminalEmulatorBuffer({
    this.cols = 80,
    this.maxRows = 1000,
    this.visibleRows = 24,
  }) {
    _ensureRowExists(0);
  }

  void resize(int newCols, [int? newRows]) {
    if (newCols <= 0) return;

    // Resize columns
    if (newCols != cols) {
      cols = newCols;
      for (int i = 0; i < _rows.length; i++) {
        _resizeRow(_rows[i], i, newCols);
      }
      if (_savedMainRows != null) {
        for (int i = 0; i < _savedMainRows!.length; i++) {
          final row = _savedMainRows![i];
          if (row.length < newCols) {
            row.addAll(
              List.generate(
                newCols - row.length,
                (_) => const TerminalCell(char: ' '),
              ),
            );
          } else if (row.length > newCols) {
            _savedMainRows![i] = row.sublist(0, newCols);
          }
        }
      }
    }

    // Resize rows (visibleRows)
    if (newRows != null && newRows > 0) {
      visibleRows = newRows;
      if (_isAlternateScreen) {
        while (_rows.length < visibleRows) {
          _rows.add(_blankRow());
        }
        if (_rows.length > visibleRows) {
          _rows.removeRange(0, _rows.length - visibleRows);
        }
      }
      _scrollTopOffset = 0;
      _scrollBottomOffset = null;
    }

    // Clamp cursor positions safely
    if (_cursorX >= cols) {
      _cursorX = cols - 1;
    }
    if (_cursorY >= _rows.length) {
      _cursorY = _rows.length - 1;
    }

    // Ensure cursor stays within the viewport limits
    final minVal = viewportStart;
    final maxVal = _rows.length - 1;
    if (_cursorY < minVal) {
      _cursorY = minVal;
    }
    if (_cursorY > maxVal) {
      _cursorY = maxVal;
    }
  }

  void _resizeRow(List<TerminalCell> row, int index, int newCols) {
    if (row.length < newCols) {
      row.addAll(
        List.generate(
          newCols - row.length,
          (_) => const TerminalCell(char: ' '),
        ),
      );
    } else if (row.length > newCols) {
      _rows[index] = row.sublist(0, newCols);
    }
  }

  List<TerminalCell> _blankRow([TerminalStyle? style]) {
    final s = style ?? const TerminalStyle();
    return List.generate(cols, (_) => TerminalCell(char: ' ', style: s));
  }

  int get cursorX => _cursorX;
  int get cursorY => _cursorY;
  bool get cursorVisible => _cursorVisible;
  bool get isAlternateScreen => _isAlternateScreen;
  bool get bracketedPasteMode => _bracketedPasteMode;
  bool get applicationCursorKeys => _applicationCursorKeys;
  bool get sgrMouseMode => _sgrMouseMode;
  bool get focusEventMode => _focusEventMode;
  MouseTrackingMode get mouseTrackingMode => _mouseTrackingMode;
  bool get isMouseReportingEnabled =>
      _mouseTrackingMode != MouseTrackingMode.none;
  TerminalStyle get currentStyle => _currentStyle;
  List<List<TerminalCell>> get rows => _rows;

  int get viewportStart => (_rows.length - visibleRows).clamp(0, _rows.length);

  int get _effectiveScrollTop =>
      viewportStart + _scrollTopOffset.clamp(0, visibleRows - 1);

  int get _effectiveScrollBottom {
    final bottomOffset =
        (_scrollBottomOffset ?? (visibleRows - 1)).clamp(0, visibleRows - 1);
    return viewportStart + bottomOffset;
  }

  bool get _hasCustomScrollRegion =>
      _scrollTopOffset > 0 ||
      (_scrollBottomOffset != null && _scrollBottomOffset! < visibleRows - 1);

  void setStyle(TerminalStyle style) {
    _currentStyle = style;
  }

  void setCursorVisible(bool visible) {
    _cursorVisible = visible;
  }

  void setBracketedPasteMode(bool enabled) {
    _bracketedPasteMode = enabled;
  }

  void setApplicationCursorKeys(bool enabled) {
    _applicationCursorKeys = enabled;
  }

  void setSgrMouseMode(bool enabled) {
    _sgrMouseMode = enabled;
  }

  void setFocusEventMode(bool enabled) {
    _focusEventMode = enabled;
  }

  void setMouseTrackingMode(MouseTrackingMode mode) {
    _mouseTrackingMode = mode;
  }

  /// Resets all TUI protocol modes (bracketed paste, DECCKM, mouse, focus).
  void resetTuiModes() {
    _bracketedPasteMode = false;
    _applicationCursorKeys = false;
    _sgrMouseMode = false;
    _focusEventMode = false;
    _mouseTrackingMode = MouseTrackingMode.none;
  }

  /// Strips embedded bracket markers from [text] and wraps it in
  /// `ESC[200~...ESC[201~`.
  static String wrapBracketedPaste(String text) {
    final sanitized = text
        .replaceAll('\u001B[201~', '')
        .replaceAll('\u001B[200~', '');
    return '\u001B[200~$sanitized\u001B[201~';
  }

  /// Wraps [text] in bracketed paste markers (`ESC[200~...ESC[201~`) when
  /// DECSET 2004 is active, stripping embedded bracket markers to avoid spoofing.
  String formatPastePayload(String text) {
    if (!_bracketedPasteMode) return text;
    return wrapBracketedPaste(text);
  }

  /// Encodes a mouse/touch pointer event using SGR (`?1006h`) or legacy X10/VT200
  /// format depending on the active terminal mouse modes.
  ///
  /// [col] and [row] are 0-based viewport coordinates; [button] follows X10
  /// button codes (0=left, 1=middle, 2=right, 3=release, 64=wheelUp, 65=wheelDown).
  String encodeMouseEvent({
    required int button,
    required int col,
    required int row,
    required bool pressed,
    bool motion = false,
    bool shift = false,
    bool alt = false,
    bool ctrl = false,
  }) {
    final cx = (col + 1).clamp(1, cols);
    final cy = (row + 1).clamp(1, visibleRows);
    int cb = button;
    if (motion) cb |= 32;
    if (shift) cb |= 4;
    if (alt) cb |= 8;
    if (ctrl) cb |= 16;

    if (_sgrMouseMode) {
      final suffix = pressed ? 'M' : 'm';
      return '\u001B[<$cb;$cx;$cy$suffix';
    }

    final legacyCb = pressed ? cb : (3 | (cb & 28));
    final bChar = String.fromCharCode(32 + legacyCb.clamp(0, 95));
    final xChar = String.fromCharCode(32 + cx.clamp(1, 223));
    final yChar = String.fromCharCode(32 + cy.clamp(1, 223));
    return '\u001B[M$bChar$xChar$yChar';
  }

  void saveCursor() {
    _savedCursorX = _cursorX;
    _savedCursorY = (_cursorY - viewportStart).clamp(0, visibleRows - 1);
    _savedCursorStyle = _currentStyle;
  }

  void restoreCursor() {
    _cursorX = _savedCursorX.clamp(0, cols - 1);
    final targetY = viewportStart + _savedCursorY.clamp(0, visibleRows - 1);
    _ensureRowExists(targetY);
    _cursorY = targetY;
    _currentStyle = _savedCursorStyle;
  }

  void enterAlternateScreen({bool clear = true}) {
    if (_isAlternateScreen) {
      if (clear) {
        clearViewport();
        _cursorX = 0;
        _cursorY = 0;
      }
      return;
    }
    _savedMainRows = _rows.map((r) => List<TerminalCell>.from(r)).toList();
    _savedMainCursorX = _cursorX;
    _savedMainCursorY = _cursorY;
    _savedMainStyle = _currentStyle;

    _isAlternateScreen = true;
    _scrollTopOffset = 0;
    _scrollBottomOffset = null;
    _rows.clear();
    for (int i = 0; i < visibleRows; i++) {
      _rows.add(_blankRow());
    }
    _cursorX = 0;
    _cursorY = 0;
    _currentStyle = const TerminalStyle();
  }

  void exitAlternateScreen() {
    if (!_isAlternateScreen) return;
    _isAlternateScreen = false;
    _scrollTopOffset = 0;
    _scrollBottomOffset = null;

    _rows.clear();
    if (_savedMainRows != null && _savedMainRows!.isNotEmpty) {
      for (final r in _savedMainRows!) {
        final copy = List<TerminalCell>.from(r);
        if (copy.length < cols) {
          copy.addAll(
            List.generate(
              cols - copy.length,
              (_) => const TerminalCell(char: ' '),
            ),
          );
        } else if (copy.length > cols) {
          copy.removeRange(cols, copy.length);
        }
        _rows.add(copy);
      }
    } else {
      _ensureRowExists(0);
    }
    _savedMainRows = null;

    _cursorX = _savedMainCursorX.clamp(0, cols - 1);
    _cursorY = _savedMainCursorY.clamp(0, _rows.length - 1);
    _currentStyle = _savedMainStyle;
    _cursorVisible = true;
  }

  void setScrollRegion(int top, int bottom) {
    if (top <= 0 && bottom <= 0) {
      _scrollTopOffset = 0;
      _scrollBottomOffset = null;
      return;
    }
    final t = (top <= 0 ? 1 : top) - 1;
    final b = (bottom <= 0 ? visibleRows : bottom) - 1;
    if (t < b && t >= 0 && b < visibleRows) {
      _scrollTopOffset = t;
      _scrollBottomOffset = b;
    } else {
      _scrollTopOffset = 0;
      _scrollBottomOffset = null;
    }
    _cursorX = 0;
    _cursorY = viewportStart;
  }

  void clearScreen() {
    if (_isAlternateScreen) {
      for (int i = 0; i < _rows.length; i++) {
        _rows[i] = _blankRow(_currentStyle);
      }
      while (_rows.length < visibleRows) {
        _rows.add(_blankRow(_currentStyle));
      }
      _cursorX = 0;
      _cursorY = 0;
      return;
    }
    _rows.clear();
    _cursorX = 0;
    _cursorY = 0;
    _ensureRowExists(0);
  }

  void reset() {
    if (_isAlternateScreen) {
      exitAlternateScreen();
    }
    _scrollTopOffset = 0;
    _scrollBottomOffset = null;
    _cursorVisible = true;
    _currentStyle = const TerminalStyle();
    resetTuiModes();
    clearScreen();
  }

  void cursorHome() {
    cursorPosition(1, 1);
  }

  void cursorUp([int n = 1]) {
    final steps = n <= 0 ? 1 : n;
    _cursorY = (_cursorY - steps).clamp(viewportStart, _cursorY);
  }

  void cursorDown([int n = 1]) {
    final steps = n <= 0 ? 1 : n;
    final targetY = (_cursorY + steps).clamp(_cursorY, viewportStart + visibleRows - 1);
    _ensureRowExists(targetY);
    _cursorY = targetY;
  }

  void cursorForward([int n = 1]) {
    final steps = n <= 0 ? 1 : n;
    _cursorX = (_cursorX + steps).clamp(0, cols - 1);
  }

  void cursorBackward([int n = 1]) {
    final steps = n <= 0 ? 1 : n;
    _cursorX = (_cursorX - steps).clamp(0, cols - 1);
  }

  void cursorNextLine([int n = 1]) {
    cursorDown(n);
    _cursorX = 0;
  }

  void cursorPreviousLine([int n = 1]) {
    cursorUp(n);
    _cursorX = 0;
  }

  void setColumn(int col) {
    final c = col <= 0 ? 1 : col;
    _cursorX = (c - 1).clamp(0, cols - 1);
  }

  void setRow(int row) {
    final r = row <= 0 ? 1 : row;
    final targetY = viewportStart + (r - 1).clamp(0, visibleRows - 1);
    _ensureRowExists(targetY);
    _cursorY = targetY;
  }

  void cursorPosition(int row, int col) {
    final r = row <= 0 ? 1 : row;
    final c = col <= 0 ? 1 : col;

    final targetX = (c - 1).clamp(0, cols - 1);
    final targetY = viewportStart + (r - 1).clamp(0, visibleRows - 1);

    _ensureRowExists(targetY);
    _cursorX = targetX;
    _cursorY = targetY;
  }

  void clearLineFromCursor() {
    _ensureRowExists(_cursorY);
    final row = _rows[_cursorY];
    for (int x = _cursorX; x < cols; x++) {
      if (x < row.length) {
        row[x] = TerminalCell(char: ' ', style: _currentStyle);
      }
    }
  }

  void clearLineToCursor() {
    _ensureRowExists(_cursorY);
    final row = _rows[_cursorY];
    final limit = _cursorX.clamp(0, cols - 1);
    for (int x = 0; x <= limit; x++) {
      if (x < row.length) {
        row[x] = TerminalCell(char: ' ', style: _currentStyle);
      }
    }
  }

  void clearLine() {
    _ensureRowExists(_cursorY);
    final row = _rows[_cursorY];
    for (int x = 0; x < cols; x++) {
      if (x < row.length) {
        row[x] = TerminalCell(char: ' ', style: _currentStyle);
      }
    }
  }

  void clearScreenFromCursor() {
    clearLineFromCursor();
    final bottomRow = viewportStart + visibleRows - 1;
    for (int y = _cursorY + 1; y <= bottomRow; y++) {
      _ensureRowExists(y);
      final row = _rows[y];
      for (int x = 0; x < cols; x++) {
        row[x] = TerminalCell(char: ' ', style: _currentStyle);
      }
    }
  }

  void clearScreenToCursor() {
    for (int y = viewportStart; y < _cursorY; y++) {
      _ensureRowExists(y);
      final row = _rows[y];
      for (int x = 0; x < cols; x++) {
        row[x] = TerminalCell(char: ' ', style: _currentStyle);
      }
    }
    clearLineToCursor();
  }

  void clearViewport() {
    final bottomRow = viewportStart + visibleRows - 1;
    for (int y = viewportStart; y <= bottomRow; y++) {
      _ensureRowExists(y);
      final row = _rows[y];
      for (int x = 0; x < cols; x++) {
        row[x] = TerminalCell(char: ' ', style: _currentStyle);
      }
    }
  }

  void deleteChars([int n = 1]) {
    _ensureRowExists(_cursorY);
    final count = (n <= 0 ? 1 : n).clamp(1, cols);
    final row = _rows[_cursorY];
    final start = _cursorX.clamp(0, cols - 1);
    final removeCount = count.clamp(0, cols - start);
    row.removeRange(start, start + removeCount);
    row.addAll(
      List.generate(
        removeCount,
        (_) => TerminalCell(char: ' ', style: _currentStyle),
      ),
    );
  }

  void insertChars([int n = 1]) {
    _ensureRowExists(_cursorY);
    final count = (n <= 0 ? 1 : n).clamp(1, cols);
    final row = _rows[_cursorY];
    final start = _cursorX.clamp(0, cols - 1);
    final insertCount = count.clamp(0, cols - start);
    for (int i = 0; i < insertCount; i++) {
      row.insert(start, TerminalCell(char: ' ', style: _currentStyle));
    }
    if (row.length > cols) {
      row.removeRange(cols, row.length);
    }
  }

  void eraseChars([int n = 1]) {
    _ensureRowExists(_cursorY);
    final count = (n <= 0 ? 1 : n).clamp(1, cols);
    final row = _rows[_cursorY];
    final start = _cursorX.clamp(0, cols - 1);
    final end = (start + count).clamp(start, cols);
    for (int x = start; x < end; x++) {
      row[x] = TerminalCell(char: ' ', style: _currentStyle);
    }
  }

  void scrollUp([int n = 1]) {
    final count = n <= 0 ? 1 : n;
    final top = _effectiveScrollTop;
    final bottom = _effectiveScrollBottom;
    _ensureRowExists(bottom);
    final regionLen = (bottom - top + 1).clamp(1, visibleRows);
    final steps = count.clamp(1, regionLen);
    for (int i = 0; i < steps; i++) {
      if (top < _rows.length) {
        _rows.removeAt(top);
        _rows.insert(bottom.clamp(0, _rows.length), _blankRow(_currentStyle));
      }
    }
  }

  void scrollDown([int n = 1]) {
    final count = n <= 0 ? 1 : n;
    final top = _effectiveScrollTop;
    final bottom = _effectiveScrollBottom;
    _ensureRowExists(bottom);
    final regionLen = (bottom - top + 1).clamp(1, visibleRows);
    final steps = count.clamp(1, regionLen);
    for (int i = 0; i < steps; i++) {
      if (bottom < _rows.length) {
        _rows.removeAt(bottom);
        _rows.insert(top.clamp(0, _rows.length), _blankRow(_currentStyle));
      }
    }
  }

  void insertLines([int n = 1]) {
    final count = n <= 0 ? 1 : n;
    final top = _effectiveScrollTop;
    final bottom = _effectiveScrollBottom;
    if (_cursorY < top || _cursorY > bottom) return;
    _ensureRowExists(bottom);
    final steps = count.clamp(1, bottom - _cursorY + 1);
    for (int i = 0; i < steps; i++) {
      _rows.removeAt(bottom);
      _rows.insert(_cursorY, _blankRow(_currentStyle));
    }
    _cursorX = 0;
  }

  void deleteLines([int n = 1]) {
    final count = n <= 0 ? 1 : n;
    final top = _effectiveScrollTop;
    final bottom = _effectiveScrollBottom;
    if (_cursorY < top || _cursorY > bottom) return;
    _ensureRowExists(bottom);
    final steps = count.clamp(1, bottom - _cursorY + 1);
    for (int i = 0; i < steps; i++) {
      _rows.removeAt(_cursorY);
      _rows.insert(bottom.clamp(0, _rows.length), _blankRow(_currentStyle));
    }
    _cursorX = 0;
  }

  void reverseIndex() {
    final top = _effectiveScrollTop;
    if (_cursorY <= top) {
      scrollDown(1);
    } else {
      _cursorY--;
    }
  }

  void _lineFeed() {
    if (_isAlternateScreen || _hasCustomScrollRegion) {
      final bottom = _effectiveScrollBottom;
      if (_cursorY >= bottom) {
        scrollUp(1);
        _cursorY = bottom;
      } else {
        _cursorY++;
        _ensureRowExists(_cursorY);
      }
    } else {
      _cursorY++;
      _ensureRowExists(_cursorY);
    }
  }

  void writeChar(String char) {
    if (char == '\n') {
      _lineFeed();
      _cursorX = 0;
    } else if (char == '\r') {
      _cursorX = 0;
    } else if (char == '\b') {
      if (_cursorX > 0) {
        _cursorX--;
      }
    } else if (char == '\t') {
      int targetX = ((_cursorX + 8) ~/ 8) * 8;
      if (targetX > cols) {
        targetX = cols;
      }
      _ensureRowExists(_cursorY);
      while (_cursorX < targetX) {
        _rows[_cursorY][_cursorX] = TerminalCell(char: ' ', style: _currentStyle);
        _cursorX++;
      }
      if (_cursorX >= cols) {
        _cursorX = 0;
        _lineFeed();
      }
    } else {
      if (_cursorX >= cols) {
        _cursorX = 0;
        _lineFeed();
      }
      _ensureRowExists(_cursorY);
      _rows[_cursorY][_cursorX] = TerminalCell(char: char, style: _currentStyle);
      _cursorX++;
    }
  }

  void _ensureRowExists(int y) {
    while (_rows.length <= y) {
      _rows.add(List.generate(cols, (_) => const TerminalCell(char: ' ')));
    }
    if (_rows.length > maxRows) {
      final diff = _rows.length - maxRows;
      _rows.removeRange(0, diff);
      _cursorY = (_cursorY - diff).clamp(0, maxRows - 1);
    }
  }
}
