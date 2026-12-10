import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:termode/termode.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late Directory projectDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('calypso_integration_test_');
    projectDir = Directory('${tempDir.path}/home/projects/test-project');
    projectDir.createSync(recursive: true);

    RuntimeBootstrapService().overrideBaseDir = tempDir;
    await RuntimeBootstrapService().init();

    // Mock method channel for real PTY calls
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.termode/native_shell'),
          (MethodCall methodCall) async {
            if (methodCall.method == 'realPtyStart' ||
                methodCall.method == 'realPtySend' ||
                methodCall.method == 'realPtySendRaw' ||
                methodCall.method == 'realPtySendCtrlC' ||
                methodCall.method == 'realPtySendCtrlD') {
              return true;
            }
            if (methodCall.method == 'realPtyGetCwd') {
              return projectDir.path;
            }
            if (methodCall.method == 'getPaths') {
              return {
                'home': '${tempDir.path}/home',
                'usr': '${tempDir.path}/usr',
              };
            }
            return null;
          },
        );
  });

  tearDown(() async {
    RuntimeBootstrapService().overrideBaseDir = null;
    PythonEnvironmentService.pythonExecutorForTesting = null;
    RuntimeBinaryPackageService.nodeExecutorForTesting = null;
    RuntimeBinaryPackageService.gitExecutorForTesting = null;
    RuntimeBinaryPackageService.pipExecutorForTesting = null;
    if (await tempDir.exists()) {
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    }
  });

  group('Milestone v0.80: TermodeEngine Headless Bridge Tests', () {
    test('TermodeEngine initializes and exposes all runtime services', () async {
      final engine = TermodeEngine.instance;
      await engine.initialize(baseDir: tempDir);
      expect(engine.isInitialized, isTrue);

      // Verify all runtime accessors
      expect(engine.python, isNotNull);
      expect(engine.pip, isNotNull);
      expect(engine.osint, isNotNull);
      expect(engine.devServers, isNotNull);
      expect(engine.localhost, isNotNull);
      expect(engine.workspaces, isNotNull);
      expect(engine.npm, isNotNull);
      expect(engine.stacks, isNotNull);
      expect(engine.packages, isNotNull);
      expect(engine.files, isNotNull);
      expect(engine.portMonitor, isNotNull);
      expect(engine.gitRemote, isNotNull);
      expect(engine.gitCredentials, isNotNull);
      expect(engine.ssh, isNotNull);
      expect(engine.sessions, isNotNull);
      expect(engine.activeSession, isNotNull);
    });

    test('TermodeEngine diagnostics aggregates runtimes and servers', () async {
      final engine = TermodeEngine.instance;
      await engine.initialize(baseDir: tempDir);

      final diag = await engine.diagnostics(workingDirectory: projectDir.path);
      expect(diag['milestone'], equals('v0.68'));
      expect(
        diag['engineMilestone'],
        anyOf([
          equals('v0.80'),
          equals('v0.81'),
          equals('v0.82'),
          equals('v0.83'),
          equals('v0.86'),
          equals('v0.89'),
          equals('v0.90'),
          equals('v0.91'),
          equals('v0.92'),
          equals('v0.93'),
          equals('v0.94'),
          equals('v0.95'),
          equals('v0.96'),
          equals('v0.97'),
          equals('v0.98'),
          equals('v0.99'),
          equals('v1.0.0'),
          equals('v1.1.0'),
        ]),
      );
      expect(diag['engine'], contains('Termode'));
      expect(diag['initialized'], isTrue);

      final runtimes = diag['runtimes'] as Map<String, dynamic>;
      expect(runtimes.containsKey('git'), isTrue);
      expect(runtimes.containsKey('node'), isTrue);
      expect(runtimes.containsKey('npm'), isTrue);
      expect(runtimes.containsKey('python'), isTrue);
      expect(runtimes.containsKey('pip'), isTrue);
      expect(runtimes.containsKey('osint'), isTrue);

      final servers = diag['servers'] as Map<String, dynamic>;
      expect(servers.containsKey('activeDevServers'), isTrue);
    });

    test('TermodeEngine execute and executeStream yield command results', () async {
      final engine = TermodeEngine.instance;
      await engine.initialize(baseDir: tempDir);

      final result = await engine.execute(
        'guide',
        workingDirectory: projectDir.path,
      );
      expect(result.isError, isFalse);
      expect(result.output, contains('Termode User Guide'));

      final streamResult = await engine.executeStream(
        'guide dx',
        workingDirectory: projectDir.path,
      ).first;
      expect(streamResult, contains('Android'));
    });

    test('TermodeEngine direct headless execution hooks work with test executors', () async {
      final engine = TermodeEngine.instance;
      await engine.initialize(baseDir: tempDir);

      // Test Python execution hook
      PythonEnvironmentService.pythonExecutorForTesting = (args, {workingDirectory}) async {
        return NativeCommandResult(
          stdout: 'Python 3.14.6 test output: ${args.join(" ")}',
          stderr: '',
          exitCode: 0,
        );
      };

      final pyResult = await engine.runPython(['-c', 'print("hello")']);
      expect(pyResult.exitCode, equals(0));
      expect(pyResult.stdout, contains('Python 3.14.6'));

      // Test Node execution hook
      RuntimeBinaryPackageService.nodeExecutorForTesting = (args, {workingDirectory}) async {
        return NativeCommandResult(
          stdout: 'v24.18.0 test: ${args.join(" ")}',
          stderr: '',
          exitCode: 0,
        );
      };

      final nodeResult = await engine.runNode(['-v']);
      expect(nodeResult.exitCode, equals(0));
      expect(nodeResult.stdout, contains('v24.18.0'));

      // Test Git execution hook
      RuntimeBinaryPackageService.gitExecutorForTesting = (args, {workingDirectory}) async {
        return NativeCommandResult(
          stdout: 'git version 2.44.0.test',
          stderr: '',
          exitCode: 0,
        );
      };

      final gitResult = await engine.runGit(['--version']);
      expect(gitResult.exitCode, equals(0));
      expect(gitResult.stdout, contains('git version 2.44.0'));

      // Test Pip execution hook
      RuntimeBinaryPackageService.pipExecutorForTesting = (args, {workingDirectory}) async {
        return NativeCommandResult(
          stdout: 'pip 26.2.1 test: ${args.join(" ")}',
          stderr: '',
          exitCode: 0,
        );
      };

      final pipResult = await engine.runPip(['--version']);
      expect(pipResult.exitCode, equals(0));
      expect(pipResult.stdout, contains('pip 26.2.1'));
    });
  });

  group('Milestone v0.80: TermodeTerminalController & Embeddable Widget Tests', () {
    test('TermodeTerminalController executes commands and manages sessions', () async {
      final controller = TermodeTerminalController();
      expect(controller.activeSession, isNotNull);
      expect(controller.lines, isNotNull);

      // Programmatic directory change
      controller.setWorkingDirectory(projectDir.path);
      expect(
        controller.activeSession.preferredWorkingDirectory,
        equals(projectDir.path),
      );

      // Programmatic execution
      await controller.execute('guide');
      expect(controller.lines.any((l) => l.text.contains('Termode User Guide')), isTrue);

      // Clear transcript
      controller.clear();
      expect(controller.lines.isEmpty, isTrue);

      // Test signals
      expect(() => controller.sendCtrlC(), returnsNormally);
      expect(() => controller.sendCtrlD(), returnsNormally);
      expect(() => controller.requestFocus(), returnsNormally);
    });

    testWidgets('TermodeEmbeddableTerminal renders with custom theme and controller', (tester) async {
      final controller = TermodeTerminalController();
      String? lastExecutedCommand;
      String? lastExecutedOutput;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 400,
              width: 600,
              child: TermodeEmbeddableTerminal(
                controller: controller,
                initialWorkingDirectory: projectDir.path,
                showTabs: true,
                showExtraKeyboardRow: true,
                theme: const TerminalThemeData(
                  backgroundColor: Color(0xFF101010),
                  textColor: Color(0xFFEEEEEE),
                  primaryColor: Color(0xFF00FF66),
                  fontFamily: 'monospace',
                  fontSize: 12.0,
                ),
                onCommandExecuted: (cmd, out) {
                  lastExecutedCommand = cmd;
                  lastExecutedOutput = out;
                },
              ),
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Verify widget tree contains TerminalView and ExtraKeyboardRow
      expect(find.byType(TermodeEmbeddableTerminal), findsOneWidget);
      expect(find.byType(ExtraKeyboardRow), findsOneWidget);

      // Verify theme background container
      final containerFinder = find.byType(Container).first;
      final container = tester.widget<Container>(containerFinder);
      expect(container.color, equals(const Color(0xFF101010)));

      // Execute command via controller
      await controller.execute('guide');
      await tester.pumpAndSettle();

      expect(controller.lines.any((l) => l.text.contains('Termode User Guide')), isTrue);
      expect(lastExecutedCommand, isNotNull);
      expect(lastExecutedOutput, isNotNull);
    });
  });

  group('Milestone v0.89: Embeddable Bridge Parity (CWD, OSC Title, Raw Mode & Tabs)', () {
    test('TermodeTerminalController exposes sessions, raw mode, cwd, and title state', () async {
      TerminalSessionService().clearMemoryStateForTesting();
      final controller = TermodeTerminalController();
      controller.setWorkingDirectory(projectDir.path);
      expect(controller.workingDirectory, equals(projectDir.path));
      expect(controller.isRawMode, isFalse);
      expect(controller.isAlternateScreen, isFalse);
      expect(controller.sessions.length, equals(1));
      expect(controller.activeSessionIndex, equals(0));

      controller.toggleRawMode();
      expect(controller.isRawMode, isTrue);
      controller.toggleRawMode();
      expect(controller.isRawMode, isFalse);

      final secondDir = Directory('${tempDir.path}/home/projects/second-project')
        ..createSync(recursive: true);
      final created = controller.createSession(
        name: 'Bridge Tab 2',
        workingDirectory: secondDir.path,
      );
      expect(controller.sessions.length, equals(2));
      expect(controller.activeSessionIndex, equals(1));
      expect(created.activeWorkingDirectory, equals(secondDir.path));
      expect(TermodeEngine.instance.activeWorkingDirectory, equals(secondDir.path));

      controller.closeSession(1);
      expect(controller.sessions.length, equals(1));
      expect(controller.activeSessionIndex, equals(0));

      TerminalSessionService().setRealPtyActive(controller.activeSession.id, true);
      final synced = await controller.syncWorkingDirectory();
      expect(synced, equals(projectDir.path));
      expect(TermodeEngine.instance.activeWorkingDirectory, equals(projectDir.path));
    });

    testWidgets('TermodeEmbeddableTerminal fires cwd/title callbacks and supports tab completion', (tester) async {
      TerminalSessionService().clearMemoryStateForTesting();
      final controller = TermodeTerminalController();
      final cwdEvents = <String>[];
      final titleEvents = <String>[];

      final secondDir = Directory('${tempDir.path}/home/projects/app-two')
        ..createSync(recursive: true);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 450,
              width: 800,
              child: TermodeEmbeddableTerminal(
                controller: controller,
                initialWorkingDirectory: projectDir.path,
                showTabs: true,
                showExtraKeyboardRow: true,
                onWorkingDirectoryChanged: cwdEvents.add,
                onTitleChanged: titleEvents.add,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tab bar renders cwd basename subtitle
      expect(find.textContaining('test-project'), findsOneWidget);

      // Simulate OSC 0 window title update and cwd change
      controller.activeSession.ansiParser.writeChunk('\u001B]0;python repl\u0007');
      controller.setWorkingDirectory(secondDir.path);
      await tester.pumpAndSettle();

      expect(titleEvents, contains('python repl'));
      expect(cwdEvents, contains(secondDir.path));
      expect(find.textContaining('python repl'), findsOneWidget);

      // Verify TAB completion works in embedded ExtraKeyboardRow
      final textField = tester.widget<TextField>(find.byType(TextField));
      textField.controller!.text = 'welc';
      await tester.tap(find.text('TAB'));
      await tester.pump();
      expect(textField.controller!.text, equals('welcome '));
    });
  });
}
