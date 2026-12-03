import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:termode/services/command_catalog.dart';
import 'package:termode/services/command_service.dart';
import 'package:termode/services/pty_input_helper.dart';
import 'package:termode/services/terminal_session_service.dart';
import 'package:termode/services/virtual_filesystem.dart';
import 'package:termode/widgets/extra_keyboard_row.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.termode/native_shell');

  group('Milestone v0.87: Raw Keystroke Streaming & Modifier Chords', () {
    late List<MethodCall> methodCalls;

    setUp(() {
      methodCalls = [];
      final sessionService = TerminalSessionService();
      sessionService.clearMemoryStateForTesting();

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        methodCalls.add(call);
        if (call.method == 'realPtyStart' ||
            call.method == 'realPtySend' ||
            call.method == 'realPtySendRaw' ||
            call.method == 'realPtySendCtrlC' ||
            call.method == 'realPtySendCtrlD' ||
            call.method == 'realPtyResize') {
          return true;
        }
        return null;
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    List<String> rawInputsSent() => methodCalls
        .where((c) => c.method == 'realPtySendRaw')
        .map((c) => c.arguments['text'] as String)
        .toList();

    test('PtyInputHelper streams chars, spaces, and soft Backspace immediately in raw mode', () async {
      final sessionService = TerminalSessionService();
      final session = sessionService.activeSession;
      sessionService.setRealPtyActive(session.id, true);
      sessionService.setPtyInteractionActive(session.id, true);
      sessionService.setRawInputMode(session.id, true);

      final helper = PtyInputHelper();
      final controller = TextEditingController();
      helper.syncControllerForMode(controller, isRawActive: true);
      expect(controller.text, equals(PtyInputHelper.rawSentinel));

      // Simulate typing 'r' after sentinel
      controller.text = '${PtyInputHelper.rawSentinel}r';
      helper.handleTextChanged(
        controller: controller,
        sessionService: sessionService,
        isCtrlActive: false,
        isAltActive: false,
        clearModifiers: () {},
      );
      expect(rawInputsSent(), equals(['r']));
      expect(controller.text, equals(PtyInputHelper.rawSentinel));

      // Simulate soft Backspace deleting the sentinel
      methodCalls.clear();
      controller.clear();
      helper.handleTextChanged(
        controller: controller,
        sessionService: sessionService,
        isCtrlActive: false,
        isAltActive: false,
        clearModifiers: () {},
      );
      expect(rawInputsSent(), equals(['\x7f']));
      expect(controller.text, equals(PtyInputHelper.rawSentinel));

      // Simulate pressing Spacebar
      methodCalls.clear();
      controller.text = '${PtyInputHelper.rawSentinel} ';
      helper.handleTextChanged(
        controller: controller,
        sessionService: sessionService,
        isCtrlActive: false,
        isAltActive: false,
        clearModifiers: () {},
      );
      expect(rawInputsSent(), equals([' ']));
      expect(controller.text, equals(PtyInputHelper.rawSentinel));
    });

    test('PtyInputHelper handles CTRL+X, ALT+B, and ALT+Backspace chords cleanly', () {
      final sessionService = TerminalSessionService();
      final session = sessionService.activeSession;
      sessionService.setRealPtyActive(session.id, true);
      sessionService.setPtyInteractionActive(session.id, true);
      session.ansiBuffer.enterAlternateScreen();
      expect(session.effectiveRawInput, isTrue);

      final helper = PtyInputHelper();
      final controller = TextEditingController(text: PtyInputHelper.rawSentinel);
      int clearCount = 0;

      // CTRL + x -> \x18
      controller.text = '${PtyInputHelper.rawSentinel}x';
      helper.handleTextChanged(
        controller: controller,
        sessionService: sessionService,
        isCtrlActive: true,
        isAltActive: false,
        clearModifiers: () => clearCount++,
      );
      expect(rawInputsSent(), equals(['\x18']));
      expect(clearCount, equals(1));

      // ALT + b -> ESC b
      methodCalls.clear();
      controller.text = '${PtyInputHelper.rawSentinel}b';
      helper.handleTextChanged(
        controller: controller,
        sessionService: sessionService,
        isCtrlActive: false,
        isAltActive: true,
        clearModifiers: () => clearCount++,
      );
      expect(rawInputsSent(), equals(['\u001Bb']));
      expect(clearCount, equals(2));

      // ALT + Backspace -> ESC \x7f
      methodCalls.clear();
      controller.clear();
      helper.handleTextChanged(
        controller: controller,
        sessionService: sessionService,
        isCtrlActive: false,
        isAltActive: true,
        clearModifiers: () => clearCount++,
      );
      expect(rawInputsSent(), equals(['\u001B\x7f']));
      expect(clearCount, equals(3));
    });

    test('raw-mode CLI command toggles session raw input and is in command catalog', () async {
      expect(kTermodeCommands, contains('raw-mode'));
      final vfs = VirtualFileSystem();
      final sessionService = TerminalSessionService();
      final session = sessionService.activeSession;
      final cmdService = CommandService(vfs, session.id);

      final onRes = await cmdService.execute('raw-mode on');
      expect(onRes.isError, isFalse);
      expect(onRes.output, contains('ENABLED'));
      expect(session.isRawInputMode, isTrue);

      final toggleRes = await cmdService.execute('raw-mode toggle');
      expect(toggleRes.output, contains('DISABLED'));
      expect(session.isRawInputMode, isFalse);
    });

    testWidgets('ExtraKeyboardRow renders ALT* and RAW* states and dispatches raw shortcuts', (tester) async {
      bool ctrl = false;
      bool alt = false;
      bool raw = false;
      final sentRaw = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                return ExtraKeyboardRow(
                  controller: TextEditingController(),
                  focusNode: FocusNode(),
                  history: const [],
                  onHistoryUp: () {},
                  onHistoryDown: () {},
                  onTabComplete: () {},
                  onPageUp: () {},
                  onPageDown: () {},
                  isPtyInteractionActive: true,
                  isCtrlActive: ctrl,
                  onCtrlToggle: () => setState(() => ctrl = !ctrl),
                  isAltActive: alt,
                  onAltToggle: () => setState(() => alt = !alt),
                  isRawModeActive: raw,
                  onRawToggle: () => setState(() => raw = !raw),
                  isAlternateScreen: false,
                  onSendRawPtyInput: sentRaw.add,
                );
              },
            ),
          ),
        ),
      );

      expect(find.text('ALT'), findsOneWidget);
      expect(find.text('RAW'), findsOneWidget);

      await tester.tap(find.text('ALT'));
      await tester.tap(find.text('RAW'));
      await tester.pump();

      expect(find.text('ALT*'), findsOneWidget);
      expect(find.text('RAW*'), findsOneWidget);

      await tester.drag(find.byType(ListView), const Offset(-300, 0));
      await tester.pumpAndSettle();

      await tester.tap(find.text('/'));
      await tester.tap(find.text('-'));
      expect(sentRaw, equals(['/', '-']));
    });
  });
}
