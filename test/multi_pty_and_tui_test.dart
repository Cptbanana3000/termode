import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:termode/models/terminal_emulator_buffer.dart';
import 'package:termode/services/ansi_parser.dart';
import 'package:termode/services/package_manager_service.dart';
import 'package:termode/services/runtime_bootstrap_service.dart';
import 'package:termode/services/runtime_prefix_service.dart';
import 'package:termode/services/settings_service.dart';
import 'package:termode/services/terminal_session_service.dart';
import 'package:termode/widgets/terminal_view.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('com.termode/native_shell');

  group('Milestone v0.86: Multi-Session Real PTY & Interactive Runtimes', () {
    late List<MethodCall> methodCalls;
    late Directory tempDir;

    setUp(() async {
      methodCalls = [];
      tempDir = await Directory.systemTemp.createTemp('termode_v086_test_');
      RuntimeBootstrapService().overrideBaseDir = tempDir;

      final sessionService = TerminalSessionService();
      sessionService.clearMemoryStateForTesting();

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
        methodCalls.add(call);
        switch (call.method) {
          case 'realPtyStart':
          case 'realPtyResize':
          case 'realPtyStop':
          case 'realPtySend':
          case 'realPtySendRaw':
          case 'realPtySendCtrlC':
          case 'realPtySendCtrlD':
            return true;
          case 'realPtyStatus':
            return {
              'running': true,
              'pid': 4242,
              'activeCount': 2,
            };
          default:
            return null;
        }
      });
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      RuntimeBootstrapService().overrideBaseDir = null;
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('Multiple terminal sessions run real PTY concurrently and exit independently', () async {
      final sessionService = TerminalSessionService();
      final s1 = sessionService.activeSession;
      final s2 = sessionService.createSession(name: 'Tab 2');

      final started1 = await sessionService.startRealPty(s1.id, cols: 90, rows: 30);
      final started2 = await sessionService.startRealPty(s2.id, cols: 100, rows: 35);

      expect(started1, isTrue);
      expect(started2, isTrue);
      expect(s1.isRealPtyActive, isTrue);
      expect(s2.isRealPtyActive, isTrue);

      final starts = methodCalls.where((c) => c.method == 'realPtyStart').toList();
      expect(starts.length, equals(2));
      expect(starts[0].arguments['sessionId'], equals(s1.id));
      expect(starts[0].arguments['cols'], equals(90));
      expect(starts[0].arguments['rows'], equals(30));
      expect(starts[1].arguments['sessionId'], equals(s2.id));
      expect(starts[1].arguments['cols'], equals(100));
      expect(starts[1].arguments['rows'], equals(35));

      // Simulate native exit event on session 1 only
      s1.ansiBuffer.enterAlternateScreen();
      expect(s1.ansiBuffer.isAlternateScreen, isTrue);
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(
          MethodCall('realPtyExit', {'sessionId': s1.id}),
        ),
        (_) {},
      );

      expect(s1.isRealPtyActive, isFalse);
      expect(s1.isPtyInteractionActive, isFalse);
      expect(s1.ansiBuffer.isAlternateScreen, isFalse);
      expect(s2.isRealPtyActive, isTrue);
      expect(s2.isPtyInteractionActive, isTrue);
    });

    test('PTY bypasses host interception for installed node, npm, npx, and local git while keeping remote git host-routed', () async {
      final paths = await RuntimePrefixService().paths();
      final binDir = Directory(paths['bin']!)..createSync(recursive: true);
      final npmCli = File('${paths['lib']}/node_modules/npm/bin/npm-cli.js');
      npmCli.parent.createSync(recursive: true);
      npmCli.writeAsStringSync('// npm cli\n');
      File('${binDir.path}/node').writeAsStringSync('ELF');
      File('${binDir.path}/git').writeAsStringSync('ELF');

      final sessionService = TerminalSessionService();
      final s1 = sessionService.activeSession;
      await sessionService.startRealPty(s1.id);
      methodCalls.clear();

      await sessionService.executeCommand('node -v');
      await sessionService.executeCommand('npm --version');
      await sessionService.executeCommand('npx --help');
      await sessionService.executeCommand('git status');
      await sessionService.executeCommand('git -C subrepo log --oneline');
      await sessionService.executeCommand('git --version');

      final ptySent = methodCalls
          .where((c) => c.method == 'realPtySend')
          .map((c) => c.arguments['text'] as String)
          .toList();

      expect(ptySent, containsAllInOrder([
        'node -v',
        'npm --version',
        'npx --help',
        'git status',
        'git -C subrepo log --oneline',
        'git --version',
      ]));

      methodCalls.clear();

      // Remote git commands must remain host-intercepted for Smart-HTTP transport
      await sessionService.executeCommand('git clone');
      await sessionService.executeCommand('git remote');
      await sessionService.executeCommand('git fetch');
      await sessionService.executeCommand('git pull');
      await sessionService.executeCommand('git push');
      await sessionService.executeCommand('git submodule');

      final remotePtySent = methodCalls.where(
        (c) =>
            c.method == 'realPtySend' &&
            (c.arguments['text'] as String).isNotEmpty,
      );
      expect(remotePtySent, isEmpty);
    });

    test('PackageManagerService.updateShellHelpers writes W^X-compliant npm and npx shell functions', () async {
      final paths = await RuntimePrefixService().paths();
      Directory(paths['bin']!).createSync(recursive: true);
      File('${paths['bin']}/node').writeAsStringSync('ELF');
      await PackageManagerService.updateShellHelpers();
      final helperFile = File('${paths['usr']}/termode-shell-helpers.sh');
      expect(helperFile.existsSync(), isTrue);

      final content = await helperFile.readAsString();
      expect(content, contains('unset -f npm npx pip pip3'));
      expect(content, contains('npm() {'));
      expect(content, contains(r'node "$TERMODE_USR/lib/node_modules/npm/bin/npm-cli.js" "$@"'));
      expect(content, contains('npx() {'));
      expect(content, contains(r'node "$TERMODE_USR/lib/node_modules/npm/bin/npx-cli.js" "$@"'));
      expect(content, contains(r'$TERMODE_HOME/.npm-global/bin'));
      expect(content, contains(r'node \"$TERMODE_HOME/.npm-global/bin/$_tool\"'));
    });
  });

  group('Milestone v0.86: ANSI Split-Chunk Parser & Alternate Screen Buffer', () {
    List<String> plainLines(TerminalEmulatorBuffer buffer) =>
        buffer.rows.map((r) => r.map((c) => c.char).join().trimRight()).toList();

    test('writeChunk reassembles split CSI/OSC escape sequences across reads', () {
      final buffer = TerminalEmulatorBuffer(cols: 80, visibleRows: 24);
      final parser = AnsiParser(buffer);

      parser.writeChunk('Hello \u001B[');
      parser.writeChunk('38;2;255;');
      parser.writeChunk('128;0mWorld');
      parser.writeChunk('\u001B]0;My Title\u0007!');

      expect(plainLines(buffer).first, equals('Hello World!'));
      final wCell = buffer.rows[0][6];
      expect(wCell.char, equals('W'));
      expect(wCell.style.foregroundColor, equals(const Color.fromARGB(255, 255, 128, 0)));
    });

    test('Alternate screen (?1049h/l) isolates TUI frame and restores main transcript & cursor', () {
      final buffer = TerminalEmulatorBuffer(cols: 40, visibleRows: 10);
      final parser = AnsiParser(buffer);

      parser.writeChunk('main line 1\r\nmain line 2');
      final savedX = buffer.cursorX;
      final savedY = buffer.cursorY;

      parser.writeChunk('\u001B[?1049h\u001B[2J\u001B[H\u001B[7mSTATUS BAR\u001B[27m\r\nTUI Body');
      expect(buffer.isAlternateScreen, isTrue);
      expect(buffer.rows.length, equals(10));
      expect(buffer.rows[0].sublist(0, 10).map((c) => c.char).join(), equals('STATUS BAR'));
      expect(buffer.rows[0][0].style.inverse, isTrue);
      expect(buffer.rows[1][0].style.inverse, isFalse);
      expect(buffer.rows[1].sublist(0, 8).map((c) => c.char).join(), equals('TUI Body'));

      // Exit alternate screen restores main transcript and cursor
      parser.writeChunk('\u001B[?1049l');
      expect(buffer.isAlternateScreen, isFalse);
      expect(buffer.cursorX, equals(savedX));
      expect(buffer.cursorY, equals(savedY));
      expect(plainLines(buffer), equals(['main line 1', 'main line 2']));
    });

    test('Supports CHA (G), DCH (P), ICH (@), IL (L), DL (M), DEC save/restore (7/8), and ?25h/l', () {
      final buffer = TerminalEmulatorBuffer(cols: 20, visibleRows: 5);
      final parser = AnsiParser(buffer);

      parser.writeChunk('abcdef');
      parser.writeChunk('\u001B[3G'); // Move to 1-based col 3 (index 2 = 'c')
      parser.writeChunk('\u001B[2P'); // Delete 2 chars ('c', 'd') -> 'abef'
      expect(plainLines(buffer).first, equals('abef'));

      parser.writeChunk('\u001B[2@'); // Insert 2 blanks at col 2 -> 'ab  ef'
      expect(plainLines(buffer).first, equals('ab  ef'));

      parser.writeChunk('\u001B[?25l');
      expect(buffer.cursorVisible, isFalse);
      parser.writeChunk('\u001B[?25h');
      expect(buffer.cursorVisible, isTrue);

      parser.writeChunk('\u001B[2;4H\u001B7\u001B[1;1H\u001B8');
      expect(buffer.cursorY, equals(1));
      expect(buffer.cursorX, equals(3));
    });
  });

  group('Milestone v0.86: TerminalView Alternate Screen & Viewport Resize', () {
    testWidgets('Renders alternate screen inverse TUI rows and sends viewport realPtyResize', (tester) async {
      final methodCalls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        methodCalls.add(call);
        if (call.method == 'realPtyResize' || call.method == 'realPtyStart') {
          return true;
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final sessionService = TerminalSessionService();
      sessionService.clearMemoryStateForTesting();
      final session = sessionService.activeSession;
      sessionService.setRealPtyActive(session.id, true);
      sessionService.setPtyInteractionActive(session.id, true);
      session.ansiParser.writeChunk('hidden main output\r\n');
      session.ansiParser.writeChunk('\u001B[?1049h\u001B[H\u001B[7mGNU nano 7.2\u001B[0m\r\nEdit here');

      final settings = SettingsService();
      final prevAnsi = settings.enableAnsiRenderer;
      settings.setEnableAnsiRenderer(true);
      addTearDown(() => settings.setEnableAnsiRenderer(prevAnsi));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 480,
              height: 320,
              child: TerminalView(
                lines: session.lines,
                scrollController: ScrollController(),
                showInput: true,
                textController: TextEditingController(),
                focusNode: FocusNode(),
                prompt: r'$ ',
                onSubmit: (_) {},
              ),
            ),
          ),
        ),
      );

      await tester.pump();
      await tester.pump();

      expect(find.textContaining('GNU nano 7.2', findRichText: true), findsOneWidget);
      expect(find.textContaining('Edit here', findRichText: true), findsOneWidget);
      expect(find.textContaining('hidden main output', findRichText: true), findsNothing);

      final resizes = methodCalls.where((c) => c.method == 'realPtyResize').toList();
      expect(resizes, isNotEmpty);
      expect(session.lastResizeCols, greaterThanOrEqualTo(20));
      expect(session.lastResizeRows, greaterThanOrEqualTo(8));
    });
  });
}
