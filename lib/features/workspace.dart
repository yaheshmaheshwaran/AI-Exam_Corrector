import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:exam_corrector/core/async/cancellation.dart';
import 'package:exam_corrector/ai/ai_settings.dart';
import 'package:exam_corrector/ai/llm_client.dart';
import 'package:exam_corrector/ai/model_roles.dart';
import 'package:exam_corrector/ai/providers.dart';
import 'package:exam_corrector/ai/usage.dart';
import 'package:exam_corrector/core/config/app_config.dart';
import 'package:exam_corrector/domain/exam_assessment.dart';
import 'package:exam_corrector/domain/exam_document.dart';
import 'package:exam_corrector/domain/processing_job.dart';
import 'package:exam_corrector/domain/question_paper.dart';
import 'package:exam_corrector/domain/teacher_review.dart';
import 'package:exam_corrector/models/correction_result.dart';
import 'package:exam_corrector/models/marking_guidance.dart';
import 'package:exam_corrector/marking/marking_pipeline.dart';
import 'package:exam_corrector/marking/marking_settings.dart';
import 'package:exam_corrector/marking/rubric/strictness.dart';
import 'package:exam_corrector/services/document_inspector.dart';
import 'package:exam_corrector/services/export/report_exporter.dart';
import 'package:exam_corrector/services/file_picker_service.dart';
import 'package:exam_corrector/services/document_text_reader.dart';
import 'package:exam_corrector/services/pdf_service.dart';
import 'package:exam_corrector/services/results/results_repository.dart';
import 'package:exam_corrector/services/settings_store.dart';
import 'package:exam_corrector/state/marked_script.dart';

/// What every feature of the marking workflow shares: the services, the
/// script and the question paper, the run in progress, and the status line.
///
/// The flow is one: scan → map → answer key → mark → check. Each feature —
/// choosing documents, the answer key, publishing, the run, review, export,
/// settings — is a mixin on this class in `lib/features/`, holding its own
/// state. What one feature needs from another is declared here as an
/// abstract hook, so the coupling between them is explicit.
abstract class Workspace extends ChangeNotifier {
  Workspace({
    required AppConfig config,
    required AiSettings ai,
    required MarkingPipeline Function() pipeline,
    DocumentInspector inspector = const LocalDocumentInspector(),
    FilePickerService filePicker = const FilePickerService(),
    SettingsStore settings = const SettingsStore(),
    PdfService pdfService = const PdfService(),
    DocumentTextReader keyReader = const DocumentTextReader(),
    ReportExporter exporter = const ReportExporter(),
    this.usage,
    ResultsRepository? results,
    Future<({bool ok, String message})> Function(AiSettings ai, String model)? modelCheck,
    Future<AiSettings> Function(SettingsStore settings)? aiLoader,
    DateTime Function()? clock,
  })  : modelCheckFn = modelCheck ?? _checkModel,
        loadAiSettings = aiLoader ?? _loadAi,
        aiSettings = ai,
        clockNow = clock ?? DateTime.now,
        appConfig = config,
        resultsStore = results,
        pipelineOf = pipeline,
        documentInspector = inspector,
        picker = filePicker,
        settingsStore = settings,
        pdfReader = pdfService,
        keyTextReader = keyReader,
        reportExporter = exporter {
    _sayIfNotReady();
  }

  /// Puts the reason in the status bar while nothing can run.
  void _sayIfNotReady() {
    if (!aiSettings.hasOcrServer) {
      statusText = notReadyMessage;
    } else if (!aiSettings.hasModelAccess) {
      statusText = AiSettings.notReadyMessage;
    } else {
      return;
    }
    statusError = true;
  }

  final MarkingPipeline Function() pipelineOf;

  final Future<({bool ok, String message})> Function(AiSettings ai, String model) modelCheckFn;

  /// Reads the AI settings afresh after Settings are saved.
  final Future<AiSettings> Function(SettingsStore settings) loadAiSettings;

  static Future<AiSettings> _loadAi(SettingsStore settings) => AiSettings.load(settings: settings);

  static Future<({bool ok, String message})> _checkModel(AiSettings ai, String model) =>
      LlmClient(() => ai).check(model);
  final DateTime Function() clockNow;



  /// What the teacher is told while no reading server is set.
  static const String notReadyMessage =
      'Paste the reading server address in Settings → Reading server to scan and mark. '
      'The Kaggle notebook prints it when it starts.';
  final DocumentInspector documentInspector;
  final FilePickerService picker;
  final SettingsStore settingsStore;
  final PdfService pdfReader;
  final DocumentTextReader keyTextReader;
  final ReportExporter reportExporter;


  /// The results database students read and raise corrections in; null
  /// where not wired up.
  final ResultsRepository? resultsStore;


  /// How much the AI has been asked today, and whether it is working,
  /// waiting out a rate limit or out of quota; null where not wired up.
  final UsageMonitor? usage;

  AppConfig appConfig;
  AppConfig get config => appConfig;

  /// Where each model runs and which models do each job.
  AiSettings aiSettings;
  AiSettings get ai => aiSettings;

  /// The marking models, first choice first.
  List<String> get markersInUse => aiSettings.roles.chain(ModelRole.marker);

  /// Where the saved settings live, for the Settings dialog to show.
  String get settingsLocation => settingsStore.location;

  /// The student's script: none, or one.
  final List<MarkedScript> scriptList = <MarkedScript>[];
  int shownIndex = 0;
  SelectedDocument? chosenPaper;
  MarkingGuidance chosenGuidance = const MarkingGuidance.none();

  String? chosenGuidanceFile;

  /// How strictly the chosen paper is marked; Medium until the teacher
  /// chooses.
  MarkingStrictness paperStrictness = MarkingStrictness.medium;

  ProcessingJob? currentJob;
  final Pulse progressPulse = Pulse();
  ProcessingJob? resumable;

  CancellationToken? runToken;
  bool choosing = false;

  String statusText = 'Ready.';
  bool statusError = false;
  String? pendingErrorText;

  /// The student's script, when chosen: a list of none or one.
  List<MarkedScript> get scripts => List<MarkedScript>.unmodifiable(scriptList);

  /// The script whose results are on screen.
  MarkedScript? get currentScript =>
      scriptList.isEmpty ? null : scriptList[shownIndex.clamp(0, scriptList.length - 1)];

  int get currentIndex => shownIndex;

  SelectedDocument? get answerSheet => currentScript?.document;

  /// The authority for which questions exist, their sections and marks.
  SelectedDocument? get questionPaper => chosenPaper;


  MarkingGuidance get guidance => chosenGuidance;

  /// The file the guidance was loaded from, if it was.
  String? get guidanceFile => chosenGuidanceFile;

  /// How much of the question paper carries its own printed mark scheme —
  /// known once the paper has been read, and null when it prints none.
  ({int withScheme, int questions})? get paperScheme {
    final QuestionPaper? paper = scriptList
        .map((MarkedScript s) => s.assessment?.questionPaper)
        .nonNulls
        .firstOrNull;
    if (paper == null || !paper.hasMarkScheme) return null;
    return (withScheme: paper.markSchemeCount, questions: paper.markable.length);
  }

  /// The correction in progress, or the last one.
  ProcessingJob? get job => currentJob;

  /// Fires as a correction moves within a stage — often. Only what shows
  /// the progress ([job], [statusMessage]) listens here; everything else
  /// listens to the controller, which fires when a job or stage begins.
  Listenable get progress => progressPulse;

  @override
  void dispose() {
    progressPulse.dispose();
    super.dispose();
  }


  /// A saved, unfinished run of the chosen pair of documents.
  ProcessingJob? get resumableJob => resumable;

  ExamAssessment? get assessment => currentScript?.assessment;
  CorrectionResult? get result => assessment?.result;
  TeacherReviewBook get reviews => currentScript?.reviews ?? const TeacherReviewBook();

  /// The teacher's readings of regions, keyed by region ID.
  Map<String, String> get transcriptions =>
      currentScript?.transcriptions ?? const <String, String>{};

  /// Transcriptions were corrected since the paper was last marked.
  bool get hasPendingCorrections => currentScript?.correctionsPending ?? false;

  String get statusMessage => statusText;
  bool get statusIsError => statusError;

  /// An error worth interrupting the teacher for. Cleared once shown.
  String? get pendingError => pendingErrorText;

  bool get isProcessing => runToken != null;
  bool get isChoosing => choosing;
  bool get isBusy => isProcessing || choosing;

  /// Kept for the status bar: marking is the long wait the teacher sees.
  bool get isCorrecting => isProcessing;

  bool get canCorrect =>
      scriptList.isNotEmpty && chosenPaper != null && !isBusy;

  // --------------------------------------------------------------------------

  void clearError() {
    if (pendingErrorText == null) return;
    pendingErrorText = null;
    notifyListeners();
  }

  void setStatus(String message) {
    statusText = message;
    statusError = false;
    notifyListeners();
  }

  void fail(String status, String detail) {
    statusText = status;
    statusError = true;
    pendingErrorText = detail;
    notifyListeners();
  }

  void raiseError(String detail) {
    pendingErrorText = detail;
    notifyListeners();
  }

  // --------------------------------------------------------------------------
  // Shared helpers
  // --------------------------------------------------------------------------

  /// How the pipeline marks: the AI settings, with the teacher's review
  /// threshold.
  MarkingSettings get markingSettings => MarkingSettings(ai: aiSettings, reviewThreshold: appConfig.reviewThreshold);

  /// [model] as the teacher reads it: where it runs, and its name.
  String modelLabel(String model) {
    final ModelProvider? provider = aiSettings.providers.of(model);
    final String name = provider == null ? model : provider.modelId(model);
    return provider == null ? name : '${provider.label} ($name)';
  }

  Future<String?> writeFile(String path, String content) async {
    try {
      await File(path).writeAsString(content);
      setStatus('Report saved to $path.');
      return path;
    } on IOException catch (error) {
      fail('The report could not be saved.', '$error');
      return null;
    }
  }

  String describe(SelectedDocument document) {
    final String pages = '${document.pageCount} page${document.pageCount == 1 ? '' : 's'}';
    final String kind = switch (document.source) {
      DocumentSource.textLayer => 'typed',
      DocumentSource.scanned => 'scanned',
      DocumentSource.mixed => 'part typed, part scanned',
      DocumentSource.image => 'photograph',
    };
    return '${document.fileName}, $pages, $kind';
  }

  // --------------------------------------------------------------------------
  // What one feature asks of another — implemented by the feature named.
  // --------------------------------------------------------------------------

  /// The saved reviews, corrections and assignments of [script] (inputs).
  @protected
  Future<void> loadSavedWork(MarkedScript script);

  /// An unfinished run of the chosen documents, to offer resuming (inputs).
  @protected
  Future<void> loadResumable();

  /// The teacher's own key for the chosen paper (answer key).
  @protected
  Future<void> loadTeacherKey();

  /// The chosen paper's marking strictness (strictness).
  @protected
  Future<void> loadStrictness();

  /// Scans and marks the script on screen (marking run).
  Future<void> startCorrection();

  /// Who wrote the AI's key and whether it was checked (answer key).
  @protected
  Future<void> refreshAiKey();

  /// Saves [script]'s reviews (review).
  @protected
  Future<void> persistReviews(MarkedScript script);

  /// Runs the pipeline for one script (marking run).
  @protected
  Future<ExamAssessment?> runScript(MarkedScript script, CancellationToken token);

}

class Pulse extends ChangeNotifier {
  void pulse() => notifyListeners();
}
