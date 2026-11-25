import 'token.dart';

/// One sentence produced by [Tokenizer.segment]: its display text and
/// the tokens that made it up.
class TextSentence {
  /// Sentence text with inter-token gaps rendered as spaces (CJK
  /// tokens abut, so Japanese keeps its original look).
  final String text;

  /// Tokens in text order, including the terminator token.
  final List<Token> tokens;

  const TextSentence({required this.text, required this.tokens});
}

/// Configuration for sentence segmentation.
///
/// `split: false` puts the whole text into one sentence — the "no
/// sentences separated" mode. [terminators] replaces the hardcoded
/// break set; an empty list behaves like `split: false`.
class SentenceSplitOptions {
  /// Characters that end a sentence when a token's surface contains
  /// any of them.
  final List<String> terminators;

  /// When false, the token run is emitted as a single sentence.
  final bool split;

  static const List<String> defaultTerminators = <String>[
    '。',
    '！',
    '？',
    '‼',
    '⁇',
    '⁈',
    '⁉',
    '｡',
    '．',
    '.',
    '!',
    '?',
  ];

  const SentenceSplitOptions({
    this.terminators = defaultTerminators,
    this.split = true,
  });

  const SentenceSplitOptions.disabled()
      : this(terminators: const [], split: false);

  /// True when [surface] ends the current sentence.
  bool isTerminator(String surface) {
    if (!split) return false;
    for (final t in terminators) {
      if (t.isEmpty) continue;
      if (surface.contains(t)) return true;
    }
    return false;
  }
}

/// Group [tokens] into [TextSentence]s.
///
/// Terminators are detected on token surfaces (a punctuation token
/// such as '。' ends the run; 'She said "Hi!"' ends inside the word
/// token). Latin-script text keeps inter-token gaps as single spaces;
/// CJK tokens abut unchanged.
List<TextSentence> splitTokensIntoSentences(
  List<Token> tokens, {
  SentenceSplitOptions options = const SentenceSplitOptions(),
}) {
  final sentences = <TextSentence>[];
  final run = <Token>[];
  final text = StringBuffer();
  var previousEnd = -1;

  void flush() {
    if (run.isEmpty) return;
    sentences
        .add(TextSentence(text: text.toString().trim(), tokens: List.of(run)));
    run.clear();
    text.clear();
    previousEnd = -1;
  }

  for (final token in tokens) {
    if (previousEnd >= 0 && token.startIndex > previousEnd) {
      text.write(' ');
    }
    previousEnd = token.endIndex;

    run.add(token);
    text.write(token.surface);

    if (options.isTerminator(token.surface)) flush();
  }
  flush();

  return sentences;
}
