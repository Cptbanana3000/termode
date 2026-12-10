import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:termode/services/command_service.dart';
import 'package:termode/services/native_command_service.dart';
import 'package:termode/services/runtime_binary_package_service.dart';
import 'package:termode/services/runtime_bootstrap_service.dart';
import 'package:termode/services/terminal_session_service.dart';
import 'package:termode/services/virtual_filesystem.dart';
import 'package:termode/termode_bridge.dart';
import 'package:termode/widgets/git_workflow_sheet.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Milestone v0.96: Advanced Git Workflows & Conflict Resolution UI', () {
    late Directory tempDir;
    late Directory repoDir;
    final gitCommands = <List<String>>[];

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('termode_v096_git_');
      repoDir = Directory('${tempDir.path}/sample_repo')
        ..createSync(recursive: true);
      Directory('${repoDir.path}/.git').createSync(recursive: true);

      RuntimeBootstrapService().overrideBaseDir = tempDir;
      await RuntimeBootstrapService().init();
      gitCommands.clear();
    });

    tearDown(() async {
      RuntimeBinaryPackageService.gitExecutorForTesting = null;
      RuntimeBootstrapService().overrideBaseDir = null;
      if (await tempDir.exists()) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    });

    test('parseConflictMarkers and resolveConflictHunks handle 2-way, diff3, and CRLF', () {
      const sample = 'line 1\r\n'
          '<<<<<<< HEAD\r\n'
          'ours A\r\n'
          '||||||| base\r\n'
          'base A\r\n'
          '=======\r\n'
          'theirs A\r\n'
          '>>>>>>> feature\r\n'
          'middle\r\n'
          '<<<<<<< HEAD\r\n'
          'ours B\r\n'
          '=======\r\n'
          'theirs B\r\n'
          '>>>>>>> feature\r\n'
          'end';

      final hunks = TermodeGitService.parseConflictMarkers(sample);
      expect(hunks, hasLength(2));
      expect(hunks[0].oursLabel, equals('HEAD'));
      expect(hunks[0].baseLabel, equals('base'));
      expect(hunks[0].baseText, equals('base A'));
      expect(hunks[0].theirsText, equals('theirs A'));
      expect(hunks[1].oursText, equals('ours B'));
      expect(hunks[1].theirsText, equals('theirs B'));

      final resolved = TermodeGitService.resolveConflictHunks(sample, {
        0: TermodeGitConflictResolution.both,
        1: TermodeGitConflictResolution.theirs,
      });

      expect(resolved, contains('\r\n'));
      expect(resolved, isNot(contains('<<<<<<<')));
      expect(resolved, isNot(contains('=======')));
      expect(resolved, isNot(contains('>>>>>>>')));
      expect(
        resolved,
        equals(
          'line 1\r\n'
          'ours A\r\n'
          'theirs A\r\n'
          'middle\r\n'
          'theirs B\r\n'
          'end',
        ),
      );
    });

    test('TermodeGitService detects merge/rebase/cherry-pick state, parses log/stash, and resolves conflicts', () async {
      File('${repoDir.path}/.git/MERGE_HEAD')
          .writeAsStringSync('0123456789abcdef0123456789abcdef01234567\n');
      final conflictedFile = File('${repoDir.path}/app.dart')
        ..writeAsStringSync(
          'const title = "header";\n'
          '<<<<<<< HEAD\n'
          'const mode = "main";\n'
          '=======\n'
          'const mode = "feature";\n'
          '>>>>>>> feature/ui\n',
        );

      RuntimeBinaryPackageService.gitExecutorForTesting =
          (args, {workingDirectory}) async {
        gitCommands.add(List<String>.from(args));
        final sub = args.isNotEmpty ? args.first : '';
        if (sub == 'rev-parse' && args.contains('--is-inside-work-tree')) {
          return NativeCommandResult(stdout: 'true\n', stderr: '', exitCode: 0);
        }
        if (sub == 'rev-parse' && args.contains('--show-toplevel')) {
          return NativeCommandResult(
              stdout: '${repoDir.path}\n', stderr: '', exitCode: 0);
        }
        if (sub == 'rev-parse' && args.contains('--git-dir')) {
          return NativeCommandResult(stdout: '.git\n', stderr: '', exitCode: 0);
        }
        if (sub == 'status') {
          return NativeCommandResult(
            stdout: '## main\n'
                'UU app.dart\n'
                'M  staged.dart\n'
                ' M modified.dart\n',
            stderr: '',
            exitCode: 0,
          );
        }
        if (sub == 'branch') {
          return NativeCommandResult(
            stdout: '* main\n  feature/ui\n',
            stderr: '',
            exitCode: 0,
          );
        }
        if (sub == 'remote') {
          return NativeCommandResult(
            stdout: 'origin\thttps://github.com/test/repo.git (fetch)\n',
            stderr: '',
            exitCode: 0,
          );
        }
        if (sub == 'log') {
          return NativeCommandResult(
            stdout:
                'abc1234567890\x1fabc1234\x1fJoel\x1fjoel@example.com\x1f2 hours ago\x1fMerge branch feature\x1fp1\x1fHEAD -> main\x1e',
            stderr: '',
            exitCode: 0,
          );
        }
        if (sub == 'stash' && args.length > 1 && args[1] == 'list') {
          return NativeCommandResult(
            stdout: 'stash@{0}: WIP on main: 1234abcd save work\n',
            stderr: '',
            exitCode: 0,
          );
        }
        if (sub == 'tag') {
          return NativeCommandResult(stdout: 'v0.96.0\n', stderr: '', exitCode: 0);
        }
        return NativeCommandResult(stdout: 'ok\n', stderr: '', exitCode: 0);
      };

      final git = TermodeGitService();
      final status = await git.getStatus(workingDirectory: repoDir.path);
      expect(status.isRepo, isTrue);
      expect(status.operationState, equals(TermodeGitOperationState.merging));
      expect(status.operationLabel, equals('Merging'));
      expect(status.conflictedFiles.map((e) => e.relativePath), equals(['app.dart']));
      expect(status.stagedFiles.map((e) => e.relativePath), equals(['staged.dart']));
      expect(status.unstagedFiles.map((e) => e.relativePath), equals(['modified.dart']));

      final log = await git.getLog(workingDirectory: repoDir.path);
      expect(log, hasLength(1));
      expect(log.first.shortSha, equals('abc1234'));
      expect(log.first.subject, equals('Merge branch feature'));

      final stashes = await git.listStashes(workingDirectory: repoDir.path);
      expect(stashes, hasLength(1));
      expect(stashes.first.ref, equals('stash@{0}'));
      expect(stashes.first.branch, equals('main'));

      final resolveRes = await git.resolveConflictFile(
        relativePath: 'app.dart',
        selections: {0: TermodeGitConflictResolution.theirs},
        workingDirectory: repoDir.path,
      );
      expect(resolveRes.exitCode, equals(0));
      expect(
        conflictedFile.readAsStringSync(),
        equals('const title = "header";\nconst mode = "feature";\n'),
      );
      expect(
        gitCommands.any((c) => c.first == 'add' && c.last == 'app.dart'),
        isTrue,
      );

      // Rebase directory detection + step parsing
      File('${repoDir.path}/.git/MERGE_HEAD').deleteSync();
      final rebaseDir = Directory('${repoDir.path}/.git/rebase-merge')
        ..createSync(recursive: true);
      File('${rebaseDir.path}/msgnum').writeAsStringSync('2\n');
      File('${rebaseDir.path}/end').writeAsStringSync('5\n');

      final rebaseStatus = await git.getStatus(workingDirectory: repoDir.path);
      expect(rebaseStatus.operationState, equals(TermodeGitOperationState.rebasing));
      expect(rebaseStatus.rebaseStep, equals(2));
      expect(rebaseStatus.rebaseTotal, equals(5));
      expect(rebaseStatus.operationLabel, equals('Rebasing (2/5)'));

      await git.abortCurrentOperation(workingDirectory: repoDir.path);
      expect(
        gitCommands.any((c) => c.length >= 2 && c[0] == 'rebase' && c[1] == '--abort'),
        isTrue,
      );
    });

    testWidgets('GitWorkflowSheet renders Conflicts banner and resolves conflict hunk interactively', (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      File('${repoDir.path}/.git/MERGE_HEAD')
          .writeAsStringSync('0123456789abcdef0123456789abcdef01234567\n');
      final conflictFile = File('${repoDir.path}/conflict.txt')
        ..writeAsStringSync(
          '<<<<<<< HEAD\n'
          'local line\n'
          '=======\n'
          'remote line\n'
          '>>>>>>> incoming\n',
        );

      RuntimeBinaryPackageService.gitExecutorForTesting =
          (args, {workingDirectory}) async {
        gitCommands.add(List<String>.from(args));
        final sub = args.isNotEmpty ? args.first : '';
        if (sub == 'rev-parse' && args.contains('--is-inside-work-tree')) {
          return NativeCommandResult(stdout: 'true\n', stderr: '', exitCode: 0);
        }
        if (sub == 'rev-parse' && args.contains('--show-toplevel')) {
          return NativeCommandResult(
              stdout: '${repoDir.path}\n', stderr: '', exitCode: 0);
        }
        if (sub == 'rev-parse' && args.contains('--git-dir')) {
          return NativeCommandResult(stdout: '.git\n', stderr: '', exitCode: 0);
        }
        if (sub == 'status') {
          final stillConflicted =
              conflictFile.readAsStringSync().contains('<<<<<<<');
          return NativeCommandResult(
            stdout: stillConflicted
                ? '## main\nUU conflict.txt\n'
                : '## main\nM  conflict.txt\n',
            stderr: '',
            exitCode: 0,
          );
        }
        if (sub == 'branch') {
          return NativeCommandResult(
            stdout: '* main\n  feature/x\n',
            stderr: '',
            exitCode: 0,
          );
        }
        if (sub == 'log') {
          return NativeCommandResult(
            stdout:
                '111122223333\x1f1111222\x1fAlice\x1falice@example.com\x1f1h ago\x1fInitial\x1f\x1f\x1e',
            stderr: '',
            exitCode: 0,
          );
        }
        return NativeCommandResult(stdout: '', stderr: '', exitCode: 0);
      };

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GitWorkflowSheet(workingDirectory: repoDir.path),
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();

      expect(find.text('MERGING'), findsOneWidget);
      expect(find.text('conflict.txt'), findsOneWidget);

      await tester.tap(find.text('Resolve').first);
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();

      expect(find.text('Conflict #1 (lines 1-5)'), findsOneWidget);
      expect(find.text('local line'), findsOneWidget);
      expect(find.text('remote line'), findsOneWidget);

      await tester.tap(find.text('Accept Incoming'));
      await tester.pumpAndSettle();
      expect(find.text('THEIRS'), findsOneWidget);

      await tester.tap(find.text('Save & Stage'));
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();

      expect(conflictFile.readAsStringSync(), equals('remote line\n'));
      expect(
        gitCommands.any((c) => c.first == 'add' && c.last == 'conflict.txt'),
        isTrue,
      );
    });

    test('CommandService git-conflicts / git-workflow-status and MainActivity allowlist work', () async {
      TerminalSessionService().activeSession.preferredWorkingDirectory =
          repoDir.path;
      File('${repoDir.path}/.git/CHERRY_PICK_HEAD')
          .writeAsStringSync('0123456789abcdef0123456789abcdef01234567\n');
      File('${repoDir.path}/a.txt').writeAsStringSync(
        '<<<<<<< HEAD\nfoo\n=======\nbar\n>>>>>>> pick\n',
      );

      RuntimeBinaryPackageService.gitExecutorForTesting =
          (args, {workingDirectory}) async {
        final sub = args.isNotEmpty ? args.first : '';
        if (sub == 'rev-parse' && args.contains('--is-inside-work-tree')) {
          return NativeCommandResult(stdout: 'true\n', stderr: '', exitCode: 0);
        }
        if (sub == 'rev-parse' && args.contains('--show-toplevel')) {
          return NativeCommandResult(
              stdout: '${repoDir.path}\n', stderr: '', exitCode: 0);
        }
        if (sub == 'rev-parse' && args.contains('--git-dir')) {
          return NativeCommandResult(stdout: '.git\n', stderr: '', exitCode: 0);
        }
        if (sub == 'status') {
          return NativeCommandResult(
            stdout: '## main\nUU a.txt\n',
            stderr: '',
            exitCode: 0,
          );
        }
        if (sub == 'branch') {
          return NativeCommandResult(stdout: '* main\n', stderr: '', exitCode: 0);
        }
        return NativeCommandResult(stdout: '', stderr: '', exitCode: 0);
      };

      final cmd = CommandService(VirtualFileSystem(), 'test_session');
      final conflictsRes = await cmd.execute('git-conflicts');
      expect(conflictsRes.isError, isFalse);
      expect(conflictsRes.output, contains('Cherry-picking'));
      expect(conflictsRes.output, contains('a.txt [UU] (1 hunk(s))'));

      final workflowRes = await cmd.execute('git-workflow-status');
      expect(workflowRes.isError, isFalse);
      expect(workflowRes.output, contains('Operation: Cherry-picking'));
      expect(workflowRes.output, contains('Conflicts: 1'));

      final kt = File(
        'android/app/src/main/kotlin/com/termode/termode/MainActivity.kt',
      ).readAsStringSync();
      for (final sub in ['rebase', 'cherry-pick', 'revert', 'merge-base', 'reflog']) {
        expect(kt, contains('"$sub"'));
      }

      final diag = await TermodeEngine().diagnostics();
      expect(
        diag['engineMilestone'],
        anyOf([startsWith('v0.9'), startsWith('v1.0')]),
      );
    });
  });
}
