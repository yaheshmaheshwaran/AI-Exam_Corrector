import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'package:exam_corrector/ai/model_roles.dart';
import 'package:exam_corrector/core/utils/duration_format.dart';
import 'package:exam_corrector/domain/exam_assessment.dart';
import 'package:exam_corrector/domain/exam_document.dart';
import 'package:exam_corrector/domain/question_paper.dart';
import 'package:exam_corrector/models/correction_result.dart';
import 'package:exam_corrector/models/published_result.dart';
import 'package:exam_corrector/features/results/ui/page_inspector_screen.dart';
import 'package:exam_corrector/features/accounts/ui/requests_screen.dart';
import 'package:exam_corrector/features/accounts/ui/student_status_screen.dart';
import 'package:exam_corrector/domain/processing_job.dart';
import 'package:exam_corrector/services/export/report_exporter.dart';
import 'package:exam_corrector/services/ui_sound.dart';
import 'package:exam_corrector/state/correction_controller.dart';
import 'package:exam_corrector/features/exam_setup/ui/answer_key_dialog.dart';
import 'package:exam_corrector/features/exam_setup/ui/answer_key_section.dart';
import 'package:exam_corrector/marking/exam/answer_key.dart';
import 'package:exam_corrector/features/exam_setup/ui/guidance_input.dart';
import 'package:exam_corrector/features/marking_run/ui/model_usage_indicator.dart';
import 'package:exam_corrector/features/marking_style/ui/strictness_switch.dart';
import 'package:exam_corrector/features/exam_setup/ui/pdf_upload.dart';
import 'package:exam_corrector/features/marking_run/ui/processing_panel.dart';
import 'package:exam_corrector/features/results/ui/mapping_view.dart';
import 'package:exam_corrector/features/marking_run/marking_run.dart' show MarkingRunFeature;
import 'package:exam_corrector/features/settings/ui/settings_dialog.dart';
import 'package:exam_corrector/shared/ui/ui.dart';

part 'publish_dialogs.dart';
part 'result_actions.dart';
part 'setup_rail.dart';

/// The main window: the navigation rail down the left, the place chosen in
/// it beside the rail, and a status line along the foot.
///
/// Marking is the setup column beside the results. Students and Requests
/// open beside the rail too, and so does anything opened from them — the
/// page inspector — so the rail is always there. Settings opens as a dialog.
///
/// The screen owns no marking logic. It collects input, calls the controller,
/// shows processing as it happens, and opens each question's evidence.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.controller, this.onSwitchRole, this.account});

  final CorrectionController controller;

  /// Back to signing in; null when there is only the teacher.
  final VoidCallback? onSwitchRole;

  /// Who is signed in, and their menu; null without an account.
  final Widget? account;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

/// The places in the rail that open beside it.
enum _Place { marking, students, requests }

class _HomeScreenState extends State<HomeScreen> {
  late final TextEditingController _guidanceField;
  bool _showingError = false;

  /// The pinned command's height in the narrow layout, measured, so the
  /// page scrolls clear of it.
  final ValueNotifier<double> _stackedFoot = ValueNotifier<double>(96);
  bool _wasProcessing = false;

  /// Where the places beside the rail open, and which one is showing.
  final GlobalKey<NavigatorState> _content = GlobalKey<NavigatorState>();
  final _PlaceObserver _places = _PlaceObserver();

  @override
  void initState() {
    super.initState();
    _guidanceField =
        TextEditingController(text: widget.controller.guidance.text);
    widget.controller.addListener(_onControllerChanged);
    // Students may have asked for corrections since the teacher last looked.
    widget.controller.refreshRequests();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _guidanceField.dispose();
    _stackedFoot.dispose();
    _places.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    // Keep the field in step when the guidance changes from outside it —
    // cleared, most often.
    final String text = widget.controller.guidance.text;
    if (_guidanceField.text != text) {
      _guidanceField.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
    }

    // Marking that finishes on its own gets a soft chime; a cancelled or
    // failed run does not.
    final bool processing = widget.controller.isProcessing;
    final ProcessingStage? stage = widget.controller.job?.stage;
    if (_wasProcessing && !processing &&
        (stage == ProcessingStage.completed || stage == ProcessingStage.reviewRequired)) {
      UiSound.instance.play(UiSoundKind.done);
    }
    _wasProcessing = processing;

    final String? error = widget.controller.pendingError;
    if (error != null && !_showingError) {
      _showingError = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _showError(error));
    }
  }

  /// Opens [place] beside the rail, closing whatever was open there.
  void _go(_Place place) {
    final NavigatorState? content = _content.currentState;
    if (content == null) return;
    content.popUntil((Route<dynamic> route) => route.isFirst);
    switch (place) {
      case _Place.marking:
        break;
      case _Place.students:
        StudentStatusScreen.open(content.context, widget.controller);
      case _Place.requests:
        RequestsScreen.open(content.context, widget.controller);
    }
  }

  Future<void> _export() async {
    final ReportFormat? format = await showAppDialog<ReportFormat>(
      context: context,
      builder: (BuildContext context) => SimpleDialog(
        title: const Text('Export the marks'),
        children: <Widget>[
          for (final ReportFormat format in ReportFormat.values)
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(format),
              child: Text(format.label),
            ),
        ],
      ),
    );
    if (format != null) await widget.controller.exportReport(format);
  }

  /// Asks under which roll number, subject and exam to publish the script
  /// on screen, then publishes it.
  Future<void> _publish(CorrectionController controller) async {
    final MarkedScript? script = controller.currentScript;
    if (script == null) return;
    final ({String rollNo, String subjectCode, String exam}) defaults =
        await controller.publishDefaults(script);
    if (!mounted) return;
    final ({String rollNo, String student, String subjectCode, String exam})? chosen =
        await showAppDialog<({String rollNo, String student, String subjectCode, String exam})>(
      context: context,
      builder: (BuildContext context) => _PublishDialog(
        fileName: script.document.fileName,
        rollNo: defaults.rollNo,
        subjectCode: defaults.subjectCode,
        exam: defaults.exam,
        registered: controller.registeredRolls(),
      ),
    );
    if (chosen == null) return;
    await controller.publishCurrent(
      rollNo: chosen.rollNo,
      student: chosen.student,
      subjectCode: chosen.subjectCode,
      exam: chosen.exam,
    );
  }

  Future<void> _editAnswerKey(CorrectionController controller) async {
    final AnswerKey? key = await controller.answerKey();
    final QuestionPaper? paper = controller.keyPaper;
    if (!mounted || paper == null) return;
    final ({String writer, bool checked})? ai = controller.aiKeyStatus;
    final AnswerKeyReview? review = await AnswerKeyDialog.show(
      context,
      paper: paper,
      key: key,
      aiStatus: ai,
    );
    if (review != null) await controller.saveAnswerKeyEdits(review.edits, checked: ai == null ? null : review.checked);
  }

  Future<void> _showError(String message) async {
    if (!mounted) return;
    UiSound.instance.play(UiSoundKind.problem);

    await showAppDialog<void>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Row(
          children: <Widget>[
            Icon(Icons.error_outline, color: context.colors.danger, size: 20),
            SizedBox(width: 10),
            Text('Correction could not continue'),
          ],
        ),
        content: SizedBox(
          width: 440,
          child: Text(
            message,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ),
        actions: <Widget>[
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );

    _showingError = false;
    widget.controller.clearError();
  }

  @override
  Widget build(BuildContext context) {
    final CorrectionController controller = widget.controller;

    return Scaffold(
      body: Column(
        children: <Widget>[
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                ListenableBuilder(
                  listenable: Listenable.merge(<Listenable>[controller, _places]),
                  builder: (BuildContext context, _) => _rail(controller),
                ),
                Expanded(
                  // The places beside the rail, and whatever they open.
                  child: Navigator(
                    key: _content,
                    observers: <NavigatorObserver>[_places],
                    onGenerateRoute: (RouteSettings settings) => PageRouteBuilder<void>(
                      settings: const RouteSettings(name: 'marking'),
                      transitionDuration: Duration.zero,
                      pageBuilder: (BuildContext page, _, _) => ListenableBuilder(
                        listenable: Listenable.merge(<Listenable>[controller, _stackedFoot]),
                        builder: (BuildContext page, _) => _workflow(controller, page),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          _StatusFooter(controller: controller),
        ],
      ),
    );
  }

  Widget _rail(CorrectionController controller) {
    final _Place here = _places.place;
    return AppRail(
      items: <Widget>[
        AppRailItem(
          key: const Key('open-marking'),
          icon: Icons.fact_check_outlined,
          label: 'Marking',
          selected: here == _Place.marking,
          onPressed: () => _go(_Place.marking),
        ),
        if (controller.canPublish) ...<Widget>[
          AppRailItem(
            key: const Key('open-students'),
            icon: Icons.groups_outlined,
            label: 'Students',
            tooltip: 'Where every student stands',
            selected: here == _Place.students,
            onPressed: () => _go(_Place.students),
          ),
          AppRailItem(
            key: const Key('open-requests'),
            icon: Icons.rate_review_outlined,
            label: 'Requests',
            tooltip: "Students' correction requests",
            count: controller.openRequestCount,
            selected: here == _Place.requests,
            onPressed: () => _go(_Place.requests),
          ),
        ],
      ],
      footer: <Widget>[
        AppRailItem(
          key: const Key('open-settings'),
          icon: Icons.settings_outlined,
          label: 'Settings',
          onPressed: () => SettingsDialog.show(context, controller),
        ),
        if (widget.account case final Widget account)
          account
        else if (widget.onSwitchRole case final VoidCallback onSwitchRole)
          AppRailItem(
            key: const Key('switch-role'),
            icon: Icons.login,
            label: 'Sign in',
            tooltip: 'Back to sign in',
            onPressed: onSwitchRole,
          ),
      ],
    );
  }

  /// Marking: the setup column beside the results, each under its own
  /// floating toolbar. [page] is inside the place's navigator, so what the
  /// results open appears beside the rail.
  Widget _workflow(CorrectionController controller, BuildContext page) {
    final bool busy = controller.isBusy;

    final Widget answerSheet = PdfUpload(
      title: "Student's answer sheet",
      hint: 'Choose the completed script (PDF or photo).',
      document: controller.answerSheet,
      isLoading: controller.isChoosing && controller.answerSheet == null,
      onChoose: busy ? null : controller.chooseAnswerSheet,
    );

    final Widget questionPaper = PdfUpload(
      title: 'Question paper',
      hint: 'Choose the paper with the questions and marks. '
          'If it includes the mark scheme or answers, marking follows them.',
      document: controller.questionPaper,
      isLoading: controller.isChoosing && controller.questionPaper == null,
      onChoose: busy ? null : controller.chooseQuestionPaper,
    );

    final Widget guidance = GuidanceInput(
      controller: _guidanceField,
      onChanged: controller.setGuidance,
      onClear: busy ? null : controller.clearGuidance,
      onLoadFile: busy ? null : controller.loadGuidanceFile,
      sourceFile: controller.guidanceFile,
      paperScheme: controller.paperScheme,
    );

    // One line above the command: can the run start, and if not, what is
    // still needed.
    final List<String> missing = <String>[
      if (controller.answerSheet == null) 'the answer sheet',
      if (controller.questionPaper == null) 'the question paper',
    ];
    final (String, ToneKind) readiness = controller.isProcessing
        ? ('Scanning and marking', ToneKind.primary)
        : controller.canCorrect
            ? ('Ready to scan and mark', ToneKind.success)
            : missing.isNotEmpty
                ? ('Needs ${missing.join(' and ')}', ToneKind.neutral)
                : ('', ToneKind.neutral);

    final Widget action = _RailAction(
      readiness: readiness.$1,
      readinessTone: readiness.$2,
      label: 'Scan & mark',
      onCorrect: controller.canCorrect ? controller.startCorrection : null,
      onCancel: controller.isProcessing ? controller.cancelProcessing : null,
    );

    final Widget answerKey = AnswerKeySection(
      teacherKey: controller.teacherKey,
      coverage: controller.keyCoverage,
      reading: controller.isReadingKey,
      paperChosen: controller.questionPaper != null,
      onChoose: busy || controller.questionPaper == null || controller.isReadingKey ? null : controller.chooseAnswerKey,
      onRemove: busy || controller.isReadingKey ? null : controller.removeAnswerKey,
      onReview: busy || controller.keyPaper == null ? null : () => _editAnswerKey(controller),
      aiKey: controller.aiKeyStatus,
      writing: controller.isWritingAiKey,
      writer: controller.keyWriter,
      problem: controller.aiKeyProblem,
      onWrite: busy || controller.questionPaper == null || controller.isWritingAiKey ? null : controller.writeAiKey,
    );

    final Widget strictness = StrictnessSection(
      selected: controller.strictness,
      onChanged: busy ? null : controller.setStrictness,
    );

    final List<Widget> sections = <Widget>[answerSheet, questionPaper, answerKey, strictness, guidance];

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // Below this the setup column and the results no longer fit side by
        // side: the setup goes above, and the page scrolls.
        final bool stacked = constraints.maxWidth < _sideBySideWidth;
        final double paneWidth =
            constraints.maxWidth - AppTheme.floatInset - (stacked ? AppTheme.floatInset : AppTheme.setupWidth);
        final _ResultsPane pane = _results(controller, page, compact: paneWidth < 760);
        final Widget card = AppCard(
          expandChild: true,
          padding: const EdgeInsets.all(AppTheme.pagePadding),
          child: pane.body,
        );
        if (stacked) {
          // Once there is something to show, it comes first: the inputs are
          // chosen by then. The command stays in reach at the foot.
          final bool resultsFirst = controller.isProcessing || controller.assessment != null;
          final Widget results = Padding(
            padding: const EdgeInsets.fromLTRB(AppTheme.floatInset, 0, AppTheme.floatInset, AppTheme.floatInset),
            child: SizedBox(
              height: (constraints.maxHeight - 120).clamp(360.0, 640.0),
              child: card,
            ),
          );
          final Widget setup = _SetupRail(sections: sections, action: const SizedBox.shrink(), scrolls: false);
          // The page scrolls under the toolbar and under the command,
          // pinned in floating glass at the foot.
          return Stack(
            children: <Widget>[
              Positioned.fill(
                child: SingleChildScrollView(
                  padding: EdgeInsets.only(top: AppTheme.underBar, bottom: _stackedFoot.value),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: resultsFirst ? <Widget>[results, setup] : <Widget>[setup, results],
                  ),
                ),
              ),
              Positioned(top: 0, left: 0, right: 0, child: pane.toolbar()),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: MeasureSize(
                  onSize: (Size size) {
                    if (mounted && size.height != _stackedFoot.value) _stackedFoot.value = size.height;
                  },
                  child: _RailFoot(action: action),
                ),
              ),
            ],
          );
        }

        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SizedBox(
              width: AppTheme.setupWidth,
              child: _SetupRail(sections: sections, action: action),
            ),
            Expanded(
              child: Stack(
                children: <Widget>[
                  Positioned.fill(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(0, AppTheme.underBar, AppTheme.floatInset, AppTheme.floatInset),
                      child: card,
                    ),
                  ),
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: pane.toolbar(
                      margin: const EdgeInsets.fromLTRB(0, AppTheme.floatInset, AppTheme.floatInset, 0),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  /// The results pane: the run as it happens, then the script — mapped and
  /// marked.
  _ResultsPane _results(CorrectionController controller, BuildContext page, {required bool compact}) {
    final bool busy = controller.isBusy;
    final ExamAssessment? assessment = controller.assessment;
    final bool watching = controller.isProcessing;
    Widget body;
    final List<Widget> actions;
    if (watching && controller.job == null) {
      // The run has started but nothing has been counted yet.
      body = const SkeletonRows(label: 'Starting to scan');
      actions = const <Widget>[];
    } else if (watching) {
      // Only the panel follows the progress; the rest of the window waits
      // for the next stage.
      body = ListenableBuilder(
        listenable: controller.progress,
        builder: (BuildContext context, _) => ProcessingPanel(job: controller.job!),
      );
      actions = const <Widget>[];
    } else if (assessment != null) {
      body = MappingView(
        assessment: assessment,
        reviews: controller.reviews,
        summary: MarkingRunFeature.mappedSummary(assessment),
        onOpenPages: () => PageInspectorScreen.open(page, assessment),
        onRemark: controller.canCorrect ? controller.startCorrection : null,
        strictness: controller.strictness,
        onStrictness: busy ? null : controller.setStrictness,
      );
      actions = <Widget>[
        OutlinedButton.icon(
          key: const Key('open-pages'),
          onPressed: () => PageInspectorScreen.open(page, assessment),
          icon: const Icon(Icons.find_in_page_outlined, size: 16),
          label: const Text('Pages'),
        ),
        if (assessment.result != null) ...<Widget>[
          const SizedBox(width: 8),
          _ResultActions(
            assessment: assessment,
            compact: compact,
            developerMode: controller.config.developerMode,
            onExport: _export,
            onInspect: () => PageInspectorScreen.open(page, assessment),
            onPublish: !controller.canPublish || busy ? null : () => _publish(controller),
            publishBlocker: controller.currentScript == null
                ? null
                : controller.publishBlocker(controller.currentScript!),
          ),
        ],
      ];
    } else {
      body = _Placeholder(
        icon: Icons.fact_check_outlined,
        message: 'The scanned and marked script will appear here.',
        detail: _EmptyChecklist(
          steps: <({String label, bool done, bool optional})>[
            (label: "Choose the student's answer sheet", done: controller.answerSheet != null, optional: false),
            (label: 'Choose the question paper', done: controller.questionPaper != null, optional: false),
            (label: 'Add your answer key', done: controller.teacherKey != null, optional: true),
          ],
          closing: controller.canCorrect
              ? 'Everything needed is here. Press Scan & mark to start.'
              : 'Choose what is still needed in the panel on the left.',
        ),
      );
      actions = const <Widget>[];
    }

    // What the pane shows changes with a short fade, not a jump.
    final String showing = watching
        ? (controller.job == null ? 'starting' : 'processing')
        : 'script-${identityHashCode(assessment)}';
    final bool still = MediaQuery.maybeDisableAnimationsOf(page) ?? false;
    body = AnimatedSwitcher(
      duration: still ? Duration.zero : AppMotion.normal,
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      layoutBuilder: (Widget? current, List<Widget> previous) =>
          Stack(fit: StackFit.expand, children: <Widget>[...previous, ?current]),
      child: KeyedSubtree(key: ValueKey<String>(showing), child: body),
    );

    return _ResultsPane(
      title: watching ? 'Scanning and marking' : 'Correction result',
      subtitle: watching || assessment == null ? null : _ResultActions.summary(assessment),
      actions: actions,
      body: body,
    );
  }

  /// Below this width the setup column and the results stack.
  static const double _sideBySideWidth = 880;
}

/// The results pane's parts: its toolbar's title and actions, and its body.
class _ResultsPane {
  const _ResultsPane({required this.title, required this.subtitle, required this.actions, required this.body});

  final String title;
  final String? subtitle;
  final List<Widget> actions;
  final Widget body;

  AppToolbar toolbar({EdgeInsets? margin}) => AppToolbar(
        key: const Key('results-toolbar'),
        title: title,
        subtitle: subtitle,
        actions: actions,
        margin: margin ?? const EdgeInsets.fromLTRB(AppTheme.floatInset, AppTheme.floatInset, AppTheme.floatInset, 0),
      );
}

/// Which place beside the rail is showing: the nearest one to the top of
/// the places' navigator, whatever has been opened from it since.
class _PlaceObserver extends NavigatorObserver with ChangeNotifier {
  final List<Route<dynamic>> _stack = <Route<dynamic>>[];

  _Place get place {
    for (final Route<dynamic> route in _stack.reversed) {
      switch (route.settings.name) {
        case StudentStatusScreen.routeName:
          return _Place.students;
        case RequestsScreen.routeName:
          return _Place.requests;
      }
    }
    return _Place.marking;
  }

  void _changed() {
    // Navigators report while they build; the rail follows once they have.
    SchedulerBinding.instance.addPostFrameCallback((_) => notifyListeners());
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.add(route);
    _changed();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.remove(route);
    _changed();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.remove(route);
    _changed();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final int at = oldRoute == null ? -1 : _stack.indexOf(oldRoute);
    if (at >= 0 && newRoute != null) {
      _stack[at] = newRoute;
    } else if (newRoute != null) {
      _stack.add(newRoute);
    }
    _changed();
  }
}

/// What the results pane shows before there is anything to show.
class _Placeholder extends StatelessWidget {
  const _Placeholder({required this.icon, required this.message, this.detail});

  final IconData icon;
  final String message;
  final Widget? detail;

  @override
  Widget build(BuildContext context) {
    final AppColors c = context.colors;
    final Widget? detail = this.detail;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: c.surfaceMuted,
                  border: Border.all(color: c.border),
                  borderRadius: BorderRadius.circular(AppTheme.cardRadius),
                ),
                child: Icon(icon, size: 22, color: c.textMuted),
              ),
              const SizedBox(height: 14),
              Text(message, textAlign: TextAlign.center, style: context.text.titleSmall.copyWith(fontSize: 14)),
              if (detail != null) ...<Widget>[
                const SizedBox(height: 14),
                detail,
              ],
            ],
          ),
        ),
      ),
    );
  }
}
