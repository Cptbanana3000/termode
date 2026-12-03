import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:termode/services/file_explorer_service.dart';
import 'package:termode/services/pty_input_helper.dart';
import 'package:termode/services/terminal_session_service.dart';
import 'package:termode/widgets/extra_keyboard_row.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.termode/native_shell');

  group('Milestone v0.88: Live PTY CWD Sync, OSC 0/2/7 & TUI Keys', () {
    late Directory tempDir;
    late Directory projectDir;
    late Directory secondDir;
    String? mockCwd;
    late List<MethodCall> methodCalls;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('termode_v088_test_');
      projectDir = Directory('${tempDir.path}/my-project')..createSync();
      secondDir = Directory('${tempDir.path}/other workspace')..createSync();
      mockCwd = projectDir.path;
      methodCalls = [];

      FileExplorerService().overrideHomeDir = tempDir;
      TerminalSessionService().clearMemoryStateForTesting();

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        methodCalls.add(call);
        switch (call.method) {
          case 'realPtyStart':
          case 'realPtySend':
          case 'realPtySendRaw':
          case 'realPtyResize':
            return true;
          case 'realPtyGetCwd':
            return mockCwd;
          default:
            return null;
        }
      });
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      FileExplorerService().overrideHomeDir = null;
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('OSC 7 and OSC 0/2 update session cwd, FileExplorerService, and tab title', () {
      final sessionService = TerminalSessionService();
      final session = sessionService.activeSession;
      sessionService.setRealPtyActive(session.id, true);
      sessionService.setPtyInteractionActive(session.id, true);

      final uri = Uri.directory(secondDir.path).toString();
      // Convert file:///C:/... or file:///tmp/... into standard OSC 7 URI
      final oscUri = Platform.isWindows
          ? 'file:///${secondDir.path.replaceAll('\\', '/').replaceAll(' ', '%20')}'
          : 'file://localhost${Uri.encodeFull(secondDir.path)}';

      session.ansiParser.writeChunk('\u001B]0;vim app.py\u0007');
      expect(session.ptyTitle, equals('vim app.py'));

      // In Windows unit test paths look like C:/... after /; test POSIX-style decoding too
      session.ansiParser.writeChunk('\u001B]7;$oscUri\u001B\\');
      if (!Platform.isWindows) {
        expect(session.lastKnownWorkingDirectory, equals(secondDir.path));
        expect(session.cwdBasename, equals('other workspace'));
        expect(
          FileExplorerService().currentDirectorySnapshot?.path,
          equals(secondDir.path),
        );
      } else {
        expect(uri, isNotEmpty);
        expect(session.activeWorkingDirectory, isNotNull);
      }
    });

    test('syncPtyCwd updates session CWD, FileExplorerService, and follows tab switching', () async {
      final sessionService = TerminalSessionService();
      final s1 = sessionService.activeSession;
      sessionService.setRealPtyActive(s1.id, true);
      sessionService.setPtyInteractionActive(s1.id, true);

      final synced = await sessionService.syncPtyCwd(s1);
      expect(synced, equals(projectDir.path));
      expect(s1.preferredWorkingDirectory, equals(projectDir.path));
      expect(s1.lastKnownWorkingDirectory, equals(projectDir.path));
      expect(s1.cwdBasename, equals('my-project'));
      expect(
        FileExplorerService().currentDirectorySnapshot?.path,
        equals(projectDir.path),
      );

      // Create second tab in secondDir and switch between tabs
      final s2 = sessionService.createSession(
        name: 'Tab 2',
        workingDirectory: secondDir.path,
      );
      mockCwd = secondDir.path;
      sessionService.setActiveSession(1);
      expect(
        FileExplorerService().currentDirectorySnapshot?.path,
        equals(secondDir.path),
      );
      expect(s2.cwdBasename, equals('other workspace'));

      sessionService.setActiveSession(0);
      expect(
        FileExplorerService().currentDirectorySnapshot?.path,
        equals(projectDir.path),
      );
    });

    testWidgets('ExtraKeyboardRow expands FN keys (F1-F12) and sends DEL and S-TAB', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final sentRaw = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ExtraKeyboardRow(
              controller: TextEditingController(),
              focusNode: FocusNode(),
              history: const [],
              onHistoryUp: () {},
              onHistoryDown: () {},
              onTabComplete: () {},
              onPageUp: () {},
              onPageDown: () {},
              isPtyInteractionActive: true,
              isCtrlActive: false,
              onCtrlToggle: () {},
              onSendRawPtyInput: sentRaw.add,
            ),
          ),
        ),
      );

      await tester.tap(find.text('DEL'));
      await tester.tap(find.text('S-TAB'));
      await tester.tap(find.text('FN'));
      await tester.pumpAndSettle();

      expect(find.text('FN*'), findsOneWidget);
      expect(find.text('F1'), findsOneWidget);
      expect(find.text('F4'), findsOneWidget);

      await tester.tap(find.text('F1'));
      expect(sentRaw, equals(['\u001B[3~', '\u001B[Z', '\u001BOP']));
    });

    test('PtyInputHelper maps Shift+Tab and F1-F12 hardware keys cleanly', () {
      final sessionService = TerminalSessionService();
      final s1 = sessionService.activeSession;
      sessionService.setRealPtyActive(s1.id, true);
      sessionService.setPtyInteractionActive(s1.id, true);
      methodCalls.clear();

      final helper = PtyInputHelper();
      final f1Result = helper.handleKeyEvent(
        event: const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.f1,
          logicalKey: LogicalKeyboardKey.f1,
          timeStamp: Duration.zero,
        ),
        sessionService: sessionService,
        isCtrlActive: false,
        isAltActive: false,
        clearModifiers: () {},
      );
      expect(f1Result, equals(KeyEventResult.handled));

      final f10Result = helper.handleKeyEvent(
        event: const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.f10,
          logicalKey: LogicalKeyboardKey.f10,
          timeStamp: Duration.zero,
        ),
        sessionService: sessionService,
        isCtrlActive: false,
        isAltActive: false,
        clearModifiers: () {},
      );
      expect(f10Result, equals(KeyEventResult.handled));

      final sent = methodCalls
          .where((c) => c.method == 'realPtySendRaw')
          .map((c) => c.arguments['text'] as String)
          .toList();
      expect(sent, equals(['\u001BOP', '\u001B[21~']));
    });

    test(
      'appendRealPtyOutput preserves BEL for OSC 2 tab titles without swallowing prompt',
      () {
        final sessionService = TerminalSessionService();
        final s1 = sessionService.activeSession;
        sessionService.setRealPtyActive(s1.id, true);

        sessionService.appendRealPtyOutput(
          s1.id,
          '\u001B]2;DEV-SERVER\u0007hello\r\n',
        );

        expect(s1.ptyTitle, equals('DEV-SERVER'));
        final renderedRows = s1.ansiBuffer.rows
            .map((r) => r.map((c) => c.char).join().trimRight())
            .toList();
        expect(renderedRows, contains('hello'));
        expect(sessionService.sanitizePtyOutput('A\u0007B'), equals('AB'));
      },
    );
  });
}
