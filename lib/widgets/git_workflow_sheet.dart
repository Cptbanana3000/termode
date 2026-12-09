import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/native_command_service.dart';
import '../services/settings_service.dart';
import '../services/termode_git_service.dart';

/// Modal workspace for Git changes, diffs, branching, rebase/merge/cherry-pick
/// controls, stash management, and interactive multi-hunk conflict resolution.
class GitWorkflowSheet extends StatefulWidget {
  final String? workingDirectory;
  final TermodeGitService? gitService;
  final int initialTabIndex;

  const GitWorkflowSheet({
    super.key,
    this.workingDirectory,
    this.gitService,
    this.initialTabIndex = 0,
  });

  static Future<void> show(
    BuildContext context, {
    String? workingDirectory,
    TermodeGitService? gitService,
    int initialTabIndex = 0,
  }) {
    return showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (context) => GitWorkflowSheet(
        workingDirectory: workingDirectory,
        gitService: gitService,
        initialTabIndex: initialTabIndex,
      ),
    );
  }

  @override
  State<GitWorkflowSheet> createState() => _GitWorkflowSheetState();
}

class _GitWorkflowSheetState extends State<GitWorkflowSheet>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  late final TermodeGitService _git;

  TermodeGitStatusSnapshot _status = TermodeGitStatusSnapshot.notRepo;
  List<TermodeGitCommitEntry> _commits = const [];
  List<TermodeGitStashEntry> _stashes = const [];
  List<String> _tags = const [];

  bool _loading = true;
  bool _busy = false;
  bool _amendMode = false;
  String? _bannerMessage;
  bool _bannerIsError = false;

  // Diff viewer state
  String? _expandedDiffPath;
  bool _expandedDiffStaged = false;
  TermodeGitDiffResult? _expandedDiffResult;

  // Commit patch preview
  String? _expandedCommitSha;
  String? _expandedCommitPatch;

  // Conflict resolver state
  String? _selectedConflictPath;
  TermodeGitConflictFile? _conflictFile;
  final Map<int, TermodeGitConflictResolution> _hunkSelections = {};

  final TextEditingController _commitController = TextEditingController();
  final TextEditingController _branchController = TextEditingController();
  final TextEditingController _stashController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _git = widget.gitService ?? TermodeGitService();
    _tabController = TabController(
      length: 4,
      vsync: this,
      initialIndex: widget.initialTabIndex.clamp(0, 3),
    );
    _refreshAll();
  }

  @override
  void dispose() {
    _tabController.dispose();
    _commitController.dispose();
    _branchController.dispose();
    _stashController.dispose();
    super.dispose();
  }

  void _showStatusBanner(String message, {bool isError = false}) {
    if (!mounted) return;
    setState(() {
      _bannerMessage = message;
      _bannerIsError = isError;
    });
  }

  Future<void> _refreshAll() async {
    setState(() => _loading = true);
    try {
      final status = await _git.getStatus(
        workingDirectory: widget.workingDirectory,
      );
      List<TermodeGitCommitEntry> commits = const [];
      List<TermodeGitStashEntry> stashes = const [];
      List<String> tags = const [];

      if (status.isRepo) {
        commits = await _git.getLog(
          limit: 25,
          workingDirectory: status.workTreePath,
        );
        stashes = await _git.listStashes(
          workingDirectory: status.workTreePath,
        );
        tags = await _git.getTags(workingDirectory: status.workTreePath);
      }

      if (!mounted) return;
      setState(() {
        _status = status;
        _commits = commits;
        _stashes = stashes;
        _tags = tags;
        _loading = false;
      });

      final conflicts = status.conflictedFiles;
      if (conflicts.isNotEmpty) {
        final targetPath = conflicts.any((f) => f.relativePath == _selectedConflictPath)
            ? _selectedConflictPath!
            : conflicts.first.relativePath;
        await _loadConflictFile(targetPath);
      } else if (mounted) {
        setState(() {
          _selectedConflictPath = null;
          _conflictFile = null;
          _hunkSelections.clear();
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      _showStatusBanner('Failed to inspect Git repo: $e', isError: true);
    }
  }

  Future<void> _loadConflictFile(String relativePath) async {
    final conflict = await _git.getConflictFile(
      relativePath,
      workingDirectory: _status.workTreePath.isNotEmpty
          ? _status.workTreePath
          : widget.workingDirectory,
    );
    if (!mounted) return;
    setState(() {
      _selectedConflictPath = relativePath;
      _conflictFile = conflict;
      _hunkSelections.clear();
    });
  }

  Future<void> _runAction(
    Future<NativeCommandResult> Function() action, {
    required String successFallback,
  }) async {
    setState(() => _busy = true);
    try {
      final res = await action();
      final out = res.stdout.trim();
      final err = res.stderr.trim();
      final msg = res.exitCode == 0
          ? (out.isNotEmpty ? out : successFallback)
          : (err.isNotEmpty ? err : out);
      _showStatusBanner(msg, isError: res.exitCode != 0);
      await _refreshAll();
    } catch (e) {
      _showStatusBanner('Git operation failed: $e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggleDiff(TermodeGitFileEntry entry, bool staged) async {
    if (_expandedDiffPath == entry.relativePath &&
        _expandedDiffStaged == staged) {
      setState(() {
        _expandedDiffPath = null;
        _expandedDiffResult = null;
      });
      return;
    }
    final diff = await _git.getDiff(
      relativePath: entry.relativePath,
      staged: staged,
      workingDirectory: _status.workTreePath,
    );
    if (!mounted) return;
    setState(() {
      _expandedDiffPath = entry.relativePath;
      _expandedDiffStaged = staged;
      _expandedDiffResult = diff;
    });
  }

  Future<void> _commitChanges() async {
    final msg = _commitController.text.trim();
    if (msg.isEmpty) {
      _showStatusBanner('Enter a commit message first.', isError: true);
      return;
    }
    await _runAction(
      () => _amendMode
          ? _git.amendCommit(msg, workingDirectory: _status.workTreePath)
          : _git.commit(msg, workingDirectory: _status.workTreePath),
      successFallback: _amendMode ? 'Commit amended.' : 'Committed staged changes.',
    );
    if (!_bannerIsError) {
      _commitController.clear();
    }
  }

  Future<void> _remoteAction(String kind) async {
    setState(() => _busy = true);
    try {
      final cwd = _status.workTreePath;
      final res = switch (kind) {
        'push' => await _git.push(workingDirectory: cwd),
        'pull' => await _git.pull(workingDirectory: cwd),
        _ => await _git.fetch(workingDirectory: cwd),
      };
      _showStatusBanner(res.message, isError: !res.success);
      await _refreshAll();
    } catch (e) {
      _showStatusBanner('Remote $kind failed: $e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveConflictResolution() async {
    final file = _conflictFile;
    final relPath = _selectedConflictPath;
    if (file == null || relPath == null) return;
    final unresolved = file.hunks
        .where((h) => !_hunkSelections.containsKey(h.index))
        .length;
    if (unresolved > 0) {
      _showStatusBanner(
        '$unresolved conflict hunk(s) still unresolved in $relPath.',
        isError: true,
      );
      return;
    }
    await _runAction(
      () => _git.resolveConflictFile(
        relativePath: relPath,
        selections: Map<int, TermodeGitConflictResolution>.from(
          _hunkSelections,
        ),
        stageAfter: true,
        workingDirectory: _status.workTreePath,
      ),
      successFallback: 'Resolved & staged $relPath.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final accent = SettingsService().primaryColor;

    return Dialog(
      backgroundColor: const Color(0xFF18181B),
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 740, maxHeight: 720),
        child: Column(
          children: [
            _buildHeader(accent),
            if (_bannerMessage != null) _buildBanner(),
            if (_status.isRepo &&
                _status.operationState != TermodeGitOperationState.clean)
              _buildOperationBanner(accent),
            TabBar(
              controller: _tabController,
              indicatorColor: accent,
              labelColor: accent,
              unselectedLabelColor: Colors.white60,
              labelStyle: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
              tabs: [
                Tab(text: 'Changes (${_status.files.length})'),
                Tab(text: 'Conflicts (${_status.conflictedFiles.length})'),
                Tab(text: 'Branches (${_status.branches.length})'),
                Tab(text: 'History (${_stashes.length})'),
              ],
            ),
            const Divider(height: 1, color: Color(0xFF27272A)),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : !_status.isRepo
                      ? _buildNotRepoView()
                      : TabBarView(
                          controller: _tabController,
                          children: [
                            _buildChangesTab(accent),
                            _buildConflictsTab(accent),
                            _buildBranchesTab(accent),
                            _buildHistoryStashTab(accent),
                          ],
                        ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(Color accent) {
    final branchLabel = _status.isRepo ? (_status.branchName ?? 'HEAD') : 'no repo';
    final aheadBehind = _status.isRepo && (_status.ahead > 0 || _status.behind > 0)
        ? ' ↑${_status.ahead} ↓${_status.behind}'
        : '';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
      child: Row(
        children: [
          Icon(Icons.alt_route, color: accent, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Git Workflows & Conflicts',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  '$branchLabel$aheadBehind • ${_status.isRepo ? _status.workTreePath : 'Open a Git repository'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white54,
                    fontFamily: 'monospace',
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          if (_busy)
            const Padding(
              padding: EdgeInsets.only(right: 8),
              child: SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          IconButton(
            tooltip: 'Refresh',
            onPressed: _busy ? null : _refreshAll,
            icon: const Icon(Icons.refresh, color: Colors.white70, size: 20),
          ),
          IconButton(
            tooltip: 'Close',
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close, color: Colors.white70, size: 20),
          ),
        ],
      ),
    );
  }

  Widget _buildBanner() {
    final color = _bannerIsError ? Colors.redAccent : const Color(0xFF5AF78E);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        border: Border(
          top: BorderSide(color: color.withValues(alpha: 0.35)),
          bottom: BorderSide(color: color.withValues(alpha: 0.35)),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              _bannerMessage ?? '',
              style: TextStyle(
                color: color,
                fontFamily: 'monospace',
                fontSize: 11,
              ),
            ),
          ),
          InkWell(
            onTap: () => setState(() => _bannerMessage = null),
            child: Icon(Icons.close, size: 15, color: color),
          ),
        ],
      ),
    );
  }

  Widget _buildOperationBanner(Color accent) {
    final conflictCount = _status.conflictedFiles.length;
    final opColor = conflictCount > 0 ? Colors.amber : accent;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      color: const Color(0xFF0C0C0C),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: opColor.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: opColor.withValues(alpha: 0.4)),
            ),
            child: Text(
              _status.operationLabel.toUpperCase(),
              style: TextStyle(
                color: opColor,
                fontFamily: 'monospace',
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          Text(
            conflictCount > 0
                ? '$conflictCount conflicted file(s)'
                : 'Ready to continue',
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
          if (conflictCount > 0)
            OutlinedButton(
              onPressed: () => _tabController.animateTo(1),
              child: const Text('Resolve Conflicts', style: TextStyle(fontSize: 11)),
            ),
          OutlinedButton(
            onPressed: _busy || conflictCount > 0
                ? null
                : () => _runAction(
                      () => _git.continueCurrentOperation(
                        workingDirectory: _status.workTreePath,
                      ),
                      successFallback: 'Operation continued.',
                    ),
            child: const Text('Continue', style: TextStyle(fontSize: 11)),
          ),
          if (_status.operationState == TermodeGitOperationState.rebasing)
            OutlinedButton(
              onPressed: _busy
                  ? null
                  : () => _runAction(
                        () => _git.skipRebase(
                          workingDirectory: _status.workTreePath,
                        ),
                        successFallback: 'Skipped rebase step.',
                      ),
              child: const Text('Skip', style: TextStyle(fontSize: 11)),
            ),
          OutlinedButton(
            onPressed: _busy
                ? null
                : () => _runAction(
                      () => _git.abortCurrentOperation(
                        workingDirectory: _status.workTreePath,
                      ),
                      successFallback: 'Operation aborted.',
                    ),
            child: const Text(
              'Abort',
              style: TextStyle(fontSize: 11, color: Colors.redAccent),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNotRepoView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.folder_off_outlined, color: Colors.white38, size: 36),
            const SizedBox(height: 12),
            const Text(
              'Current working directory is not a Git repository.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white70, fontSize: 14),
            ),
            const SizedBox(height: 6),
            Text(
              'cd into a Git repository or run git init to use staging, diffing, rebase, and conflict resolution.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white.withValues(alpha: 0.5), fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildChangesTab(Color accent) {
    final conflicts = _status.conflictedFiles;
    final staged = _status.stagedFiles;
    final unstaged = _status.unstagedFiles;

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        if (conflicts.isNotEmpty) ...[
          _sectionHeader('CONFLICTS (${conflicts.length})', Colors.amber),
          for (final entry in conflicts)
            _buildFileRow(entry, accent, isConflicted: true),
          const SizedBox(height: 12),
        ],
        _sectionHeader(
          'STAGED (${staged.length})',
          accent,
          actionLabel: staged.isNotEmpty ? 'Unstage All' : null,
          onAction: staged.isEmpty
              ? null
              : () => _runAction(
                    () => _git.unstageAll(workingDirectory: _status.workTreePath),
                    successFallback: 'Unstaged all files.',
                  ),
        ),
        if (staged.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
            child: Text(
              'No staged changes.',
              style: TextStyle(color: Colors.white38, fontSize: 12),
            ),
          )
        else
          for (final entry in staged)
            _buildFileRow(entry, accent, stagedSection: true),
        const SizedBox(height: 12),
        _sectionHeader(
          'WORKING TREE (${unstaged.length})',
          Colors.white70,
          actionLabel: unstaged.isNotEmpty ? 'Stage All' : null,
          onAction: unstaged.isEmpty
              ? null
              : () => _runAction(
                    () => _git.stageAll(workingDirectory: _status.workTreePath),
                    successFallback: 'Staged all changes.',
                  ),
        ),
        if (unstaged.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
            child: Text(
              'Working tree clean.',
              style: TextStyle(color: Colors.white38, fontSize: 12),
            ),
          )
        else
          for (final entry in unstaged)
            _buildFileRow(entry, accent, stagedSection: false),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFF0C0C0C),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _commitController,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                maxLines: 2,
                decoration: const InputDecoration(
                  hintText: 'Commit message...',
                  hintStyle: TextStyle(color: Colors.white38),
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilterChip(
                    label: const Text('Amend', style: TextStyle(fontSize: 11)),
                    selected: _amendMode,
                    onSelected: (v) => setState(() => _amendMode = v),
                  ),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: accent,
                      foregroundColor: Colors.black,
                    ),
                    onPressed: _busy ? null : _commitChanges,
                    icon: const Icon(Icons.check, size: 16),
                    label: Text(_amendMode ? 'Amend' : 'Commit'),
                  ),
                  OutlinedButton(
                    onPressed: _busy ? null : () => _remoteAction('pull'),
                    child: const Text('Pull'),
                  ),
                  OutlinedButton(
                    onPressed: _busy ? null : () => _remoteAction('push'),
                    child: const Text('Push'),
                  ),
                  OutlinedButton(
                    onPressed: _busy ? null : () => _remoteAction('fetch'),
                    child: const Text('Fetch'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _sectionHeader(
    String title,
    Color color, {
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            title,
            style: TextStyle(
              color: color,
              fontFamily: 'monospace',
              fontSize: 11,
              fontWeight: FontWeight.bold,
              letterSpacing: 0.8,
            ),
          ),
          if (actionLabel != null && onAction != null)
            TextButton(
              onPressed: _busy ? null : onAction,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(actionLabel, style: const TextStyle(fontSize: 11)),
            ),
        ],
      ),
    );
  }

  Widget _buildFileRow(
    TermodeGitFileEntry entry,
    Color accent, {
    bool isConflicted = false,
    bool stagedSection = false,
  }) {
    final badge = isConflicted
        ? 'U'
        : stagedSection
            ? entry.indexStatus
            : (entry.kind == TermodeGitFileKind.untracked
                ? '?'
                : entry.workTreeStatus);
    final badgeColor = isConflicted
        ? Colors.amber
        : (stagedSection ? accent : Colors.white70);
    final diffOpen = _expandedDiffPath == entry.relativePath &&
        _expandedDiffStaged == stagedSection;

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF0C0C0C),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              children: [
                Container(
                  width: 22,
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  decoration: BoxDecoration(
                    color: badgeColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    badge,
                    style: TextStyle(
                      color: badgeColor,
                      fontFamily: 'monospace',
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    entry.relativePath,
                    style: const TextStyle(
                      color: Colors.white,
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                ),
                if (isConflicted)
                  TextButton(
                    onPressed: () {
                      _tabController.animateTo(1);
                      _loadConflictFile(entry.relativePath);
                    },
                    child: const Text('Resolve', style: TextStyle(fontSize: 11)),
                  )
                else ...[
                  IconButton(
                    tooltip: 'Toggle Diff',
                    icon: Icon(
                      diffOpen ? Icons.expand_less : Icons.difference_outlined,
                      size: 18,
                      color: Colors.white70,
                    ),
                    onPressed: () => _toggleDiff(entry, stagedSection),
                  ),
                  if (stagedSection)
                    IconButton(
                      tooltip: 'Unstage',
                      icon: const Icon(Icons.remove_circle_outline, size: 18, color: Colors.white70),
                      onPressed: () => _runAction(
                        () => _git.unstage(
                          [entry.relativePath],
                          workingDirectory: _status.workTreePath,
                        ),
                        successFallback: 'Unstaged ${entry.relativePath}.',
                      ),
                    )
                  else ...[
                    IconButton(
                      tooltip: 'Stage',
                      icon: Icon(Icons.add_circle_outline, size: 18, color: accent),
                      onPressed: () => _runAction(
                        () => _git.stage(
                          [entry.relativePath],
                          workingDirectory: _status.workTreePath,
                        ),
                        successFallback: 'Staged ${entry.relativePath}.',
                      ),
                    ),
                    IconButton(
                      tooltip: 'Discard',
                      icon: const Icon(Icons.undo, size: 18, color: Colors.redAccent),
                      onPressed: () => _runAction(
                        () => _git.discardChanges(
                          entry.relativePath,
                          isUntracked: entry.kind == TermodeGitFileKind.untracked,
                          workingDirectory: _status.workTreePath,
                        ),
                        successFallback: 'Discarded ${entry.relativePath}.',
                      ),
                    ),
                  ],
                ],
              ],
            ),
          ),
          if (diffOpen && _expandedDiffResult != null) _buildInlineDiff(_expandedDiffResult!),
        ],
      ),
    );
  }

  Widget _buildInlineDiff(TermodeGitDiffResult diff) {
    final text = diff.patch.trim().isNotEmpty
        ? diff.patch
        : (diff.newText ?? diff.message ?? 'No diff output.');
    final lines = text.split('\n');
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: const BoxDecoration(
        color: Color(0xFF09090B),
        border: Border(top: BorderSide(color: Color(0xFF27272A))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final line in lines.take(80))
            Text(
              line,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 11,
                color: line.startsWith('+') && !line.startsWith('+++')
                    ? const Color(0xFF5AF78E)
                    : line.startsWith('-') && !line.startsWith('---')
                        ? Colors.redAccent
                        : line.startsWith('@@')
                            ? Colors.cyanAccent
                            : Colors.white70,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildConflictsTab(Color accent) {
    final conflicts = _status.conflictedFiles;
    if (conflicts.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.verified_outlined, color: accent, size: 36),
              const SizedBox(height: 12),
              const Text(
                'No merge conflicts detected.',
                style: TextStyle(color: Colors.white, fontSize: 14),
              ),
              const SizedBox(height: 4),
              const Text(
                'Conflicts from merge, rebase, or cherry-pick will appear here for interactive hunk-by-hunk resolution.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white54, fontSize: 12),
              ),
            ],
          ),
        ),
      );
    }

    final file = _conflictFile;
    final selectedPath = _selectedConflictPath ?? conflicts.first.relativePath;

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final entry in conflicts)
              ChoiceChip(
                label: Text(
                  entry.relativePath,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                ),
                selected: entry.relativePath == selectedPath,
                onSelected: (_) => _loadConflictFile(entry.relativePath),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (file == null)
          const Center(child: CircularProgressIndicator())
        else if (file.isBinary || !file.hasConflictMarkers)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF0C0C0C),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.amber.withValues(alpha: 0.4)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  file.errorMessage ??
                      'No inline conflict markers found in $selectedPath.',
                  style: const TextStyle(color: Colors.white70, fontSize: 13),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  children: [
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: Colors.black,
                      ),
                      onPressed: _busy
                          ? null
                          : () => _runAction(
                                () => _git.resolveConflictWholeFile(
                                  relativePath: selectedPath,
                                  acceptOurs: true,
                                  workingDirectory: _status.workTreePath,
                                ),
                                successFallback: 'Accepted Current (Ours) for $selectedPath.',
                              ),
                      child: const Text('Accept Current (Ours)'),
                    ),
                    OutlinedButton(
                      onPressed: _busy
                          ? null
                          : () => _runAction(
                                () => _git.resolveConflictWholeFile(
                                  relativePath: selectedPath,
                                  acceptOurs: false,
                                  workingDirectory: _status.workTreePath,
                                ),
                                successFallback: 'Accepted Incoming (Theirs) for $selectedPath.',
                              ),
                      child: const Text('Accept Incoming (Theirs)'),
                    ),
                  ],
                ),
              ],
            ),
          )
        else ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton(
                onPressed: () {
                  setState(() {
                    for (final h in file.hunks) {
                      _hunkSelections[h.index] = TermodeGitConflictResolution.ours;
                    }
                  });
                },
                child: const Text('Accept All Ours', style: TextStyle(fontSize: 12)),
              ),
              OutlinedButton(
                onPressed: () {
                  setState(() {
                    for (final h in file.hunks) {
                      _hunkSelections[h.index] = TermodeGitConflictResolution.theirs;
                    }
                  });
                },
                child: const Text('Accept All Theirs', style: TextStyle(fontSize: 12)),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: accent,
                  foregroundColor: Colors.black,
                ),
                onPressed: _busy ? null : _saveConflictResolution,
                icon: const Icon(Icons.check, size: 16),
                label: const Text('Save & Stage'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          for (final hunk in file.hunks) _buildConflictHunkCard(hunk, accent),
        ],
      ],
    );
  }

  Widget _buildConflictHunkCard(TermodeGitConflictHunk hunk, Color accent) {
    final chosen = _hunkSelections[hunk.index];
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF0C0C0C),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: chosen != null
              ? accent.withValues(alpha: 0.45)
              : Colors.amber.withValues(alpha: 0.4),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Conflict #${hunk.index + 1} (lines ${hunk.startLine + 1}-${hunk.endLine + 1})',
                style: const TextStyle(
                  color: Colors.white,
                  fontFamily: 'monospace',
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
              Text(
                chosen == null ? 'UNRESOLVED' : chosen.name.toUpperCase(),
                style: TextStyle(
                  color: chosen == null ? Colors.amber : accent,
                  fontFamily: 'monospace',
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _conflictPane(
            label: 'CURRENT (${hunk.oursLabel})',
            text: hunk.oursText,
            borderColor: accent.withValues(alpha: 0.45),
            labelColor: accent,
          ),
          if (hunk.hasBase) ...[
            const SizedBox(height: 6),
            _conflictPane(
              label: 'BASE (${hunk.baseLabel})',
              text: hunk.baseText,
              borderColor: Colors.white24,
              labelColor: Colors.white60,
            ),
          ],
          const SizedBox(height: 6),
          _conflictPane(
            label: 'INCOMING (${hunk.theirsLabel})',
            text: hunk.theirsText,
            borderColor: Colors.cyanAccent.withValues(alpha: 0.45),
            labelColor: Colors.cyanAccent,
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _resolutionButton(
                hunk.index,
                TermodeGitConflictResolution.ours,
                'Accept Current',
                accent,
              ),
              _resolutionButton(
                hunk.index,
                TermodeGitConflictResolution.theirs,
                'Accept Incoming',
                Colors.cyanAccent,
              ),
              _resolutionButton(
                hunk.index,
                TermodeGitConflictResolution.both,
                'Accept Both',
                Colors.white,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _conflictPane({
    required String label,
    required String text,
    required Color borderColor,
    required Color labelColor,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: const Color(0xFF18181B),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              color: labelColor,
              fontFamily: 'monospace',
              fontSize: 10,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            text.isEmpty ? '<empty>' : text,
            style: const TextStyle(
              color: Colors.white,
              fontFamily: 'monospace',
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }

  Widget _resolutionButton(
    int hunkIndex,
    TermodeGitConflictResolution resolution,
    String label,
    Color activeColor,
  ) {
    final selected = _hunkSelections[hunkIndex] == resolution;
    return OutlinedButton(
      style: OutlinedButton.styleFrom(
        backgroundColor:
            selected ? activeColor.withValues(alpha: 0.18) : Colors.transparent,
        side: BorderSide(
          color: selected ? activeColor : Colors.white24,
        ),
      ),
      onPressed: () {
        setState(() => _hunkSelections[hunkIndex] = resolution);
      },
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          color: selected ? activeColor : Colors.white70,
        ),
      ),
    );
  }

  Widget _buildBranchesTab(Color accent) {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _branchController,
                style: const TextStyle(
                  color: Colors.white,
                  fontFamily: 'monospace',
                  fontSize: 13,
                ),
                decoration: const InputDecoration(
                  hintText: 'feature/new-branch',
                  hintStyle: TextStyle(color: Colors.white38),
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: 8),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: accent,
                foregroundColor: Colors.black,
              ),
              onPressed: _busy
                  ? null
                  : () async {
                      final name = _branchController.text.trim();
                      if (name.isEmpty) return;
                      await _runAction(
                        () => _git.createBranch(
                          name,
                          checkout: true,
                          workingDirectory: _status.workTreePath,
                        ),
                        successFallback: 'Created and checked out $name.',
                      );
                      if (!_bannerIsError) _branchController.clear();
                    },
              child: const Text('New Branch'),
            ),
          ],
        ),
        const SizedBox(height: 14),
        _sectionHeader('LOCAL BRANCHES', accent),
        for (final branch in _status.branches)
          Container(
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0xFF0C0C0C),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: branch.isCurrent
                    ? accent.withValues(alpha: 0.45)
                    : Colors.white.withValues(alpha: 0.10),
              ),
            ),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Icon(
                  branch.isCurrent ? Icons.check_circle : Icons.call_split,
                  size: 16,
                  color: branch.isCurrent ? accent : Colors.white54,
                ),
                Text(
                  branch.name,
                  style: TextStyle(
                    color: Colors.white,
                    fontFamily: 'monospace',
                    fontSize: 13,
                    fontWeight: branch.isCurrent ? FontWeight.bold : FontWeight.normal,
                  ),
                ),
                if (!branch.isCurrent) ...[
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => _runAction(
                              () => _git.checkout(
                                branch.name,
                                workingDirectory: _status.workTreePath,
                              ),
                              successFallback: 'Checked out ${branch.name}.',
                            ),
                    child: const Text('Checkout', style: TextStyle(fontSize: 11)),
                  ),
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => _runAction(
                              () => _git.merge(
                                branch.name,
                                workingDirectory: _status.workTreePath,
                              ),
                              successFallback: 'Merged ${branch.name}.',
                            ),
                    child: const Text('Merge', style: TextStyle(fontSize: 11)),
                  ),
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => _runAction(
                              () => _git.rebase(
                                branch.name,
                                workingDirectory: _status.workTreePath,
                              ),
                              successFallback: 'Rebased onto ${branch.name}.',
                            ),
                    child: const Text('Rebase onto', style: TextStyle(fontSize: 11)),
                  ),
                  IconButton(
                    tooltip: 'Delete Branch',
                    icon: const Icon(Icons.delete_outline, size: 18, color: Colors.redAccent),
                    onPressed: _busy
                        ? null
                        : () => _runAction(
                              () => _git.deleteBranch(
                                branch.name,
                                workingDirectory: _status.workTreePath,
                              ),
                              successFallback: 'Deleted ${branch.name}.',
                            ),
                  ),
                ],
              ],
            ),
          ),
        if (_tags.isNotEmpty) ...[
          const SizedBox(height: 14),
          _sectionHeader('TAGS (${_tags.length})', Colors.white70),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final tag in _tags.take(20))
                Chip(
                  backgroundColor: const Color(0xFF0C0C0C),
                  label: Text(
                    tag,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontFamily: 'monospace',
                      fontSize: 11,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildHistoryStashTab(Color accent) {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        _sectionHeader('STASH STACK (${_stashes.length})', accent),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _stashController,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: const InputDecoration(
                  hintText: 'Optional stash message...',
                  hintStyle: TextStyle(color: Colors.white38),
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: 8),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: accent,
                foregroundColor: Colors.black,
              ),
              onPressed: _busy
                  ? null
                  : () async {
                      final msg = _stashController.text.trim();
                      await _runAction(
                        () => _git.stashPush(
                          message: msg.isEmpty ? null : msg,
                          includeUntracked: true,
                          workingDirectory: _status.workTreePath,
                        ),
                        successFallback: 'Saved working tree to stash.',
                      );
                      if (!_bannerIsError) _stashController.clear();
                    },
              child: const Text('Push Stash'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (_stashes.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
            child: Text(
              'No stash entries.',
              style: TextStyle(color: Colors.white38, fontSize: 12),
            ),
          )
        else
          for (final stash in _stashes)
            Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFF0C0C0C),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
              ),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    stash.ref,
                    style: TextStyle(
                      color: accent,
                      fontFamily: 'monospace',
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    stash.message,
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => _runAction(
                              () => _git.stashPop(
                                index: stash.index,
                                workingDirectory: _status.workTreePath,
                              ),
                              successFallback: 'Popped ${stash.ref}.',
                            ),
                    child: const Text('Pop', style: TextStyle(fontSize: 11)),
                  ),
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => _runAction(
                              () => _git.stashApply(
                                index: stash.index,
                                workingDirectory: _status.workTreePath,
                              ),
                              successFallback: 'Applied ${stash.ref}.',
                            ),
                    child: const Text('Apply', style: TextStyle(fontSize: 11)),
                  ),
                  IconButton(
                    tooltip: 'Drop Stash',
                    icon: const Icon(Icons.delete_outline, size: 17, color: Colors.redAccent),
                    onPressed: _busy
                        ? null
                        : () => _runAction(
                              () => _git.stashDrop(
                                index: stash.index,
                                workingDirectory: _status.workTreePath,
                              ),
                              successFallback: 'Dropped ${stash.ref}.',
                            ),
                  ),
                ],
              ),
            ),
        const SizedBox(height: 16),
        _sectionHeader('COMMIT HISTORY', Colors.white70),
        for (final commit in _commits)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFF0C0C0C),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      commit.shortSha,
                      style: TextStyle(
                        color: accent,
                        fontFamily: 'monospace',
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        commit.subject,
                        style: const TextStyle(color: Colors.white, fontSize: 13),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '${commit.authorName} • ${commit.relativeDate}',
                  style: const TextStyle(color: Colors.white54, fontSize: 11),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    OutlinedButton(
                      onPressed: () async {
                        if (_expandedCommitSha == commit.sha) {
                          setState(() {
                            _expandedCommitSha = null;
                            _expandedCommitPatch = null;
                          });
                          return;
                        }
                        final patch = await _git.getCommitDiff(
                          commit.sha,
                          workingDirectory: _status.workTreePath,
                        );
                        if (!mounted) return;
                        setState(() {
                          _expandedCommitSha = commit.sha;
                          _expandedCommitPatch = patch;
                        });
                      },
                      child: const Text('Patch', style: TextStyle(fontSize: 11)),
                    ),
                    OutlinedButton(
                      onPressed: _busy
                          ? null
                          : () => _runAction(
                                () => _git.cherryPick(
                                  commit.sha,
                                  workingDirectory: _status.workTreePath,
                                ),
                                successFallback: 'Cherry-picked ${commit.shortSha}.',
                              ),
                      child: const Text('Cherry-pick', style: TextStyle(fontSize: 11)),
                    ),
                    OutlinedButton(
                      onPressed: _busy
                          ? null
                          : () => _runAction(
                                () => _git.revertCommit(
                                  commit.sha,
                                  workingDirectory: _status.workTreePath,
                                ),
                                successFallback: 'Reverted ${commit.shortSha}.',
                              ),
                      child: const Text('Revert', style: TextStyle(fontSize: 11)),
                    ),
                    IconButton(
                      tooltip: 'Copy SHA',
                      icon: const Icon(Icons.copy, size: 15, color: Colors.white54),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: commit.sha));
                        _showStatusBanner('Copied ${commit.shortSha} to clipboard.');
                      },
                    ),
                  ],
                ),
                if (_expandedCommitSha == commit.sha && _expandedCommitPatch != null)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(top: 8),
                    padding: const EdgeInsets.all(8),
                    color: const Color(0xFF09090B),
                    child: Text(
                      _expandedCommitPatch!.split('\n').take(40).join('\n'),
                      style: const TextStyle(
                        color: Colors.white70,
                        fontFamily: 'monospace',
                        fontSize: 11,
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
