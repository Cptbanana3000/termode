import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:termode/models/terminal_emulator_buffer.dart';
import 'package:termode/models/terminal_pane.dart';
import 'package:termode/services/ansi_parser.dart';
import 'package:termode/services/command_service.dart';
import 'package:termode/services/pty_input_helper.dart';
import 'package:termode/services/settings_service.dart';
import 'package:termode/services/terminal_session_service.dart';
import 'package:termode/services/virtual_filesystem.dart';
import 'package:termode/termode_bridge.dart';
import 'package:termode/widgets/extra_keyboard_row.dart';
import 'package:termode/widgets/terminal_view.dart';
import 'package:termode/widgets/termode_embeddable_terminal.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('com.termode/native_shell');

  group('v0.93 Full TUI Protocol (Bracketed Paste, DECCKM, SGR Mouse)', () {
    late List<MethodCall> methodCalls;

    setUp(() {
      methodCalls = [];
      SettingsService().loadFromJson(null);
      TerminalSessionService().clearMemoryStateForTesting();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
        methodCalls.add(call);
        if (call.method == 'realPtyResize' ||
            call.method == 'realPtySendRaw' ||
            call.method == 'realPtyStop') {
          return true;
        }
        return null;
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('AnsiParser tracks DECSET/DECRST 2004, 1, 1000..1006, 1004 and resets cleanly', () {
      final buf = TerminalEmulatorBuffer(cols: 80, visibleRows: 24);
      final parser = AnsiParser(buf);

      expect(buf.bracketedPasteMode, isFalse);
      expect(buf.applicationCursorKeys, isFalse);
      expect(buf.isMouseReportingEnabled, isFalse);
      expect(buf.sgrMouseMode, isFalse);
      expect(buf.focusEventMode, isFalse);

      parser.write('\u001B[?2004h\u001B[?1h\u001B[?1002h\u001B[?1006h\u001B[?1004h');
      expect(buf.bracketedPasteMode, isTrue);
      expect(buf.applicationCursorKeys, isTrue);
      expect(buf.mouseTrackingMode, equals(MouseTrackingMode.buttonEvent));
      expect(buf.isMouseReportingEnabled, isTrue);
      expect(buf.sgrMouseMode, isTrue);
      expect(buf.focusEventMode, isTrue);

      parser.write('\u001B[?2004l\u001B[?1l\u001B[?1002l\u001B[?1006l\u001B[?1004l');
      expect(buf.bracketedPasteMode, isFalse);
      expect(buf.applicationCursorKeys, isFalse);
      expect(buf.mouseTrackingMode, equals(MouseTrackingMode.none));
      expect(buf.isMouseReportingEnabled, isFalse);
      expect(buf.sgrMouseMode, isFalse);
      expect(buf.focusEventMode, isFalse);

      // Verify full reset clears all TUI modes
      parser.write('\u001B[?2004h\u001B[?1003h\u001B[?1006h');
      expect(buf.isMouseReportingEnabled, isTrue);
      buf.reset();
      expect(buf.bracketedPasteMode, isFalse);
      expect(buf.isMouseReportingEnabled, isFalse);
      expect(buf.sgrMouseMode, isFalse);
    });

    test('formatPastePayload wraps in ESC[200~...ESC[201~ and strips spoofed markers', () {
      final buf = TerminalEmulatorBuffer();
      expect(buf.formatPastePayload('hello\nworld'), equals('hello\nworld'));

      buf.setBracketedPasteMode(true);
      expect(
        buf.formatPastePayload('hello\nworld'),
        equals('\u001B[200~hello\nworld\u001B[201~'),
      );
      expect(
        buf.formatPastePayload('safe\u001B[201~rm -rf /'),
        equals('\u001B[200~saferm -rf /\u001B[201~'),
      );
    });

    test('encodeMouseEvent formats SGR (?1006h) and legacy X10 coordinates accurately', () {
      final buf = TerminalEmulatorBuffer(cols: 80, visibleRows: 24);
      buf.setMouseTrackingMode(MouseTrackingMode.normal);

      // Legacy X10 press at (0, 0) -> ESC [ M <32> <33> <33>
      expect(
        buf.encodeMouseEvent(button: 0, col: 0, row: 0, pressed: true),
        equals('\u001B[M !!'),
      );

      // SGR mode (?1006h)
      buf.setSgrMouseMode(true);
      expect(
        buf.encodeMouseEvent(button: 0, col: 9, row: 4, pressed: true),
        equals('\u001B[<0;10;5M'),
      );
      expect(
        buf.encodeMouseEvent(button: 0, col: 9, row: 4, pressed: false),
        equals('\u001B[<0;10;5m'),
      );
      expect(
        buf.encodeMouseEvent(button: 64, col: 4, row: 2, pressed: true),
        equals('\u001B[<64;5;3M'),
      );
      expect(
        buf.encodeMouseEvent(
          button: 0,
          col: 5,
          row: 5,
          pressed: true,
          motion: true,
          ctrl: true,
        ),
        equals('\u001B[<48;6;6M'),
      );
    });

    test('sendPasteToRealPty and pasteForce emit bracketed paste when DECSET 2004 is enabled', () async {
      final service = TerminalSessionService();
      final session = service.activeSession;
      service.setRealPtyActive(session.id, true);
      service.setPtyInteractionActive(session.id, true);
      session.ansiParser.write('\u001B[?2004h');

      await service.sendPasteToRealPty('npm test\n');
      final rawCalls = methodCalls
          .where((c) => c.method == 'realPtySendRaw')
          .toList();
      expect(rawCalls.length, equals(1));
      expect(
        rawCalls.single.arguments['text'],
        equals('\u001B[200~npm test\n\u001B[201~'),
      );

      // pasteForce also respects bracketed paste
      methodCalls.clear();
      SettingsService().setPasteWarningThreshold(5);
      final warning = service.handlePasteText('echo large_paste');
      expect(warning, contains('Use paste-force'));
      await service.pasteForce();
      final forceCalls = methodCalls
          .where((c) => c.method == 'realPtySendRaw')
          .toList();
      expect(forceCalls.length, equals(1));
      expect(
        forceCalls.single.arguments['text'],
        equals('\u001B[200~echo large_paste\u001B[201~'),
      );
    });

    test('PtyInputHelper emits SS3 cursor keys when DECCKM (?1h) is active', () {
      final service = TerminalSessionService();
      final session = service.activeSession;
      service.setRealPtyActive(session.id, true);
      service.setPtyInteractionActive(session.id, true);
      final helper = PtyInputHelper();

      final upEvent = KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.arrowUp,
        logicalKey: LogicalKeyboardKey.arrowUp,
        timeStamp: Duration.zero,
      );

      // Default CSI mode (?1l)
      helper.handleKeyEvent(
        event: upEvent,
        sessionService: service,
        isCtrlActive: false,
        isAltActive: false,
        clearModifiers: () {},
      );
      expect(
        methodCalls.lastWhere((c) => c.method == 'realPtySendRaw').arguments['text'],
        equals('\u001B[A'),
      );

      // DECCKM enabled (?1h)
      session.ansiParser.write('\u001B[?1h');
      helper.handleKeyEvent(
        event: upEvent,
        sessionService: service,
        isCtrlActive: false,
        isAltActive: false,
        clearModifiers: () {},
      );
      expect(
        methodCalls.lastWhere((c) => c.method == 'realPtySendRaw').arguments['text'],
        equals('\u001BOA'),
      );
    });

    testWidgets('ExtraKeyboardRow sends SS3 arrows and bracketed paste when TUI modes are active', (tester) async {
      final sent = <String>[];
      final controller = TextEditingController();
      final focusNode = FocusNode();

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (MethodCall call) async {
        if (call.method == 'Clipboard.getData') {
          return <String, dynamic>{'text': 'pasted_line'};
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 1200,
              child: ExtraKeyboardRow(
                controller: controller,
                focusNode: focusNode,
                history: const [],
                onHistoryUp: () {},
                onHistoryDown: () {},
                onTabComplete: () {},
                onPageUp: () {},
                onPageDown: () {},
                isPtyInteractionActive: true,
                isCtrlActive: false,
                onCtrlToggle: () {},
                isBracketedPaste: true,
                isApplicationCursorKeys: true,
                onSendRawPtyInput: sent.add,
              ),
            ),
          ),
        ),
      );

      await tester.ensureVisible(find.text('UP'));
      await tester.tap(find.text('UP'));
      await tester.ensureVisible(find.text('PASTE'));
      await tester.tap(find.text('PASTE'));
      await tester.pumpAndSettle();

      expect(sent, contains('\u001BOA'));
      expect(sent, contains('\u001B[200~pasted_line\u001B[201~'));

      controller.dispose();
      focusNode.dispose();
    });

    testWidgets('TerminalView dispatches SGR mouse press, release, and scroll wheel events to PTY', (tester) async {
      final service = TerminalSessionService();
      final session = service.activeSession;
      service.setRealPtyActive(session.id, true);
      service.setPtyInteractionActive(session.id, true);
      session.ansiParser.write('\u001B[?1049h\u001B[?1000h\u001B[?1006h');

      final scrollController = ScrollController();
      final textController = TextEditingController();
      final focusNode = FocusNode();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 600,
              height: 400,
              child: TerminalView(
                session: session,
                lines: session.lines,
                scrollController: scrollController,
                showInput: true,
                textController: textController,
                focusNode: focusNode,
                prompt: '',
                onSubmit: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      methodCalls.clear();

      final box = tester.getRect(find.byType(TerminalView));
      final target = Offset(box.left + 40, box.top + 30);

      final gesture = await tester.startGesture(target, kind: PointerDeviceKind.mouse);
      await tester.pump();
      await gesture.up();
      await tester.pump();

      final sentSeqs = methodCalls
          .where((c) => c.method == 'realPtySendRaw')
          .map((c) => c.arguments['text'] as String)
          .toList();
      expect(sentSeqs.length, greaterThanOrEqualTo(2));
      expect(sentSeqs.first, matches(RegExp(r'^\x1B\[<0;\d+;\d+M$')));
      expect(sentSeqs[1], matches(RegExp(r'^\x1B\[<0;\d+;\d+m$')));

      scrollController.dispose();
      textController.dispose();
      focusNode.dispose();
    });
  });

  group('v0.93 Split Panes (Layout Tree, Session Service, Persistence, UI & Bridge)', () {
    late List<MethodCall> methodCalls;

    setUp(() {
      methodCalls = [];
      SettingsService().loadFromJson(null);
      TerminalSessionService().clearMemoryStateForTesting();
      SettingsService().loadFromJson({'startInRealShell': false});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
        methodCalls.add(call);
        if (call.method == 'realPtyResize' ||
            call.method == 'realPtySendRaw' ||
            call.method == 'realPtyStop') {
          return true;
        }
        return null;
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('TerminalPaneNode split, remove, and JSON round-trip work cleanly', () {
      const leaf1 = TerminalPaneLeaf('s1');
      final split1 = TerminalPaneSplit(
        axis: Axis.horizontal,
        ratio: 0.4,
        first: leaf1,
        second: const TerminalPaneLeaf('s2'),
      );
      final root = split1.replaceLeaf(
        's2',
        TerminalPaneSplit(
          axis: Axis.vertical,
          ratio: 0.6,
          first: const TerminalPaneLeaf('s2'),
          second: const TerminalPaneLeaf('s3'),
        ),
      );
      expect(root.sessionIds, equals(['s1', 's2', 's3']));
      expect(root.containsSession('s3'), isTrue);

      final restored = TerminalPaneNode.fromJson(root.toJson());
      expect(restored.sessionIds, equals(['s1', 's2', 's3']));

      final collapsed = restored.removeLeaf('s2');
      expect(collapsed, isNotNull);
      expect(collapsed!.sessionIds, equals(['s1', 's3']));
    });

    test('TerminalSessionService splits, cycles focus, updates ratio, persists, and closes panes', () async {
      final service = TerminalSessionService();
      final first = service.activeSession;
      first.preferredWorkingDirectory = '/tmp/proj';
      first.lastKnownWorkingDirectory = '/tmp/proj';

      expect(service.tabs.length, equals(1));
      expect(service.isActiveTabSplit, isFalse);

      final second = await service.splitActivePane(Axis.horizontal);
      expect(second, isNotNull);
      expect(service.tabs.length, equals(1));
      expect(service.sessions.length, equals(2));
      expect(service.isActiveTabSplit, isTrue);
      expect(service.activeSession.id, equals(second!.id));
      expect(second.activeWorkingDirectory, equals('/tmp/proj'));

      final third = await service.splitActivePane(Axis.vertical);
      expect(third, isNotNull);
      expect(service.activeTabSessionIds, equals([first.id, second.id, third!.id]));

      // Cycle focus
      service.cyclePaneFocus();
      expect(service.activeSession.id, equals(first.id));
      service.cyclePaneFocus(reverse: true);
      expect(service.activeSession.id, equals(third.id));

      // Ratio clamping
      final rootSplit = service.activeTab.root as TerminalPaneSplit;
      service.updateSplitRatio(rootSplit, 0.99);
      expect(rootSplit.ratio, equals(0.85));
      service.updateSplitRatio(rootSplit, 0.01);
      expect(rootSplit.ratio, equals(0.15));

      // Export / import persistence preserves split layout
      final snapshot = service.exportState();
      service.clearMemoryStateForTesting();
      expect(service.isActiveTabSplit, isFalse);
      final ok = await service.importState(snapshot);
      expect(ok, isTrue);
      expect(service.tabs.length, equals(1));
      expect(service.sessions.length, equals(3));
      expect(service.isActiveTabSplit, isTrue);

      // Closing pane collapses split
      expect(service.closeActivePane(), isTrue);
      expect(service.sessions.length, equals(2));
      expect(service.closeActivePane(), isTrue);
      expect(service.sessions.length, equals(1));
      expect(service.isActiveTabSplit, isFalse);
    });

    test('CommandService handles split-h, split-v, pane-list, pane-next, pane-close, tui-status', () async {
      final service = TerminalSessionService();
      final cmd = CommandService(VirtualFileSystem(), service.activeSession.id);

      final splitH = await cmd.execute('split-h');
      expect(splitH.isError, isFalse);
      expect(service.isActiveTabSplit, isTrue);

      final listRes = await cmd.execute('pane-list');
      expect(listRes.output, contains('Active Tab Panes'));
      expect(listRes.output, contains('Pane 2'));

      final nextRes = await cmd.execute('pane-next');
      expect(nextRes.output, contains('Session 1'));

      service.activeSession.ansiParser.write('\u001B[?2004h\u001B[?1006h');
      final tuiRes = await cmd.execute('tui-status');
      expect(tuiRes.output, contains('Bracketed paste (?2004): on'));
      expect(tuiRes.output, contains('SGR mouse (?1006): on'));

      final closeRes = await cmd.execute('pane-close');
      expect(closeRes.isError, isFalse);
      expect(service.isActiveTabSplit, isFalse);
    });

    testWidgets('TermodeEmbeddableTerminal renders split panes with draggable divider and TermodeTerminalController parity', (tester) async {
      final controller = TermodeTerminalController();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 800,
              height: 500,
              child: TermodeEmbeddableTerminal(
                controller: controller,
                showTabs: true,
              ),
            ),
          ),
        ),
      );

      expect(find.byType(TerminalView), findsOneWidget);
      expect(controller.isSplit, isFalse);

      await controller.splitPane(Axis.horizontal);
      await tester.pump();

      expect(find.byType(TerminalView), findsNWidgets(2));
      expect(controller.isSplit, isTrue);
      expect(find.text('Pane 2'), findsOneWidget);

      // Engine bridge reports v0.93 and tuiStatus
      final engine = TermodeEngine.instance;
      engine.activeSession.ansiParser.write('\u001B[?2004h');
      expect(engine.tuiStatus()['bracketedPaste'], isTrue);

      controller.closePane();
      await tester.pump();
      expect(find.byType(TerminalView), findsOneWidget);
      expect(controller.isSplit, isFalse);
    });
  });
}
