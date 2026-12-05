/// Checks on what the AI says it saw, against what the student wrote: rules
/// the AI cannot talk its way past.
class EvidenceCheck {
  const EvidenceCheck._();

  /// The answer as quotes are checked against: crossed-out words removed —
  /// they earn nothing — and only letters and digits kept, so spacing, case,
  /// punctuation and a diagram's markup (`A[Sensor<br>…] --> B[…]`) do not
  /// stand between a quote and the words it quotes.
  static String counted(String answer) => plain(answer.replaceAll(RegExp(r'~~.+?~~', dotAll: true), ' '));

  /// [text] as letters and digits, single-spaced.
  static String plain(String text) => text
      .toLowerCase()
      .replaceAll(RegExp(r'<[^>]*>'), ' ')
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .trim();

  static List<String> _words(String text) =>
      plain(text).split(' ').where((String w) => w.length > 1 || RegExp(r'\d').hasMatch(w)).toList();

  /// Whether [quote] is in [answer]: word for word, or — machine reading and
  /// a model's copying are not exact — with at least 85% of its words there.
  /// A quote may skip text with `...`; each piece must be found.
  static bool quoteFound(String quote, String answer) {
    final String text = counted(answer);
    final List<String> pieces = quote
        .split(RegExp(r'\.\.\.|…'))
        .map((String p) => p.trim())
        .where((String p) => _words(p).isNotEmpty)
        .toList();
    if (pieces.isEmpty) return false;
    final Set<String> present = _words(text).toSet();
    for (final String piece in pieces) {
      if (text.contains(plain(piece))) continue;
      final List<String> words = _words(piece);
      final int found = words.where(present.contains).length;
      if (found / words.length < 0.85) return false;
    }
    return true;
  }

  /// Whether the answer only copies the question: nearly every word of it is
  /// the question's own, with almost nothing added. Such an answer earns
  /// nothing, and no model is asked.
  static bool copiesQuestion(String answer, String question) {
    // Bare numbers — the question's own label — are not words of an answer.
    final List<String> written = <String>[
      for (final String w in _words(counted(answer)))
        if (!RegExp(r'^\d+$').hasMatch(w)) w,
    ];
    if (written.isEmpty) return false;
    final Set<String> asked = _words(question).toSet();
    final int added = written.where((String w) => !asked.contains(w)).length;
    return added < 6 && added / written.length < 0.1;
  }

  /// The answer as identical answers are recognised across scripts.
  static String fingerprintText(String answer) => counted(answer);
}
