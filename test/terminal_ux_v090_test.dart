import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:termode/termode.dart';
import 'package:termode/screens/terminal_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.termode/native_shell');

  group('Milestone v0.90: Dynamic PTY Resize, Scrollback Search & Jump-to-Bottom', () {
    late List<MethodCall> methodCalls;

    setUp(() {
      methodCalls = [];
      SettingsService().loadFromJson({
        'startInRealShell': false,
        'enableAnsiRenderer': false,
      });
      TerminalSessionService().clearMemoryStateForTesting();

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        methodCalls.add(call);
        switch (call.method) {
          case 'realPtyStart':
          case 'realPtyResize':
          case 'realPtySend':
          case 'realPtySendRaw':
            return true;
          case 'getPaths':
            return {'home': '/tmp', 'usr': '/tmp/usr'};
          default:
            return null;
        }
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('notifyViewportSize caches dimensions for new tabs and resizes on tab switch', () async {
      final sessionService = TerminalSessionService();
      final s1 = sessionService.activeSession;
      sessionService.setRealPtyActive(s1.id, true);

      await sessionService.notifyViewportSize(112, 34);
      expect(sessionService.lastViewportCols, equals(112));
      expect(sessionService.lastViewportRows, equals(34));
      expect(s1.lastResizeCols, equals(112));
      expect(s1.lastResizeRows, equals(34));

      // Creating a second session and starting PTY should inherit 112x34 instead of 80x24
      final s2 = sessionService.createSession(name: 'Tab 2');
      methodCalls.clear();
      await sessionService.startRealPty(s2.id);

      final startCall = methodCalls.firstWhere((c) => c.method == 'realPtyStart');
      expect(startCall.arguments['cols'], equals(112));
      expect(startCall.arguments['rows'], equals(34));

      // Change viewport size while Tab 2 is active, then switch back to Tab 1
      sessionService.setActiveSession(1);
      await sessionService.notifyViewportSize(96, 28);
      expect(s2.lastResizeCols, equals(96));
      expect(s2.lastResizeRows, equals(28));

      methodCalls.clear();
      sessionService.setActiveSession(0);
      await Future<void>.delayed(Duration.zero);

      final resizeCall = methodCalls.firstWhere((c) => c.method == 'realPtyResize');
      expect(resizeCall.arguments['sessionId'], equals(s1.id));
      expect(resizeCall.arguments['cols'], equals(96));
      expect(resizeCall.arguments['rows'], equals(28));
    });

    test('TerminalSearchController finds matches, wraps navigation, and respects case toggle', () {
      final controller = TerminalSearchController();
      final rows = [
        'alpha beta ALPHA',
        'gamma delta',
        'alpha omega',
      ];

      expect(controller.isOpen, isFalse);
      controller.open();
      expect(controller.isOpen, isTrue);

      controller.setQuery('alpha');
      controller.updateMatchesFromRows(rows);
      expect(controller.matches.length, equals(3));
      expect(controller.activeMatchIndex, equals(2));
      expect(
        controller.activeMatch,
        equals(const TerminalSearchMatch(rowIndex: 2, startCol: 0, endCol: 5)),
      );

      controller.nextMatch();
      expect(controller.activeMatchIndex, equals(0));
      expect(
        controller.activeMatch,
        equals(const TerminalSearchMatch(rowIndex: 0, startCol: 0, endCol: 5)),
      );

      controller.previousMatch();
      expect(controller.activeMatchIndex, equals(2));

      controller.toggleCaseSensitive();
      controller.updateMatchesFromRows(rows);
      expect(controller.matches.length, equals(2));

      controller.close();
      expect(controller.isOpen, isFalse);
      expect(controller.query, isEmpty);
      expect(controller.matches, isEmpty);
    });

    testWidgets('TerminalView shows jump-to-bottom pill when scrolled up and scrolls down on tap', (tester) async {
      final scrollController = ScrollController();
      final textController = TextEditingController();
      final focusNode = FocusNode();
      final lines = List.generate(
        80,
        (i) => TerminalLine(text: 'output line $i', type: LineType.output),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 240,
              width: 480,
              child: TerminalView(
                lines: lines,
                scrollController: scrollController,
                showInput: false,
                textController: textController,
                focusNode: focusNode,
                prompt: '\$ ',
                onSubmit: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Jump to bottom pill appears when scrolled near the top
      expect(scrollController.position.maxScrollExtent, greaterThan(100));
      expect(find.text('Bottom'), findsOneWidget);

      await tester.tap(find.text('Bottom'));
      await tester.pumpAndSettle();

      expect(
        scrollController.position.maxScrollExtent - scrollController.offset,
        lessThan(10),
      );
      expect(find.text('Bottom'), findsNothing);
    });

    testWidgets('Long-press in TerminalView highlights via SelectionArea instead of auto-copying', (tester) async {
      SettingsService().loadFromJson({
        'startInRealShell': false,
        'enableAnsiRenderer': true,
      });
      final session = TerminalSessionService().activeSession;
      session.ansiParser.writeChunk('hello selectable world\r\n');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 240,
              width: 480,
              child: TerminalView(
                lines: session.lines,
                scrollController: ScrollController(),
                showInput: false,
                textController: TextEditingController(),
                focusNode: FocusNode(),
                prompt: '\$ ',
                onSubmit: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.longPress(find.textContaining('selectable'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Copied:'), findsNothing);
      expect(find.byType(SelectionArea), findsOneWidget);
    });

    testWidgets('TerminalScreen toggles scrollback search bar and finds matching lines', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final session = TerminalSessionService().activeSession;
      session.lines.addAll([
        TerminalLine(text: 'first entry', type: LineType.output),
        TerminalLine(text: 'target-needle-value', type: LineType.output),
        TerminalLine(text: 'another target-needle-value', type: LineType.output),
      ]);

      await tester.pumpWidget(const MaterialApp(home: TerminalScreen()));
      await tester.pumpAndSettle();

      expect(find.byType(TerminalSearchBar), findsNothing);
      await tester.tap(find.byTooltip('Search Scrollback'));
      await tester.pumpAndSettle();

      expect(find.byType(TerminalSearchBar), findsOneWidget);
      await tester.enterText(
        find.descendant(
          of: find.byType(TerminalSearchBar),
          matching: find.byType(TextField),
        ),
        'target-needle',
      );
      await tester.pumpAndSettle();

      expect(find.text('2/2'), findsOneWidget);

      await tester.tap(find.byTooltip('Previous match'));
      await tester.pumpAndSettle();
      expect(find.text('1/2'), findsOneWidget);

      await tester.tap(find.byTooltip('Close search'));
      await tester.pumpAndSettle();
      expect(find.byType(TerminalSearchBar), findsNothing);
    });
  });
}
