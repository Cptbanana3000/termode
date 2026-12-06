import 'package:flutter/foundation.dart';

/// Represents a single match range inside a terminal row.
class TerminalSearchMatch {
  final int rowIndex;
  final int startCol;
  final int endCol;

  const TerminalSearchMatch({
    required this.rowIndex,
    required this.startCol,
    required this.endCol,
  });

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is TerminalSearchMatch &&
            other.rowIndex == rowIndex &&
            other.startCol == startCol &&
            other.endCol == endCol);
  }

  @override
  int get hashCode => Object.hash(rowIndex, startCol, endCol);
}

/// Manages in-terminal scrollback search query, match indexing, and navigation.
class TerminalSearchController extends ChangeNotifier {
  bool _isOpen = false;
  String _query = '';
  bool _caseSensitive = false;
  List<TerminalSearchMatch> _matches = const [];
  int _activeMatchIndex = -1;

  bool get isOpen => _isOpen;
  String get query => _query;
  bool get caseSensitive => _caseSensitive;
  List<TerminalSearchMatch> get matches => _matches;
  int get activeMatchIndex => _activeMatchIndex;

  TerminalSearchMatch? get activeMatch {
    if (_activeMatchIndex < 0 || _activeMatchIndex >= _matches.length) {
      return null;
    }
    return _matches[_activeMatchIndex];
  }

  void open() {
    if (_isOpen) return;
    _isOpen = true;
    notifyListeners();
  }

  void close() {
    if (!_isOpen && _query.isEmpty && _matches.isEmpty) return;
    _isOpen = false;
    _query = '';
    _matches = const [];
    _activeMatchIndex = -1;
    notifyListeners();
  }

  void toggle() {
    if (_isOpen) {
      close();
    } else {
      open();
    }
  }

  void setQuery(String value) {
    if (_query == value) return;
    _query = value;
    if (value.isEmpty) {
      _matches = const [];
      _activeMatchIndex = -1;
    }
    notifyListeners();
  }

  void toggleCaseSensitive() {
    _caseSensitive = !_caseSensitive;
    notifyListeners();
  }

  /// Recomputes matches across [rowTexts] without notifying unless matches changed.
  bool updateMatchesFromRows(List<String> rowTexts) {
    if (!_isOpen || _query.isEmpty) {
      final changed = _matches.isNotEmpty || _activeMatchIndex != -1;
      _matches = const [];
      _activeMatchIndex = -1;
      return changed;
    }

    final needle = _caseSensitive ? _query : _query.toLowerCase();
    final List<TerminalSearchMatch> next = [];

    for (var rowIdx = 0; rowIdx < rowTexts.length; rowIdx++) {
      final raw = rowTexts[rowIdx];
      if (raw.isEmpty) continue;
      final haystack = _caseSensitive ? raw : raw.toLowerCase();
      var start = 0;
      while (true) {
        final idx = haystack.indexOf(needle, start);
        if (idx == -1) break;
        next.add(
          TerminalSearchMatch(
            rowIndex: rowIdx,
            startCol: idx,
            endCol: idx + needle.length,
          ),
        );
        start = idx + needle.length;
      }
    }

    final changed = !listEquals(_matches, next);
    _matches = next;
    if (next.isEmpty) {
      _activeMatchIndex = -1;
    } else if (_activeMatchIndex < 0 || _activeMatchIndex >= next.length) {
      _activeMatchIndex = next.length - 1;
    }
    return changed;
  }

  void nextMatch() {
    if (_matches.isEmpty) return;
    _activeMatchIndex = (_activeMatchIndex + 1) % _matches.length;
    notifyListeners();
  }

  void previousMatch() {
    if (_matches.isEmpty) return;
    _activeMatchIndex =
        (_activeMatchIndex - 1 + _matches.length) % _matches.length;
    notifyListeners();
  }

  /// Notifies attached listeners (such as [TerminalSearchBar]) after match counts update.
  void refreshNotifications() {
    notifyListeners();
  }
}
