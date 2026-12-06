import 'package:flutter/foundation.dart';

import 'package:lang/core/services/lookup_service.dart';
import 'package:lang/domain/entities/analyzed_word.dart';

/// What a worker asks the generator to do.
enum WordCardLayout {
  /// No side-by-side: each recognized word is replaced by its card.
  inline,

  /// Side-by-side on: cards go in a panel beside the transcript.
  panel,
}

/// Outcome of one generation pass.
class WordCardResult {
  const WordCardResult({
    required this.cards,
    required this.newCards,
    required this.texts,
  });

  const WordCardResult.empty()
    : cards = const [],
      newCards = const [],
      texts = const [];

  /// Every card the deck holds after this pass (older ones included).
  final List<AnalyzedWord> cards;

  /// Only the cards this pass produced, in generation order.
  final List<AnalyzedWord> newCards;

  /// Text blocks per card, pre-joined for the layout: the surface word,
  /// its reading and its first definition. Kept parallel to [cards].
  final List<String> texts;

  bool get isEmpty => cards.isEmpty;
}

/// Turns recognized speech or OCR text into dictionary word cards.
///
/// The two recording screens need the same pipeline — tokenize, enrich,
/// dedupe against an existing deck — and each was wiring it by hand, so
/// the dedupe rule and the deck cap lived in two places (and the OCR
/// screen had none of it). This class owns the pipeline for both.
///
/// It is a plain service, not a widget: the caller drives when a pass
/// happens (per segment for speech, per recognised block for OCR) and
/// decides how the result is laid out.
class WordCardGenerator {
  WordCardGenerator({LookupService? lookup})
    : _lookup = lookup ?? LookupService.instance;

  final LookupService _lookup;

  /// Deck cap: a long recording produces words without end, and the
  /// panels are only readable for a few hundred cards.
  static const int maxDeck = 100;

  /// Surfaces a card was already produced for in the caller's deck.
  final Set<String> _seen = <String>{};

  /// The deck, oldest first.
  final List<AnalyzedWord> _cards = <AnalyzedWord>[];

  List<AnalyzedWord> get cards => List.unmodifiable(_cards);
  bool get isEmpty => _cards.isEmpty;
  int get length => _cards.length;

  /// True while a pass is running, so a burst of segments does not run
  /// several generations at once.
  bool get isGenerating => _generating;
  bool _generating = false;

  /// Generate cards for [text] and merge them into the deck.
  ///
  /// Returns the new cards only; the caller that needs the whole deck
  /// reads [cards]. [language] is the recording language, which decides
  /// the tokenizer; [wiktionaryOverride] is the setting that picks the
  /// Wiktionary language for space-separated languages.
  ///
  /// Already-seen surfaces are excluded before the lookup, so a repeated
  /// word costs nothing.
  Future<WordCardResult> generate(
    String text,
    String language, {
    String wiktionaryOverride = 'auto',
  }) async {
    final source = text.trim();
    if (source.isEmpty) return const WordCardResult.empty();
    if (_generating) return const WordCardResult.empty();
    _generating = true;
    try {
      final produced = await _lookup.generateWordCards(
        source,
        language,
        wiktionaryOverride: wiktionaryOverride,
        excludeWords: _seen,
        // Never ask for more than the deck can still take.
        limit: maxDeck - _cards.length,
      );
      final newCards = <AnalyzedWord>[];
      for (final card in produced) {
        // excludeWords filters surfaces before the lookup, but the
        // lemma can differ from the surface, so the check stays.
        if (!_seen.add(card.word)) continue;
        _cards.add(card);
        newCards.add(card);
      }
      // Trim the oldest when a burst pushes past the cap.
      if (_cards.length > maxDeck) {
        _cards.removeRange(0, _cards.length - maxDeck);
      }
      return WordCardResult(
        cards: List.unmodifiable(_cards),
        newCards: newCards,
        texts: textsFor(_cards),
      );
    } finally {
      _generating = false;
    }
  }

  /// Flush the deck.
  void clear() {
    _cards.clear();
    _seen.clear();
  }

  /// Text for each card in [cards]: word, reading and first definition.
  ///
  /// Parallel to the input, so a layout can zip a card to its label.
  /// A card the dictionary could not define still shows its word.
  static List<String> textsFor(List<AnalyzedWord> cards) {
    final out = <String>[];
    for (final card in cards) {
      final reading = card.reading;
      final first = _firstDefinition(card);
      out.add(
        [
          card.word,
          if (reading != null && reading.isNotEmpty) reading,
          if (first != null && first.isNotEmpty) first,
        ].join(' · '),
      );
    }
    return out;
  }

  /// First definition a card carries, whichever source filled it in.
  ///
  /// AnalyzedWord holds definitions in several source-specific lists
  /// (local dictionary, ichi.moe, Wiktionary), and a card has exactly
  /// one of them.
  static String? _firstDefinition(AnalyzedWord card) {
    final local = card.localDefinitions;
    if (local.isNotEmpty) {
      final text = local.first['definition']?.toString();
      if (text != null && text.isNotEmpty) return text.split('||').first;
    }
    if (card.ichiMoeDefinitions.isNotEmpty)
      return card.ichiMoeDefinitions.first;
    if (card.wiktionaryDefinitions.isNotEmpty) {
      return card.wiktionaryDefinitions.first;
    }
    return null;
  }
}

/// Merges two decks, newest first wins on a shared word.
List<AnalyzedWord> mergeWordDecks(List<AnalyzedWord> a, List<AnalyzedWord> b) {
  final seen = <String>{};
  final out = <AnalyzedWord>[];
  for (final card in [...a, ...b]) {
    if (seen.add(card.word)) out.add(card);
  }
  return out;
}
