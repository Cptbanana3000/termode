import 'package:flutter/painting.dart';

/// Node in a binary split-pane layout tree for a terminal tab.
sealed class TerminalPaneNode {
  const TerminalPaneNode();

  /// Depth-first ordered list of session IDs contained in this subtree.
  List<String> get sessionIds;

  /// Whether [sessionId] exists as a leaf in this subtree.
  bool containsSession(String sessionId);

  /// Returns a tree with the leaf matching [targetSessionId] replaced by [replacement].
  TerminalPaneNode replaceLeaf(
    String targetSessionId,
    TerminalPaneNode replacement,
  );

  /// Removes [targetSessionId] from this subtree, collapsing parent splits to the
  /// surviving sibling. Returns null if this subtree itself was the removed leaf.
  TerminalPaneNode? removeLeaf(String targetSessionId);

  /// Serializes the layout node to JSON.
  Map<String, dynamic> toJson();

  /// Deserializes a layout node from JSON.
  static TerminalPaneNode fromJson(Map<String, dynamic> json) {
    final type = json['type']?.toString();
    if (type == 'split') {
      final axisStr = json['axis']?.toString() ?? 'horizontal';
      final axis = axisStr == 'vertical' ? Axis.vertical : Axis.horizontal;
      final ratio = ((json['ratio'] as num?)?.toDouble() ?? 0.5)
          .clamp(0.15, 0.85)
          .toDouble();
      return TerminalPaneSplit(
        axis: axis,
        ratio: ratio,
        first: TerminalPaneNode.fromJson(
          Map<String, dynamic>.from(json['first'] as Map),
        ),
        second: TerminalPaneNode.fromJson(
          Map<String, dynamic>.from(json['second'] as Map),
        ),
      );
    }
    return TerminalPaneLeaf(json['sessionId']?.toString() ?? '');
  }
}

/// Leaf pane bound to a single [TerminalSession] ID.
class TerminalPaneLeaf extends TerminalPaneNode {
  final String sessionId;

  const TerminalPaneLeaf(this.sessionId);

  @override
  List<String> get sessionIds => [sessionId];

  @override
  bool containsSession(String sessionId) => this.sessionId == sessionId;

  @override
  TerminalPaneNode replaceLeaf(
    String targetSessionId,
    TerminalPaneNode replacement,
  ) {
    if (sessionId == targetSessionId) return replacement;
    return this;
  }

  @override
  TerminalPaneNode? removeLeaf(String targetSessionId) {
    if (sessionId == targetSessionId) return null;
    return this;
  }

  @override
  Map<String, dynamic> toJson() => {
        'type': 'leaf',
        'sessionId': sessionId,
      };
}

/// Binary split container dividing space along [axis] according to [ratio].
///
/// [Axis.horizontal] places [first] on the left and [second] on the right.
/// [Axis.vertical] places [first] on top and [second] on the bottom.
class TerminalPaneSplit extends TerminalPaneNode {
  final Axis axis;
  double ratio;
  final TerminalPaneNode first;
  final TerminalPaneNode second;

  TerminalPaneSplit({
    required this.axis,
    double ratio = 0.5,
    required this.first,
    required this.second,
  }) : ratio = ratio.clamp(0.15, 0.85).toDouble();

  @override
  List<String> get sessionIds => [...first.sessionIds, ...second.sessionIds];

  @override
  bool containsSession(String sessionId) =>
      first.containsSession(sessionId) || second.containsSession(sessionId);

  @override
  TerminalPaneNode replaceLeaf(
    String targetSessionId,
    TerminalPaneNode replacement,
  ) {
    final nextFirst = first.replaceLeaf(targetSessionId, replacement);
    final nextSecond = second.replaceLeaf(targetSessionId, replacement);
    if (identical(nextFirst, first) && identical(nextSecond, second)) {
      return this;
    }
    return TerminalPaneSplit(
      axis: axis,
      ratio: ratio,
      first: nextFirst,
      second: nextSecond,
    );
  }

  @override
  TerminalPaneNode? removeLeaf(String targetSessionId) {
    final nextFirst = first.removeLeaf(targetSessionId);
    if (nextFirst == null) return second;
    final nextSecond = second.removeLeaf(targetSessionId);
    if (nextSecond == null) return first;
    if (identical(nextFirst, first) && identical(nextSecond, second)) {
      return this;
    }
    return TerminalPaneSplit(
      axis: axis,
      ratio: ratio,
      first: nextFirst,
      second: nextSecond,
    );
  }

  @override
  Map<String, dynamic> toJson() => {
        'type': 'split',
        'axis': axis == Axis.vertical ? 'vertical' : 'horizontal',
        'ratio': ratio,
        'first': first.toJson(),
        'second': second.toJson(),
      };
}

/// Top-level tab layout owning a [TerminalPaneNode] tree and focused pane ID.
class TerminalTabLayout {
  final String id;
  String name;
  TerminalPaneNode root;
  String focusedSessionId;

  TerminalTabLayout({
    required this.id,
    required this.name,
    required this.root,
    required this.focusedSessionId,
  });

  List<String> get sessionIds => root.sessionIds;
  bool get isSplit => root is TerminalPaneSplit;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'root': root.toJson(),
        'focusedSessionId': focusedSessionId,
      };

  factory TerminalTabLayout.fromJson(Map<String, dynamic> json) {
    final root = TerminalPaneNode.fromJson(
      Map<String, dynamic>.from(json['root'] as Map),
    );
    final ids = root.sessionIds;
    var focused = json['focusedSessionId']?.toString() ?? '';
    if (focused.isEmpty || !ids.contains(focused)) {
      focused = ids.isNotEmpty ? ids.first : '';
    }
    return TerminalTabLayout(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? 'Tab',
      root: root,
      focusedSessionId: focused,
    );
  }
}
