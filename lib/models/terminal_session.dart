import 'terminal_line.dart';
import 'terminal_emulator_buffer.dart';
import '../services/ansi_parser.dart';
import '../services/virtual_filesystem.dart';

class TerminalSession {
  final String id;
  String name;
  final DateTime createdAt;
  DateTime updatedAt;
  final List<TerminalLine> lines;
  final List<String> commandHistory;
  int historyIndex;
  final VirtualFileSystem vfs;
  String currentInputDraft;
  String? lastExitMessage;
  String? preferredWorkingDirectory;
  String? lastKnownWorkingDirectory;
  String? blockedPasteText;
  DateTime? lastResizeAt;
  int? lastResizeCols;
  int? lastResizeRows;
  bool lastResizeNotified;

  // Transient execution state (not serialized to JSON)
  bool isExecutingNativeCommand = false;
  bool isShellActive = false;
  bool isRealPtyActive = false;
  bool isPtyInteractionActive = false;
  bool isRawInputMode = false;
  bool isLastLinePty = false;
  bool isPtyInitializing = false;
  bool hasAttemptedAutoStart = false;
  String? lastSentPtyInput;
  String? lastSentRealPtyInput;
  String? ptyTitle;
  void Function(String title)? onPtyTitle;
  void Function(String workingDirectory)? onPtyWorkingDirectory;
  final TerminalEmulatorBuffer ansiBuffer = TerminalEmulatorBuffer();
  late final AnsiParser ansiParser = AnsiParser(
    ansiBuffer,
    onTitleChanged: (title) {
      ptyTitle = title.isEmpty ? null : title;
      onPtyTitle?.call(title);
    },
    onWorkingDirectoryChanged: (dir) {
      onPtyWorkingDirectory?.call(dir);
    },
  );

  bool get effectiveRawInput =>
      isPtyInteractionActive && (isRawInputMode || ansiBuffer.isAlternateScreen);

  String? get activeWorkingDirectory =>
      lastKnownWorkingDirectory ?? preferredWorkingDirectory;

  String? get cwdBasename {
    final cwd = activeWorkingDirectory;
    if (cwd == null || cwd.trim().isEmpty) return null;
    final trimmed = cwd.replaceAll(RegExp(r'[/\\]+$'), '');
    if (trimmed.isEmpty) return '/';
    final parts = trimmed.split(RegExp(r'[/\\]'));
    return parts.isNotEmpty && parts.last.isNotEmpty ? parts.last : trimmed;
  }

  String formatShortCwd(String? homeDir) {
    final cwd = activeWorkingDirectory;
    if (cwd == null || cwd.trim().isEmpty) return '~';
    final normCwd = cwd.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '');
    if (homeDir != null && homeDir.isNotEmpty) {
      final normHome =
          homeDir.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '');
      if (normCwd == normHome) return '~';
      if (normCwd.startsWith('$normHome/')) {
        return '~${normCwd.substring(normHome.length)}';
      }
    }
    return cwd;
  }

  TerminalSession({
    required this.id,
    required this.name,
    DateTime? createdAt,
    DateTime? updatedAt,
    required this.lines,
    required this.commandHistory,
    required this.historyIndex,
    required this.vfs,
    this.currentInputDraft = '',
    this.lastExitMessage,
    this.preferredWorkingDirectory,
    this.lastKnownWorkingDirectory,
    this.blockedPasteText,
    this.lastResizeAt,
    this.lastResizeCols,
    this.lastResizeRows,
    this.lastResizeNotified = false,
    this.isShellActive = false,
    this.isRealPtyActive = false,
    this.isPtyInteractionActive = false,
  }) : createdAt = createdAt ?? DateTime.now(),
       updatedAt = updatedAt ?? DateTime.now() {
    for (final line in lines) {
      ansiParser.write('${line.text}\n');
    }
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'createdAt': createdAt.toIso8601String(),
      'updatedAt': updatedAt.toIso8601String(),
      'lines': lines.map((line) => line.toJson()).toList(),
      'commandHistory': commandHistory,
      'historyIndex': historyIndex,
      'cwd': vfs.getAbsolutePath(),
      'vfs': vfs.toJson(),
      'currentInputDraft': currentInputDraft,
      'lastExitMessage': lastExitMessage,
      'preferredWorkingDirectory': preferredWorkingDirectory,
      'lastKnownWorkingDirectory': lastKnownWorkingDirectory,
      'lastResizeAt': lastResizeAt?.toIso8601String(),
      'lastResizeCols': lastResizeCols,
      'lastResizeRows': lastResizeRows,
      'lastResizeNotified': lastResizeNotified,
      'wasShellActive': isShellActive,
      'wasRealPtyActive': isRealPtyActive,
      'wasPtyInteractionActive': isPtyInteractionActive,
    };
  }

  factory TerminalSession.fromJson(Map<String, dynamic> json) {
    final sessionVfs = VirtualFileSystem.fromJson(
      json['vfs'] as Map<String, dynamic>,
    );
    final cwd = json['cwd'] as String? ?? '/home';
    sessionVfs.cd(cwd);
    final restoredLines = (json['lines'] as List<dynamic>? ?? [])
        .map((line) => TerminalLine.fromJson(line as Map<String, dynamic>))
        .toList();
    final hadLivePty =
        json['wasShellActive'] == true ||
        json['wasRealPtyActive'] == true ||
        json['wasPtyInteractionActive'] == true;
    if (hadLivePty &&
        (restoredLines.isEmpty ||
            restoredLines.last.text != '[previous shell session ended]')) {
      restoredLines.add(
        TerminalLine(
          text: '[previous shell session ended]',
          type: LineType.output,
        ),
      );
    }

    return TerminalSession(
      id: json['id'] as String,
      name: json['name'] as String,
      createdAt:
          DateTime.tryParse(json['createdAt']?.toString() ?? '') ??
          DateTime.now(),
      updatedAt:
          DateTime.tryParse(json['updatedAt']?.toString() ?? '') ??
          DateTime.now(),
      lines: restoredLines,
      commandHistory: List<String>.from(
        json['commandHistory'] as List<dynamic>? ?? const [],
      ),
      historyIndex: json['historyIndex'] as int? ?? -1,
      vfs: sessionVfs,
      currentInputDraft: json['currentInputDraft']?.toString() ?? '',
      lastExitMessage: json['lastExitMessage']?.toString(),
      preferredWorkingDirectory: json['preferredWorkingDirectory']?.toString(),
      lastKnownWorkingDirectory: json['lastKnownWorkingDirectory']?.toString(),
      lastResizeAt: DateTime.tryParse(json['lastResizeAt']?.toString() ?? ''),
      lastResizeCols: json['lastResizeCols'] as int?,
      lastResizeRows: json['lastResizeRows'] as int?,
      lastResizeNotified: json['lastResizeNotified'] as bool? ?? false,
    );
  }
}
