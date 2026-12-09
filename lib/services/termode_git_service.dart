import 'dart:async';
import 'dart:io';

import 'package:termode/services/git_remote_transport_service.dart';
import 'package:termode/services/native_command_service.dart';
import 'package:termode/services/runtime_binary_package_service.dart';
import 'package:termode/services/terminal_session_service.dart';

enum TermodeGitFileKind {
  staged,
  modified,
  untracked,
  deleted,
  renamed,
  conflicted,
  copied,
  unknown,
}

class TermodeGitFileEntry {
  final String relativePath;
  final String absolutePath;
  final TermodeGitFileKind kind;
  final bool hasStagedChanges;
  final bool hasUnstagedChanges;
  final String indexStatus;
  final String workTreeStatus;

  const TermodeGitFileEntry({
    required this.relativePath,
    required this.absolutePath,
    required this.kind,
    required this.hasStagedChanges,
    required this.hasUnstagedChanges,
    required this.indexStatus,
    required this.workTreeStatus,
  });

  bool get canStage => hasUnstagedChanges && kind != TermodeGitFileKind.conflicted;
  bool get canUnstage => hasStagedChanges && kind != TermodeGitFileKind.conflicted;
}

enum TermodeGitOperationState {
  clean,
  merging,
  rebasing,
  cherryPicking,
  reverting,
}

enum TermodeGitConflictResolution {
  ours,
  theirs,
  both,
  custom,
}

class TermodeGitConflictHunk {
  final int index;
  final String oursLabel;
  final String baseLabel;
  final String theirsLabel;
  final List<String> oursLines;
  final List<String> baseLines;
  final List<String> theirsLines;
  final int startLine;
  final int endLine;

  const TermodeGitConflictHunk({
    required this.index,
    required this.oursLabel,
    this.baseLabel = '',
    required this.theirsLabel,
    required this.oursLines,
    this.baseLines = const [],
    required this.theirsLines,
    required this.startLine,
    required this.endLine,
  });

  String get oursText => oursLines.join('\n');
  String get baseText => baseLines.join('\n');
  String get theirsText => theirsLines.join('\n');
  bool get hasBase => baseLines.isNotEmpty || baseLabel.isNotEmpty;
}

class TermodeGitConflictFile {
  final String relativePath;
  final String absolutePath;
  final String rawContent;
  final List<TermodeGitConflictHunk> hunks;
  final bool isBinary;
  final String? errorMessage;

  const TermodeGitConflictFile({
    required this.relativePath,
    required this.absolutePath,
    required this.rawContent,
    required this.hunks,
    this.isBinary = false,
    this.errorMessage,
  });

  bool get hasConflictMarkers => hunks.isNotEmpty;
}

class TermodeGitCommitEntry {
  final String sha;
  final String shortSha;
  final String authorName;
  final String authorEmail;
  final String relativeDate;
  final String subject;
  final List<String> parents;
  final List<String> refs;

  const TermodeGitCommitEntry({
    required this.sha,
    required this.shortSha,
    required this.authorName,
    required this.authorEmail,
    required this.relativeDate,
    required this.subject,
    this.parents = const [],
    this.refs = const [],
  });
}

class TermodeGitStashEntry {
  final int index;
  final String ref;
  final String branch;
  final String message;

  const TermodeGitStashEntry({
    required this.index,
    required this.ref,
    required this.branch,
    required this.message,
  });
}

class TermodeGitBranch {
  final String name;
  final bool isCurrent;

  const TermodeGitBranch({
    required this.name,
    this.isCurrent = false,
  });
}

class TermodeGitStatusSnapshot {
  final bool isRepo;
  final String repoPath;
  final String workTreePath;
  final String? branchName;
  final List<TermodeGitBranch> branches;
  final List<TermodeGitFileEntry> files;
  final Map<String, String> remotes;
  final String? upstream;
  final int ahead;
  final int behind;
  final bool isClean;
  final TermodeGitOperationState operationState;
  final int rebaseStep;
  final int rebaseTotal;

  const TermodeGitStatusSnapshot({
    required this.isRepo,
    this.repoPath = '',
    this.workTreePath = '',
    this.branchName,
    this.branches = const [],
    this.files = const [],
    this.remotes = const {},
    this.upstream,
    this.ahead = 0,
    this.behind = 0,
    this.isClean = true,
    this.operationState = TermodeGitOperationState.clean,
    this.rebaseStep = 0,
    this.rebaseTotal = 0,
  });

  List<TermodeGitFileEntry> get conflictedFiles =>
      files.where((f) => f.kind == TermodeGitFileKind.conflicted).toList();

  List<TermodeGitFileEntry> get stagedFiles =>
      files.where((f) => f.hasStagedChanges && f.kind != TermodeGitFileKind.conflicted).toList();

  List<TermodeGitFileEntry> get unstagedFiles =>
      files.where((f) => f.hasUnstagedChanges && f.kind != TermodeGitFileKind.conflicted).toList();

  bool get hasConflicts => conflictedFiles.isNotEmpty;

  String get operationLabel {
    switch (operationState) {
      case TermodeGitOperationState.clean:
        return 'Clean';
      case TermodeGitOperationState.merging:
        return 'Merging';
      case TermodeGitOperationState.rebasing:
        return rebaseTotal > 0
            ? 'Rebasing ($rebaseStep/$rebaseTotal)'
            : 'Rebasing';
      case TermodeGitOperationState.cherryPicking:
        return 'Cherry-picking';
      case TermodeGitOperationState.reverting:
        return 'Reverting';
    }
  }

  static const notRepo = TermodeGitStatusSnapshot(isRepo: false);
}

class TermodeGitDiffResult {
  final bool isSupported;
  final bool isBinary;
  final String relativePath;
  final String patch;
  final String? oldText;
  final String? newText;
  final String? message;

  const TermodeGitDiffResult({
    required this.isSupported,
    required this.isBinary,
    required this.relativePath,
    required this.patch,
    this.oldText,
    this.newText,
    this.message,
  });

  bool get hasTextPair => oldText != null || newText != null;
}

/// Service exposing structured, programmatic Git operations for Termode and embedding IDEs (Calypso IDE).
class TermodeGitService {
  static final TermodeGitService _instance = TermodeGitService._internal();
  factory TermodeGitService() => _instance;
  TermodeGitService._internal();

  final RuntimeBinaryPackageService _pkg = RuntimeBinaryPackageService();
  final GitRemoteTransportService _remote = GitRemoteTransportService();

  Future<NativeCommandResult> _run(List<String> args, {String? workingDirectory}) async {
    return _pkg.runGit(args, workingDirectory: workingDirectory);
  }

  /// Resolves the effective working directory.
  String _resolveCwd(String? dir) {
    if (dir != null && dir.isNotEmpty) return dir;
    final session = TerminalSessionService().activeSession;
    return session.preferredWorkingDirectory ?? Directory.current.path;
  }

  /// Checks if the target directory is inside an active Git work tree.
  Future<bool> isInsideWorkTree({String? workingDirectory}) async {
    final cwd = _resolveCwd(workingDirectory);
    final res = await _run(['rev-parse', '--is-inside-work-tree'], workingDirectory: cwd);
    return res.exitCode == 0 && res.stdout.trim() == 'true';
  }

  /// Gets the top-level root directory of the Git repository.
  Future<String?> getRepoRoot({String? workingDirectory}) async {
    final cwd = _resolveCwd(workingDirectory);
    final res = await _run(['rev-parse', '--show-toplevel'], workingDirectory: cwd);
    return res.exitCode == 0 ? res.stdout.trim() : null;
  }

  /// Returns full structured status snapshot for the repository.
  Future<TermodeGitStatusSnapshot> getStatus({String? workingDirectory}) async {
    final cwd = _resolveCwd(workingDirectory);
    final inside = await isInsideWorkTree(workingDirectory: cwd);
    if (!inside) {
      return TermodeGitStatusSnapshot.notRepo;
    }

    final toplevel = (await getRepoRoot(workingDirectory: cwd)) ?? cwd;
    final gitDirRes = await _run(['rev-parse', '--git-dir'], workingDirectory: toplevel);
    final gitDir = gitDirRes.exitCode == 0 ? gitDirRes.stdout.trim() : '$toplevel/.git';

    // Query status in machine-readable porcelain format with branch details
    final statusRes = await _run(['status', '--porcelain=v1', '-b', '-u'], workingDirectory: toplevel);
    final lines = statusRes.stdout.split('\n');

    String? branchName;
    String? upstream;
    int ahead = 0;
    int behind = 0;
    final files = <TermodeGitFileEntry>[];

    for (final rawLine in lines) {
      if (rawLine.trim().isEmpty) continue;

      if (rawLine.startsWith('## ')) {
        final bLine = rawLine.substring(3).trim();
        if (bLine.startsWith('Initial commit on ') || bLine.startsWith('No commits yet on ')) {
          branchName = bLine.split(' ').last;
        } else {
          final branchPart = bLine.split(' ')[0];
          if (branchPart.contains('...')) {
            final parts = branchPart.split('...');
            branchName = parts[0];
            upstream = parts.length > 1 ? parts[1] : null;
          } else {
            branchName = branchPart;
          }

          final aheadMatch = RegExp(r'ahead (\d+)').firstMatch(bLine);
          if (aheadMatch != null) ahead = int.tryParse(aheadMatch.group(1) ?? '0') ?? 0;

          final behindMatch = RegExp(r'behind (\d+)').firstMatch(bLine);
          if (behindMatch != null) behind = int.tryParse(behindMatch.group(1) ?? '0') ?? 0;
        }
        continue;
      }

      if (rawLine.length < 3) continue;
      final x = rawLine[0];
      final y = rawLine[1];
      var relPath = rawLine.substring(3).trim();
      if (relPath.contains(' -> ')) {
        relPath = relPath.split(' -> ').last.trim();
      }
      if (relPath.startsWith('"') && relPath.endsWith('"')) {
        relPath = relPath.substring(1, relPath.length - 1);
      }

      final absPath = '$toplevel/$relPath';
      final hasStaged = x != ' ' && x != '?';
      final hasUnstaged = y != ' ' && y != '?';

      TermodeGitFileKind kind;
      if (x == '?' && y == '?') {
        kind = TermodeGitFileKind.untracked;
      } else if (x == 'U' || y == 'U' || (x == 'A' && y == 'A') || (x == 'D' && y == 'D')) {
        kind = TermodeGitFileKind.conflicted;
      } else if (x == 'D' || y == 'D') {
        kind = TermodeGitFileKind.deleted;
      } else if (x == 'R' || y == 'R') {
        kind = TermodeGitFileKind.renamed;
      } else if (x == 'C' || y == 'C') {
        kind = TermodeGitFileKind.copied;
      } else if (x == 'M' || y == 'M') {
        kind = TermodeGitFileKind.modified;
      } else if (x == 'A') {
        kind = TermodeGitFileKind.staged;
      } else {
        kind = TermodeGitFileKind.unknown;
      }

      files.add(
        TermodeGitFileEntry(
          relativePath: relPath,
          absolutePath: absPath,
          kind: kind,
          hasStagedChanges: hasStaged,
          hasUnstagedChanges: hasUnstaged || kind == TermodeGitFileKind.untracked,
          indexStatus: x,
          workTreeStatus: y,
        ),
      );
    }

    final branches = await getBranches(workingDirectory: toplevel);
    final remotes = await _remote.listRemotes(workingDirectory: toplevel);
    final resolvedGitDir = gitDir.startsWith('/') || RegExp(r'^[A-Za-z]:[/\\]').hasMatch(gitDir)
        ? gitDir
        : '$toplevel/$gitDir';
    final opInfo = _detectOperationState(resolvedGitDir);

    return TermodeGitStatusSnapshot(
      isRepo: true,
      repoPath: gitDir,
      workTreePath: toplevel,
      branchName: branchName ?? (branches.where((b) => b.isCurrent).firstOrNull?.name ?? 'main'),
      branches: branches,
      files: files,
      remotes: remotes,
      upstream: upstream,
      ahead: ahead,
      behind: behind,
      isClean: files.isEmpty && opInfo.state == TermodeGitOperationState.clean,
      operationState: opInfo.state,
      rebaseStep: opInfo.step,
      rebaseTotal: opInfo.total,
    );
  }

  ({TermodeGitOperationState state, int step, int total}) _detectOperationState(
    String resolvedGitDir,
  ) {
    final rebaseMerge = Directory('$resolvedGitDir/rebase-merge');
    final rebaseApply = Directory('$resolvedGitDir/rebase-apply');
    if (rebaseMerge.existsSync() || rebaseApply.existsSync()) {
      final activeDir = rebaseMerge.existsSync() ? rebaseMerge : rebaseApply;
      int step = 0;
      int total = 0;
      try {
        final msgNum = File('${activeDir.path}/msgnum');
        final endFile = File('${activeDir.path}/end');
        if (msgNum.existsSync()) {
          step = int.tryParse(msgNum.readAsStringSync().trim()) ?? 0;
        }
        if (endFile.existsSync()) {
          total = int.tryParse(endFile.readAsStringSync().trim()) ?? 0;
        }
      } catch (_) {}
      return (state: TermodeGitOperationState.rebasing, step: step, total: total);
    }
    if (File('$resolvedGitDir/MERGE_HEAD').existsSync()) {
      return (state: TermodeGitOperationState.merging, step: 0, total: 0);
    }
    if (File('$resolvedGitDir/CHERRY_PICK_HEAD').existsSync()) {
      return (state: TermodeGitOperationState.cherryPicking, step: 0, total: 0);
    }
    if (File('$resolvedGitDir/REVERT_HEAD').existsSync()) {
      return (state: TermodeGitOperationState.reverting, step: 0, total: 0);
    }
    return (state: TermodeGitOperationState.clean, step: 0, total: 0);
  }

  /// Lists all local branches.
  Future<List<TermodeGitBranch>> getBranches({String? workingDirectory}) async {
    final cwd = _resolveCwd(workingDirectory);
    final res = await _run(['branch', '--list', '--no-color'], workingDirectory: cwd);
    if (res.exitCode != 0) return [];

    final list = <TermodeGitBranch>[];
    for (final line in res.stdout.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      final isCurrent = line.startsWith('* ');
      final name = isCurrent ? line.substring(2).trim() : trimmed;
      list.add(TermodeGitBranch(name: name, isCurrent: isCurrent));
    }
    return list;
  }

  /// Retrieves the current branch name.
  Future<String?> getCurrentBranch({String? workingDirectory}) async {
    final cwd = _resolveCwd(workingDirectory);
    final res = await _run(['rev-parse', '--abbrev-ref', 'HEAD'], workingDirectory: cwd);
    return res.exitCode == 0 && res.stdout.trim().isNotEmpty ? res.stdout.trim() : null;
  }

  /// Fetches diff for a file (or entire repo) comparing working tree to HEAD, or staged changes.
  Future<TermodeGitDiffResult> getDiff({
    required String relativePath,
    String? workingDirectory,
    String? commitSha,
    bool staged = false,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    final toplevel = (await getRepoRoot(workingDirectory: cwd)) ?? cwd;
    final file = File('$toplevel/$relativePath');

    // Get old/base content
    String? oldText;
    final showArgs = <String>['show'];
    if (commitSha != null && commitSha.isNotEmpty) {
      showArgs.add('$commitSha:$relativePath');
    } else if (staged) {
      showArgs.add('HEAD:$relativePath');
    } else {
      showArgs.add(':$relativePath');
    }

    final oldRes = await _run(showArgs, workingDirectory: toplevel);
    if (oldRes.exitCode == 0) {
      oldText = oldRes.stdout;
    }

    // Get new content
    String? newText;
    if (staged) {
      final stagedRes = await _run(['show', ':$relativePath'], workingDirectory: toplevel);
      if (stagedRes.exitCode == 0) newText = stagedRes.stdout;
    } else if (await file.exists()) {
      try {
        newText = await file.readAsString();
      } catch (_) {
        return TermodeGitDiffResult(
          isSupported: true,
          isBinary: true,
          relativePath: relativePath,
          patch: '',
          message: 'Binary file differences cannot be displayed as text.',
        );
      }
    }

    // Generate patch
    final diffArgs = <String>['diff'];
    if (staged) {
      diffArgs.add('--staged');
    }
    if (commitSha != null && commitSha.isNotEmpty) {
      diffArgs.add('$commitSha^..$commitSha');
    }
    diffArgs.addAll(['--', relativePath]);

    final diffRes = await _run(diffArgs, workingDirectory: toplevel);
    final patch = diffRes.stdout;

    return TermodeGitDiffResult(
      isSupported: true,
      isBinary: false,
      relativePath: relativePath,
      patch: patch,
      oldText: oldText,
      newText: newText,
    );
  }

  /// Stages specific files or all files.
  Future<NativeCommandResult> stage(List<String> paths, {String? workingDirectory}) async {
    final cwd = _resolveCwd(workingDirectory);
    if (paths.isEmpty || (paths.length == 1 && (paths.first == '.' || paths.first == '-A'))) {
      return _run(['add', '-A'], workingDirectory: cwd);
    }
    return _run(['add', '-A', '--', ...paths], workingDirectory: cwd);
  }

  /// Unstages specific files or all files.
  Future<NativeCommandResult> unstage(List<String> paths, {String? workingDirectory}) async {
    final cwd = _resolveCwd(workingDirectory);
    if (paths.isEmpty || (paths.length == 1 && paths.first == '.')) {
      return _run(['restore', '--staged', '.'], workingDirectory: cwd);
    }
    return _run(['restore', '--staged', '--', ...paths], workingDirectory: cwd);
  }

  /// Commits staged changes with a commit message.
  Future<NativeCommandResult> commit(
    String message, {
    String? workingDirectory,
    String? author,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    final args = <String>['commit', '-m', message];
    if (author != null && author.isNotEmpty) {
      args.addAll(['--author', author]);
    }
    return _run(args, workingDirectory: cwd);
  }

  /// Checks out an existing branch or creates a new one.
  Future<NativeCommandResult> checkout(
    String branch, {
    bool create = false,
    String? workingDirectory,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    final args = create ? ['checkout', '-b', branch] : ['checkout', branch];
    return _run(args, workingDirectory: cwd);
  }

  /// Pushes local commits to remote repository via Smart-HTTP.
  Future<GitRemoteResult> push({
    String remote = 'origin',
    String? branch,
    bool force = false,
    String? workingDirectory,
    void Function(String message)? onProgress,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    return _remote.push(
      remote,
      branch: branch,
      force: force,
      workingDirectory: cwd,
      onProgress: onProgress,
    );
  }

  /// Pulls remote commits and fast-forwards/updates working tree.
  Future<GitRemoteResult> pull({
    String remote = 'origin',
    String? branch,
    String? workingDirectory,
    void Function(String message)? onProgress,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    return _remote.pull(
      remote,
      branch: branch,
      workingDirectory: cwd,
      onProgress: onProgress,
    );
  }

  /// Fetches remote commits without updating working tree.
  Future<GitRemoteResult> fetch({
    String remote = 'origin',
    String? branch,
    String? workingDirectory,
    void Function(String message)? onProgress,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    return _remote.fetch(
      remote,
      branch: branch,
      workingDirectory: cwd,
      onProgress: onProgress,
    );
  }

  /// Stages all modified, deleted, and untracked changes.
  Future<NativeCommandResult> stageAll({String? workingDirectory}) {
    return stage(['-A'], workingDirectory: workingDirectory);
  }

  /// Unstages all currently staged index changes.
  Future<NativeCommandResult> unstageAll({String? workingDirectory}) {
    return unstage(['.'], workingDirectory: workingDirectory);
  }

  /// Discards unstaged working-tree edits or removes untracked files.
  Future<NativeCommandResult> discardChanges(
    String relativePath, {
    bool isUntracked = false,
    String? workingDirectory,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    if (isUntracked) {
      return _run(['clean', '-fd', '--', relativePath], workingDirectory: cwd);
    }
    return _run(['checkout', '--', relativePath], workingDirectory: cwd);
  }

  /// Amends the latest commit with currently staged changes and [message].
  Future<NativeCommandResult> amendCommit(
    String message, {
    String? workingDirectory,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    return _run(
      ['commit', '--amend', '-m', message],
      workingDirectory: cwd,
    );
  }

  /// Creates (and optionally checks out) a new local branch.
  Future<NativeCommandResult> createBranch(
    String name, {
    String? startPoint,
    bool checkout = true,
    String? workingDirectory,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    final args = checkout
        ? ['checkout', '-b', name, if (startPoint != null && startPoint.isNotEmpty) startPoint]
        : ['branch', name, if (startPoint != null && startPoint.isNotEmpty) startPoint];
    return _run(args, workingDirectory: cwd);
  }

  /// Deletes a local branch.
  Future<NativeCommandResult> deleteBranch(
    String name, {
    bool force = false,
    String? workingDirectory,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    return _run(['branch', force ? '-D' : '-d', name], workingDirectory: cwd);
  }

  /// Renames a local branch.
  Future<NativeCommandResult> renameBranch(
    String oldName,
    String newName, {
    String? workingDirectory,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    return _run(['branch', '-m', oldName, newName], workingDirectory: cwd);
  }

  /// Lists local tags sorted by newest creation date.
  Future<List<String>> getTags({String? workingDirectory}) async {
    final cwd = _resolveCwd(workingDirectory);
    final res = await _run(['tag', '--sort=-creatordate'], workingDirectory: cwd);
    if (res.exitCode != 0) return const [];
    return res.stdout
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
  }

  /// Creates a lightweight or annotated tag.
  Future<NativeCommandResult> createTag(
    String name, {
    String? message,
    String? target,
    String? workingDirectory,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    final args = <String>['tag'];
    if (message != null && message.trim().isNotEmpty) {
      args.addAll(['-a', name, '-m', message.trim()]);
    } else {
      args.add(name);
    }
    if (target != null && target.trim().isNotEmpty) {
      args.add(target.trim());
    }
    return _run(args, workingDirectory: cwd);
  }

  /// Parses recent commit history using NUL/US control delimiters for safety.
  Future<List<TermodeGitCommitEntry>> getLog({
    int limit = 30,
    String? branch,
    String? workingDirectory,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    const fieldSep = '\x1f';
    const recSep = '\x1e';
    final format = '%H$fieldSep%h$fieldSep%an$fieldSep%ae$fieldSep%ar$fieldSep%s$fieldSep%P$fieldSep%D$recSep';
    final args = <String>[
      'log',
      '-n',
      limit.clamp(1, 200).toString(),
      '--format=$format',
      if (branch != null && branch.trim().isNotEmpty) branch.trim(),
    ];
    final res = await _run(args, workingDirectory: cwd);
    if (res.exitCode != 0 || res.stdout.trim().isEmpty) {
      return const [];
    }

    final commits = <TermodeGitCommitEntry>[];
    for (final rawRec in res.stdout.split(recSep)) {
      final trimmed = rawRec.trim();
      if (trimmed.isEmpty) continue;
      final fields = trimmed.split(fieldSep);
      if (fields.length < 6) continue;
      final parentsRaw = fields.length > 6 ? fields[6].trim() : '';
      final refsRaw = fields.length > 7 ? fields[7].trim() : '';
      commits.add(
        TermodeGitCommitEntry(
          sha: fields[0].trim(),
          shortSha: fields[1].trim(),
          authorName: fields[2].trim(),
          authorEmail: fields[3].trim(),
          relativeDate: fields[4].trim(),
          subject: fields[5].trim(),
          parents: parentsRaw.isEmpty
              ? const []
              : parentsRaw.split(' ').where((p) => p.isNotEmpty).toList(),
          refs: refsRaw.isEmpty
              ? const []
              : refsRaw
                  .split(',')
                  .map((r) => r.trim())
                  .where((r) => r.isNotEmpty)
                  .toList(),
        ),
      );
    }
    return commits;
  }

  /// Fetches full patch diff for a specific commit SHA.
  Future<String> getCommitDiff(String sha, {String? workingDirectory}) async {
    final cwd = _resolveCwd(workingDirectory);
    final res = await _run(['show', '--stat', '--patch', '--no-color', sha], workingDirectory: cwd);
    return res.exitCode == 0 ? res.stdout : res.stderr;
  }

  /// Lists stash entries (`stash@{0}`, ...).
  Future<List<TermodeGitStashEntry>> listStashes({String? workingDirectory}) async {
    final cwd = _resolveCwd(workingDirectory);
    final res = await _run(['stash', 'list'], workingDirectory: cwd);
    if (res.exitCode != 0 || res.stdout.trim().isEmpty) {
      return const [];
    }
    final entries = <TermodeGitStashEntry>[];
    final pattern = RegExp(r'^stash@\{(\d+)\}:\s*(?:(?:WIP\s+)?[Oo]n\s+([^:]+):\s*)?(.*)$');
    for (final line in res.stdout.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      final match = pattern.firstMatch(trimmed);
      if (match != null) {
        final index = int.tryParse(match.group(1) ?? '0') ?? entries.length;
        final branch = (match.group(2) ?? '').trim();
        final message = (match.group(3) ?? trimmed).trim();
        entries.add(
          TermodeGitStashEntry(
            index: index,
            ref: 'stash@{$index}',
            branch: branch,
            message: message,
          ),
        );
      }
    }
    return entries;
  }

  /// Saves working-tree changes onto the Git stash stack.
  Future<NativeCommandResult> stashPush({
    String? message,
    bool includeUntracked = false,
    String? workingDirectory,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    final args = <String>[
      'stash',
      'push',
      if (includeUntracked) '-u',
      if (message != null && message.trim().isNotEmpty) ...['-m', message.trim()],
    ];
    return _run(args, workingDirectory: cwd);
  }

  /// Applies and removes a stash entry.
  Future<NativeCommandResult> stashPop({
    int index = 0,
    String? workingDirectory,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    return _run(['stash', 'pop', 'stash@{$index}'], workingDirectory: cwd);
  }

  /// Applies a stash entry without dropping it.
  Future<NativeCommandResult> stashApply({
    int index = 0,
    String? workingDirectory,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    return _run(['stash', 'apply', 'stash@{$index}'], workingDirectory: cwd);
  }

  /// Deletes a single stash entry.
  Future<NativeCommandResult> stashDrop({
    int index = 0,
    String? workingDirectory,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    return _run(['stash', 'drop', 'stash@{$index}'], workingDirectory: cwd);
  }

  /// Merges [branch] into the current branch.
  Future<NativeCommandResult> merge(
    String branch, {
    bool noFf = false,
    bool squash = false,
    String? workingDirectory,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    final args = <String>[
      'merge',
      if (noFf) '--no-ff',
      if (squash) '--squash',
      branch,
    ];
    return _run(args, workingDirectory: cwd);
  }

  /// Aborts an in-progress merge.
  Future<NativeCommandResult> abortMerge({String? workingDirectory}) async {
    final cwd = _resolveCwd(workingDirectory);
    return _run(['merge', '--abort'], workingDirectory: cwd);
  }

  /// Completes a resolved merge by committing with `--no-edit`.
  Future<NativeCommandResult> continueMerge({String? workingDirectory}) async {
    final cwd = _resolveCwd(workingDirectory);
    return _run(['commit', '--no-edit'], workingDirectory: cwd);
  }

  /// Rebases the current branch onto [upstream].
  Future<NativeCommandResult> rebase(
    String upstream, {
    String? workingDirectory,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    return _run(['rebase', upstream], workingDirectory: cwd);
  }

  /// Continues an in-progress rebase using the stored commit message.
  Future<NativeCommandResult> continueRebase({String? workingDirectory}) async {
    final cwd = _resolveCwd(workingDirectory);
    return _run(['-c', 'core.editor=true', 'rebase', '--continue'], workingDirectory: cwd);
  }

  /// Skips the current conflicting commit during an active rebase.
  Future<NativeCommandResult> skipRebase({String? workingDirectory}) async {
    final cwd = _resolveCwd(workingDirectory);
    return _run(['rebase', '--skip'], workingDirectory: cwd);
  }

  /// Aborts an active rebase and restores original HEAD.
  Future<NativeCommandResult> abortRebase({String? workingDirectory}) async {
    final cwd = _resolveCwd(workingDirectory);
    return _run(['rebase', '--abort'], workingDirectory: cwd);
  }

  /// Cherry-picks [commitSha] onto the current HEAD.
  Future<NativeCommandResult> cherryPick(
    String commitSha, {
    String? workingDirectory,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    return _run(['cherry-pick', commitSha], workingDirectory: cwd);
  }

  /// Continues an active cherry-pick after conflicts are resolved.
  Future<NativeCommandResult> continueCherryPick({String? workingDirectory}) async {
    final cwd = _resolveCwd(workingDirectory);
    return _run(
      ['-c', 'core.editor=true', 'cherry-pick', '--continue'],
      workingDirectory: cwd,
    );
  }

  /// Aborts an active cherry-pick.
  Future<NativeCommandResult> abortCherryPick({String? workingDirectory}) async {
    final cwd = _resolveCwd(workingDirectory);
    return _run(['cherry-pick', '--abort'], workingDirectory: cwd);
  }

  /// Reverts [commitSha] safely with a new inverse commit.
  Future<NativeCommandResult> revertCommit(
    String commitSha, {
    bool noCommit = false,
    String? workingDirectory,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    return _run(
      ['revert', '--no-edit', if (noCommit) '--no-commit', commitSha],
      workingDirectory: cwd,
    );
  }

  /// Continues an active revert after conflicts are resolved.
  Future<NativeCommandResult> continueRevert({String? workingDirectory}) async {
    final cwd = _resolveCwd(workingDirectory);
    return _run(['-c', 'core.editor=true', 'revert', '--continue'], workingDirectory: cwd);
  }

  /// Aborts an active revert.
  Future<NativeCommandResult> abortRevert({String? workingDirectory}) async {
    final cwd = _resolveCwd(workingDirectory);
    return _run(['revert', '--abort'], workingDirectory: cwd);
  }

  /// Aborts whichever merge/rebase/cherry-pick/revert operation is active.
  Future<NativeCommandResult> abortCurrentOperation({
    String? workingDirectory,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    final status = await getStatus(workingDirectory: cwd);
    switch (status.operationState) {
      case TermodeGitOperationState.merging:
        return abortMerge(workingDirectory: cwd);
      case TermodeGitOperationState.rebasing:
        return abortRebase(workingDirectory: cwd);
      case TermodeGitOperationState.cherryPicking:
        return abortCherryPick(workingDirectory: cwd);
      case TermodeGitOperationState.reverting:
        return abortRevert(workingDirectory: cwd);
      case TermodeGitOperationState.clean:
        return NativeCommandResult(
          stdout: 'No active merge, rebase, cherry-pick, or revert in progress.',
          stderr: '',
          exitCode: 0,
        );
    }
  }

  /// Continues whichever merge/rebase/cherry-pick/revert operation is active.
  Future<NativeCommandResult> continueCurrentOperation({
    String? workingDirectory,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    final status = await getStatus(workingDirectory: cwd);
    switch (status.operationState) {
      case TermodeGitOperationState.merging:
        return continueMerge(workingDirectory: cwd);
      case TermodeGitOperationState.rebasing:
        return continueRebase(workingDirectory: cwd);
      case TermodeGitOperationState.cherryPicking:
        return continueCherryPick(workingDirectory: cwd);
      case TermodeGitOperationState.reverting:
        return continueRevert(workingDirectory: cwd);
      case TermodeGitOperationState.clean:
        return NativeCommandResult(
          stdout: 'No active operation to continue.',
          stderr: '',
          exitCode: 0,
        );
    }
  }

  /// Resets the current branch to [ref] (`soft`, `mixed`, or `hard`).
  Future<NativeCommandResult> resetToRef(
    String ref, {
    String mode = 'mixed',
    String? workingDirectory,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    const allowed = {'soft', 'mixed', 'hard'};
    final normalized = allowed.contains(mode) ? mode : 'mixed';
    return _run(['reset', '--$normalized', ref], workingDirectory: cwd);
  }

  /// Parses conflict markers (`<<<<<<< ... ======= ... >>>>>>>` and optional
  /// diff3 `|||||||`) from [content] into structured [TermodeGitConflictHunk] items.
  static List<TermodeGitConflictHunk> parseConflictMarkers(String content) {
    final lines = content.replaceAll('\r\n', '\n').split('\n');
    final hunks = <TermodeGitConflictHunk>[];
    var i = 0;
    while (i < lines.length) {
      final line = lines[i];
      if (!line.startsWith('<<<<<<<')) {
        i++;
        continue;
      }

      final startLine = i;
      final oursLabel = line.length > 7 ? line.substring(7).trim() : 'HEAD';
      final oursLines = <String>[];
      final baseLines = <String>[];
      final theirsLines = <String>[];
      var baseLabel = '';
      var section = 0; // 0 = ours, 1 = base (diff3), 2 = theirs
      var closed = false;
      var theirsLabel = '';
      i++;

      while (i < lines.length) {
        final inner = lines[i];
        if (section == 0 && inner.startsWith('|||||||')) {
          baseLabel = inner.length > 7 ? inner.substring(7).trim() : 'base';
          section = 1;
        } else if ((section == 0 || section == 1) && inner.startsWith('=======')) {
          section = 2;
        } else if (section == 2 && inner.startsWith('>>>>>>>')) {
          theirsLabel = inner.length > 7 ? inner.substring(7).trim() : 'incoming';
          closed = true;
          break;
        } else {
          if (section == 0) {
            oursLines.add(inner);
          } else if (section == 1) {
            baseLines.add(inner);
          } else {
            theirsLines.add(inner);
          }
        }
        i++;
      }

      if (closed) {
        hunks.add(
          TermodeGitConflictHunk(
            index: hunks.length,
            oursLabel: oursLabel,
            baseLabel: baseLabel,
            theirsLabel: theirsLabel,
            oursLines: oursLines,
            baseLines: baseLines,
            theirsLines: theirsLines,
            startLine: startLine,
            endLine: i,
          ),
        );
      }
      i++;
    }
    return hunks;
  }

  /// Applies per-hunk conflict [selections] (`ours`, `theirs`, `both`, or
  /// `custom`) to [content] and returns the resolved text cleanly.
  static String resolveConflictHunks(
    String content,
    Map<int, TermodeGitConflictResolution> selections, {
    Map<int, String>? customTexts,
  }) {
    final usesCrlf = content.contains('\r\n');
    final normalized = content.replaceAll('\r\n', '\n');
    final lines = normalized.split('\n');
    final hunks = parseConflictMarkers(normalized);
    if (hunks.isEmpty) {
      return content;
    }

    final out = <String>[];
    var cursor = 0;
    for (final hunk in hunks) {
      if (hunk.startLine > cursor) {
        out.addAll(lines.sublist(cursor, hunk.startLine));
      }
      final choice = selections[hunk.index];
      if (choice == null) {
        out.addAll(lines.sublist(hunk.startLine, hunk.endLine + 1));
      } else {
        switch (choice) {
          case TermodeGitConflictResolution.ours:
            out.addAll(hunk.oursLines);
            break;
          case TermodeGitConflictResolution.theirs:
            out.addAll(hunk.theirsLines);
            break;
          case TermodeGitConflictResolution.both:
            out.addAll(hunk.oursLines);
            out.addAll(hunk.theirsLines);
            break;
          case TermodeGitConflictResolution.custom:
            final custom = customTexts?[hunk.index] ?? hunk.oursText;
            if (custom.isNotEmpty) {
              out.addAll(custom.replaceAll('\r\n', '\n').split('\n'));
            }
            break;
        }
      }
      cursor = hunk.endLine + 1;
    }
    if (cursor < lines.length) {
      out.addAll(lines.sublist(cursor));
    }

    final joined = out.join('\n');
    return usesCrlf ? joined.replaceAll('\n', '\r\n') : joined;
  }

  /// Reads a conflicted file in the repository and parses its conflict hunks.
  Future<TermodeGitConflictFile> getConflictFile(
    String relativePath, {
    String? workingDirectory,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    final toplevel = (await getRepoRoot(workingDirectory: cwd)) ?? cwd;
    final absPath = '$toplevel/$relativePath';
    final file = File(absPath);
    if (!file.existsSync()) {
      return TermodeGitConflictFile(
        relativePath: relativePath,
        absolutePath: absPath,
        rawContent: '',
        hunks: const [],
        errorMessage: 'File deleted on working tree (delete/modify conflict).',
      );
    }
    try {
      final raw = file.readAsStringSync();
      final hunks = parseConflictMarkers(raw);
      return TermodeGitConflictFile(
        relativePath: relativePath,
        absolutePath: absPath,
        rawContent: raw,
        hunks: hunks,
      );
    } catch (_) {
      return TermodeGitConflictFile(
        relativePath: relativePath,
        absolutePath: absPath,
        rawContent: '',
        hunks: const [],
        isBinary: true,
        errorMessage: 'Binary file conflict — use Accept Current (Ours) or Accept Incoming (Theirs).',
      );
    }
  }

  /// Writes resolved hunks for [relativePath] and optionally stages it with `git add`.
  Future<NativeCommandResult> resolveConflictFile({
    required String relativePath,
    required Map<int, TermodeGitConflictResolution> selections,
    Map<int, String>? customTexts,
    bool stageAfter = true,
    String? workingDirectory,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    final toplevel = (await getRepoRoot(workingDirectory: cwd)) ?? cwd;
    final conflict = await getConflictFile(relativePath, workingDirectory: toplevel);
    if (conflict.isBinary || !conflict.hasConflictMarkers) {
      return NativeCommandResult(
        stdout: '',
        stderr: conflict.errorMessage ?? 'No conflict markers found in $relativePath',
        exitCode: 1,
      );
    }

    final resolved = resolveConflictHunks(
      conflict.rawContent,
      selections,
      customTexts: customTexts,
    );
    File(conflict.absolutePath).writeAsStringSync(resolved, flush: true);

    if (parseConflictMarkers(resolved).isEmpty && stageAfter) {
      return _run(['add', '--', relativePath], workingDirectory: toplevel);
    }
    return NativeCommandResult(
      stdout: 'Updated $relativePath',
      stderr: '',
      exitCode: 0,
    );
  }

  /// Resolves a whole-file or binary/delete conflict using `--ours` or `--theirs`.
  Future<NativeCommandResult> resolveConflictWholeFile({
    required String relativePath,
    required bool acceptOurs,
    bool stageAfter = true,
    String? workingDirectory,
  }) async {
    final cwd = _resolveCwd(workingDirectory);
    final toplevel = (await getRepoRoot(workingDirectory: cwd)) ?? cwd;
    final sideFlag = acceptOurs ? '--ours' : '--theirs';
    final res = await _run(
      ['checkout', sideFlag, '--', relativePath],
      workingDirectory: toplevel,
    );
    if (res.exitCode == 0 && stageAfter) {
      return _run(['add', '--', relativePath], workingDirectory: toplevel);
    }
    if (res.exitCode != 0 && !acceptOurs) {
      // Handle delete/modify conflicts where target was removed on theirs
      final rmRes = await _run(['rm', '--', relativePath], workingDirectory: toplevel);
      if (rmRes.exitCode == 0) return rmRes;
    }
    return res;
  }
}
