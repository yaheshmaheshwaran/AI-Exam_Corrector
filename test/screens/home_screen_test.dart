import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:exam_corrector/ai/ai_settings.dart';
import 'package:exam_corrector/ai/model_roles.dart';

import 'package:exam_corrector/app/app.dart';
import 'package:exam_corrector/shared/ui/ui.dart';
import 'package:exam_corrector/core/errors/app_exception.dart';
import 'package:exam_corrector/state/appearance.dart';
import 'package:exam_corrector/state/correction_controller.dart';

import '../state/fakes.dart';

/// Fills both document slots by tapping the two Choose buttons in order.
Future<void> _chooseBoth(WidgetTester tester) async {
  await tester.tap(find.text('Choose…').first);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Choose…').last);
  await tester.pumpAndSettle();
}

Future<void> _correct(WidgetTester tester) async {
  await tester.tap(find.text('Scan & mark'));
  await tester.pumpAndSettle();
}

Future<void> _sized(WidgetTester tester, [Size size = const Size(1280, 900)]) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
}

void main() {
  testWidgets('the status bar floats in glass, its ends in line with the rail and the panes',
      (WidgetTester tester) async {
    await _sized(tester);
    await tester.pumpWidget(ExamCorrectorApp(controller: fakeController()));
    await tester.pumpAndSettle();

    final Finder bar = find.byKey(const Key('status-bar'));
    final Rect frame = tester.getRect(bar);
    const Size window = Size(1280, 900);
    expect(find.descendant(of: bar, matching: find.byType(Frosted)), findsOneWidget);
    expect(frame.height, AppTheme.statusHeight);
    expect(frame.left, AppTheme.floatInset);
    expect(frame.right, window.width - AppTheme.floatInset);
    expect(frame.bottom, window.height - AppTheme.floatInset);
    // Its left end meets the rail's, with the panes' gap above it.
    final Rect rail = tester.getRect(find.descendant(of: find.byType(AppRail), matching: find.byType(Frosted)));
    expect(rail.left, frame.left);
    expect(frame.top - rail.bottom, AppTheme.floatInset);
    expect(find.text('Ready.'), findsOneWidget);
  });

  testWidgets('walks the teacher from upload to marks', (WidgetTester tester) async {
    await _sized(tester);
    await tester.pumpWidget(ExamCorrectorApp(controller: fakeController()));

    expect(find.text("Student's answer sheet"), findsOneWidget);
    expect(find.text('Question paper'), findsOneWidget);
    expect(find.text('Marking guidance'), findsOneWidget);
    expect(find.text('Correction result'), findsOneWidget);
    expect(find.text('The scanned and marked script will appear here.'), findsOneWidget);

    FilledButton correctButton() =>
        tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Scan & mark'));
    expect(correctButton().onPressed, isNull);

    await tester.tap(find.text('Choose…').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('answers.pdf'), findsWidgets);
    expect(find.textContaining('scanned — handwriting will be read'), findsOneWidget);
    expect(correctButton().onPressed, isNull);

    await tester.tap(find.text('Choose…').last);
    await tester.pumpAndSettle();
    expect(correctButton().onPressed, isNotNull);

    await _correct(tester);

    // A line per question with its mark, and the total pinned at the foot.
    expect(find.byKey(const Key('mark-Q1')), findsOneWidget);
    expect(find.byKey(const Key('mark-Q2')), findsOneWidget);
    expect(find.text('1 / 2'), findsNWidgets(2));
    expect(find.text('Names ATP but omits the site.'), findsNWidgets(2));
    expect(find.text('Review'), findsOneWidget);
    expect(find.text('Total marks: 2 / 4'), findsOneWidget);
    expect(find.text('Percentage: 50%'), findsOneWidget);
    expect(find.textContaining('Marked by $fakeMarker'), findsWidgets);
    expect(find.textContaining('Marked 2 questions: 2 / 4 (50%). 1 need your review. Took '), findsOneWidget);

    // A question opens in place: the key points behind its mark.
    expect(find.byKey(const Key('point-MP1')), findsNothing);
    await tester.tap(find.byKey(const ValueKey<String>('question-row-Q1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('point-MP1')), findsOneWidget);
    expect(find.textContaining('Names ATP', findRichText: true), findsWidgets);
    expect(find.text('Name the organelle that makes ATP.'), findsOneWidget);
  });

  testWidgets('shows processing as it happens, and can cancel it', (WidgetTester tester) async {
    await _sized(tester);
    final FakeMarker marker = FakeMarker(gate: Completer<void>());
    final CorrectionController controller = fakeController(marker: marker);
    await tester.pumpWidget(ExamCorrectorApp(controller: controller));
    await _chooseBoth(tester);

    await tester.tap(find.text('Scan & mark'));
    await tester.pump();
    await tester.pump();

    expect(find.text('Current stage'), findsOneWidget);
    expect(find.text('Marking'), findsWidgets);
    expect(find.text('Questions: 2'), findsOneWidget);
    expect(find.text('Handwriting regions: 2'), findsOneWidget);
    expect(find.text('Pages'), findsOneWidget);
    expect(find.byKey(const Key('processing-progress')), findsOneWidget);
    // The footer times the run while it goes.
    expect(find.byKey(const Key('run-clock')), findsOneWidget);

    await tester.tap(find.text('Cancel').last);
    marker.gate!.complete();
    await tester.pumpAndSettle();

    expect(find.textContaining('Scan & mark again continues'), findsOneWidget);
    expect(find.text('Current stage'), findsNothing);
    expect(find.byKey(const Key('run-clock')), findsNothing);
  });

  testWidgets('shows a failure in a dialog', (WidgetTester tester) async {
    await _sized(tester);
    await tester.pumpWidget(ExamCorrectorApp(
      controller: fakeController(
        marker: FakeMarker(
          error: const CorrectionException('Groq rejected the key. Check GROQ_API_KEY.'),
        ),
      ),
    ));
    await _chooseBoth(tester);
    await _correct(tester);

    expect(find.text('Correction could not continue'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('Groq rejected the key. Check GROQ_API_KEY.'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    // Everything read from the paper is kept, mapped, without marks.
    expect(find.text('Mapped answers to 2 of 2 questions.'), findsOneWidget);
    expect(find.byKey(const Key('mark-Q1')), findsNothing);
  });

  testWidgets('the marking strictness is chosen per paper, shown on the total, and re-marks when changed',
      (WidgetTester tester) async {
    await _sized(tester, const Size(1400, 1100));
    final CorrectionController controller = fakeController();
    await tester.pumpWidget(ExamCorrectorApp(controller: controller));
    await _chooseBoth(tester);
    expect(find.text('Marking strictness'), findsOneWidget);
    expect(find.textContaining('Standard: marks to the key'), findsOneWidget);

    await _correct(tester);
    expect(find.textContaining('Marked as Medium'), findsOneWidget);
    expect(controller.result!.strictness, 'medium');

    await tester.tap(find.byKey(const Key('strictness-hard')).first);
    await tester.pumpAndSettle();
    expect(controller.strictness.name, 'hard');
    expect(controller.result!.strictness, 'hard', reason: 'marked again in the new mode');
    expect(find.textContaining('Marked as Hard'), findsOneWidget);

    // Kept for the paper.
    final CorrectionController reopened = fakeController(store: controller.pipelineOf().store);
    await reopened.chooseAnswerSheet();
    await reopened.chooseQuestionPaper();
    expect(reopened.strictness.name, 'hard');
  });

  testWidgets('reports an unreadable file before any processing', (WidgetTester tester) async {
    await _sized(tester);
    await tester.pumpWidget(ExamCorrectorApp(
      controller: fakeController(
        inspector: FakeInspector(error: 'This PDF is password protected.'),
      ),
    ));

    await tester.tap(find.text('Choose…').first);
    await tester.pumpAndSettle();

    expect(find.text('This PDF is password protected.'), findsOneWidget);
    expect(find.textContaining('Choose the completed script'), findsOneWidget);
  });

  testWidgets('keeps the optional guidance out of the way until used', (WidgetTester tester) async {
    await _sized(tester);
    final CorrectionController controller = fakeController();
    await tester.pumpWidget(ExamCorrectorApp(controller: controller));
    await _chooseBoth(tester);
    expect(controller.guidance.isEmpty, isTrue);

    await tester.enterText(find.byKey(const Key('guidance-input')), 'Section A: one mark each.');
    await tester.pump();
    expect(controller.guidance.trimmed, 'Section A: one mark each.');

    await tester.ensureVisible(find.text('Clear'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(controller.guidance.isEmpty, isTrue);
    expect(
      tester.widget<TextField>(find.byKey(const Key('guidance-input'))).controller!.text,
      isEmpty,
    );
  });

  testWidgets('the page inspector shows every region in developer mode', (WidgetTester tester) async {
    await _sized(tester, const Size(1400, 1000));
    await tester.pumpWidget(ExamCorrectorApp(controller: fakeController()));
    await _chooseBoth(tester);
    await _correct(tester);

    await tester.tap(find.text('Inspect pages'));
    await tester.pumpAndSettle();

    expect(find.text('Page inspector'), findsOneWidget);
    expect(find.text('Handwritten answer (2)'), findsOneWidget);
    expect(find.text('Page 1'), findsWidgets);
    expect(find.text('Tap a region to inspect it.'), findsOneWidget);
  });

  testWidgets('the inspector is hidden outside developer mode', (WidgetTester tester) async {
    await _sized(tester);
    await tester.pumpWidget(ExamCorrectorApp(
      controller: fakeController(config: configuredApp.copyWith(developerMode: false)),
    ));
    await _chooseBoth(tester);
    await _correct(tester);
    expect(find.text('Inspect pages'), findsNothing);
    expect(find.text('Export…'), findsOneWidget);
  });

  group('layout', () {
    for (final Size size in <Size>[
      const Size(1180, 900),
      const Size(1000, 830),
      const Size(900, 700),
      const Size(800, 560),
      const Size(640, 480),
      const Size(1920, 1080),
    ]) {
      testWidgets('lays out without overflow at ${size.width}x${size.height}',
          (WidgetTester tester) async {
        await _sized(tester, size);
        await tester.pumpWidget(ExamCorrectorApp(controller: fakeController()));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await _chooseBoth(tester);
        await _correct(tester);
        expect(tester.takeException(), isNull);
        expect(find.text('Total marks: 2 / 4'), findsOneWidget);
      });
    }
  });

  group('settings', () {
    testWidgets('says what is missing, then takes the reading server, the Groq key and the models',
        (WidgetTester tester) async {
      await _sized(tester, const Size(1200, 1000));
      final RecordingSettingsStore store = RecordingSettingsStore();
      final CorrectionController controller = fakeController(
        ai: AiSettings.fromMap(const <String, String>{}),
        settings: store,
      );
      await tester.pumpWidget(ExamCorrectorApp(controller: controller));

      expect(find.textContaining('Paste the reading server address'), findsOneWidget);

      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('settings-ocr-server')), 'http://127.0.0.1:8000/k/dev');
      // What was typed is kept while moving between sections.
      await tester.tap(find.byKey(const Key('settings-section-models')));
      await tester.pumpAndSettle();
      expect(find.text('Groq API key'), findsOneWidget);
      expect(find.text('in-memory settings'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('settings-groq-key')), 'gsk-typed');
      await tester.enterText(find.byKey(const Key('settings-models-marker')), 'groq/openai/gpt-oss-120b, groq/qwen/qwen3.8-27b');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(store.savedFields['GROQ_API_KEY'], 'gsk-typed');
      expect(store.savedFields['MARKLUME_OCR_SERVER'], 'http://127.0.0.1:8000/k/dev');
      expect(controller.ai.roles.marker, <String>['groq/openai/gpt-oss-120b', 'groq/qwen/qwen3.8-27b']);
      expect(find.text('Settings saved. Ready to scan and mark.'), findsOneWidget);
    });

    testWidgets('checks the first model of every job, as typed', (WidgetTester tester) async {
      await _sized(tester, const Size(1200, 1000));
      final List<String> checked = <String>[];
      final CorrectionController controller = fakeController(
        settings: RecordingSettingsStore(),
        modelCheck: (AiSettings ai, String model) async {
          checked.add(model);
          return (ok: !model.contains('qwen'), message: 'Checked $model.');
        },
      );
      await tester.pumpWidget(ExamCorrectorApp(controller: controller));

      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('settings-section-models')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('settings-test-connection')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('settings-test-connection')));
      await tester.pumpAndSettle();

      expect(checked, <String>[ModelRoles.defaults.prep.first, fakeMarker, ModelRoles.defaults.checker.first]);
      expect(find.text('Checked ${ModelRoles.defaults.checker.first}.'), findsOneWidget);
      expect(find.byKey(const Key('settings-test-result-checker')), findsOneWidget);
    });

    testWidgets('cancelling changes nothing', (WidgetTester tester) async {
      await _sized(tester);
      final RecordingSettingsStore store = RecordingSettingsStore();
      final CorrectionController controller = fakeController(settings: store);
      await tester.pumpWidget(ExamCorrectorApp(controller: controller));

      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('settings-section-models')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('settings-groq-key')), 'discarded');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(store.savedFields, isEmpty);
      expect(controller.ai.providers.byId('groq')!.apiKey, 'test-key');
    });
  });

  group('look', () {
    testWidgets('the setup column scrolls with no scrollbar beside it', (WidgetTester tester) async {
      await _sized(tester, const Size(1280, 700));
      await tester.pumpWidget(ExamCorrectorApp(controller: fakeController()));
      await tester.pumpAndSettle();

      final Finder first = find.text("Student's answer sheet");
      expect(find.ancestor(of: first, matching: find.byType(Scrollbar)), findsNothing);
      expect(find.ancestor(of: first, matching: find.byType(RawScrollbar)), findsNothing);

      final ScrollPosition position =
          tester.state<ScrollableState>(find.ancestor(of: first, matching: find.byType(Scrollable)).first).position;
      expect(position.maxScrollExtent, greaterThan(0), reason: 'the column is taller than the window');
      final TestPointer mouse = TestPointer(1, PointerDeviceKind.mouse);
      mouse.hover(tester.getCenter(first));
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 200)));
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(0), reason: 'the mouse wheel still scrolls it');
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('marks a paper in the light theme without overflow', (WidgetTester tester) async {
      await _sized(tester);
      await tester.pumpWidget(ExamCorrectorApp(controller: fakeController()));
      await tester.pumpAndSettle();

      final BuildContext context = tester.element(find.text('Correction result'));
      expect(context.colors, AppColors.light);
      expect(Theme.of(context).brightness, Brightness.light);

      await _chooseBoth(tester);
      await _correct(tester);
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('mark-Q1')), findsOneWidget);
    });

    testWidgets('turns glass blur off from Settings at once, and saves the choice', (WidgetTester tester) async {
      await _sized(tester, const Size(1280, 1000));
      final RecordingSettingsStore store = RecordingSettingsStore();
      final Transparency transparency = Transparency(store: store);
      await tester.pumpWidget(ExamCorrectorApp(controller: fakeController(), transparency: transparency));
      await tester.pumpAndSettle();
      expect(find.byType(BackdropFilter), findsWidgets, reason: 'glass blurs by default');

      await tester.tap(find.byKey(const Key('open-settings')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('settings-section-look')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('settings-glass-blur')));
      await tester.pumpAndSettle();

      expect(transparency.value, 0);
      expect(store.savedTransparency, 0);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(BackdropFilter), findsNothing, reason: 'the same bars, drawn solid');
    });
  });
}
