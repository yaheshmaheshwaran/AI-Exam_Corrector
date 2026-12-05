/// The jobs a model does in Marklume. Pages are read by the OCR server, not
/// by a model here.
enum ModelRole {
  /// Once per exam: structuring a question paper the rules cannot read,
  /// writing the answer key, matching the teacher's key.
  prep('exam preparation', 'EXAM_CORRECTOR_PREP_MODELS'),

  /// Every student: marking the answers against the key. One model marks a
  /// whole script.
  marker('marking', 'EXAM_CORRECTOR_MARKER_MODELS'),

  /// Every student: a second model, from another family, checks the
  /// marker's marks. A disagreement goes back to the marker once, then to the
  /// teacher.
  checker('checking', 'EXAM_CORRECTOR_CHECKER_MODELS');

  const ModelRole(this.label, this.settingName);

  final String label;

  /// The setting that lists its models, comma-separated, first choice first.
  final String settingName;
}

/// Which models do each job, first choice first; the rest are backups, used
/// in order when one is out of allowance or not answering.
class ModelRoles {
  const ModelRoles({
    required this.prep,
    required this.marker,
    this.checker = const <String>[],
  });

  final List<String> prep;
  final List<String> marker;

  /// No checker: marks are not checked by a second model.
  final List<String> checker;

  /// Chosen on 2026-12-04, free tiers only: everything on Groq — the key,
  /// once per exam, by gpt-oss-120b, with Qwen3.8-27b when its daily budget
  /// is spent; marking by gpt-oss-120b (closest to the examiner in the test,
  /// the same mark twice, about a minute a script), checked by Qwen3.8-27b
  /// (another family, its own allowance).
  static const ModelRoles defaults = ModelRoles(
    prep: <String>['groq/openai/gpt-oss-120b', 'groq/qwen/qwen3.8-27b'],
    marker: <String>['groq/openai/gpt-oss-120b'],
    checker: <String>['groq/qwen/qwen3.8-27b'],
  );

  List<String> chain(ModelRole role) => switch (role) {
        ModelRole.prep => prep,
        ModelRole.marker => marker,
        ModelRole.checker => checker,
      };

  ModelRoles withChain(ModelRole role, List<String> models) => ModelRoles(
        prep: role == ModelRole.prep ? models : prep,
        marker: role == ModelRole.marker ? models : marker,
        checker: role == ModelRole.checker ? models : checker,
      );

  /// Reads each role's list from settings; a role not set keeps its default.
  static ModelRoles fromSettings(String? Function(String key) read) {
    ModelRoles roles = defaults;
    for (final ModelRole role in ModelRole.values) {
      final List<String> models = parseList(read(role.settingName) ?? '');
      if (models.isNotEmpty) roles = roles.withChain(role, models);
    }
    return roles;
  }

  static List<String> parseList(String value) =>
      value.split(',').map((String model) => model.trim()).where((String model) => model.isNotEmpty).toList();
}
