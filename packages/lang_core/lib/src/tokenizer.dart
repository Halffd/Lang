import 'dart:async';

import 'dictionary_db.dart';
import 'language_detector.dart';
import 'script_ranges.dart';
import 'sentence.dart';
import 'token.dart';

/// Dictionary-backed segmentation: longest-prefix match over
/// [DictionaryDb] for Japanese, script-based segmentation for Chinese
/// and Korean, whitespace words for Latin-script languages.
///
/// Pure Dart. The host supplies the dictionary surface and optionally a
/// [Deconjugator]; everything else is self-contained.
class Tokenizer {
  final DictionaryDb? db;
  final LanguageDetector detector;
  final Deconjugator? deconjugator;

  Tokenizer({this.db, LanguageDetector? detector, this.deconjugator})
      : detector = detector ?? LanguageDetector();

  /// ISO 639-1 code for [text] — the same detector [tokenize] uses, so
  /// call sites keep lookup and tokenization in sync.
  String detectLanguage(String text) =>
      text.isEmpty ? 'en' : detector.detect(text);

  Future<List<Token>> tokenize(String text) async {
    if (text.isEmpty) return [];

    switch (detectLanguage(text)) {
      case 'ja':
        return _tokenizeJapanese(text);
      case 'zh':
        return _tokenizeChinese(text);
      case 'ko':
        return _tokenizeKorean(text);
      default:
        return _tokenizeEuropean(text);
    }
  }

  /// Tokenize [text] and group the tokens into sentences in one pass.
  ///
  /// Chinese keeps its punctuation tokens here (the tokenizer emits
  /// them as `partOfSpeech: 'punctuation'`), which is what makes
  /// sentence splitting work for Chinese at all — the plain [tokenize]
  /// list already carries them.
  Future<List<TextSentence>> segment(
    String text, {
    SentenceSplitOptions options = const SentenceSplitOptions(),
  }) async {
    final tokens = await tokenize(text);
    return splitTokensIntoSentences(tokens, options: options);
  }

  /// Map every distinct token surface to the sentence that contains
  /// its first occurrence. This is the lookup the analyzer uses to
  /// attach a context sentence to each word card — keyed by the
  /// single token surface, not the whole sentence run.
  static Map<String, String> surfaceToSentence(List<TextSentence> sentences) {
    final map = <String, String>{};
    for (final sentence in sentences) {
      for (final token in sentence.tokens) {
        final surface = token.surface.trim();
        if (surface.isEmpty || map.containsKey(surface)) continue;
        map[surface] = sentence.text;
      }
    }
    return map;
  }

  /// Japanese: longest dictionary match wins (up to 10 characters);
  /// falls back to single characters when nothing matches.
  Future<List<Token>> _tokenizeJapanese(String text) async {
    final List<Token> tokens = [];
    int cursor = 0;

    while (cursor < text.length) {
      final char = text[cursor];
      final code = char.runes.first;
      if (!ScriptRanges.isKana(code) && !ScriptRanges.isKanji(code)) {
        tokens.add(
          Token(
            surface: char,
            reading: '',
            definition: '',
            partOfSpeech: 'punctuation',
            startIndex: cursor,
            endIndex: cursor + 1,
          ),
        );
        cursor++;
        continue;
      }

      var matchFound = false;
      var maxLength = 10;
      if (cursor + maxLength > text.length) {
        maxLength = text.length - cursor;
      }

      final candidates = <String>[
        for (var i = maxLength; i >= 1; i--) text.substring(cursor, cursor + i),
      ];

      final match = await db?.longestMatch(candidates);
      if (match != null) {
        // The match covers [match.length] source characters: the term
        // length for a term match, the kana length for a reading match
        // (かいどく → 解読), where the kanji term is shorter/longer
        // than the kana surface it matched.
        final termLen = match.length;
        tokens.add(
          Token(
            surface: text.substring(cursor, cursor + termLen),
            reading: match.reading,
            definition: match.definition,
            partOfSpeech: 'word',
            startIndex: cursor,
            endIndex: cursor + termLen,
            tags: match.tags,
          ),
        );
        cursor += termLen;
        matchFound = true;
      }

      // De-conjugation fallback: no direct match — try base forms of
      // the longest unmatched candidates (e.g. 食べて → 食べる).
      if (!matchFound && deconjugator != null && candidates.isNotEmpty) {
        for (final candidate in candidates) {
          if (candidate.length < 2) continue;
          for (final form in deconjugator!.deconjugate(candidate)) {
            if (form == candidate) continue;
            final base = await db?.exactMatch(form);
            if (base != null) {
              tokens.add(
                Token(
                  surface: candidate,
                  reading: base.reading,
                  definition: base.definition,
                  partOfSpeech: 'word',
                  startIndex: cursor,
                  endIndex: cursor + candidate.length,
                  tags: base.tags,
                  deconjugatedFrom: form,
                ),
              );
              cursor += candidate.length;
              matchFound = true;
              break;
            }
          }
          if (matchFound) break;
        }
      }

      if (!matchFound) {
        // No dictionary match at this position: an unmatched kana run
        // is one unknown word, not a pile of single characters. Keeps
        // ありがとう, こんにちは or すごい as single surfaces so card
        // generation and word counts describe words, not letters.
        final code = char.runes.first;
        if (ScriptRanges.isKana(code)) {
          final runLength = kanaRunLength(text, cursor);
          tokens.add(
            Token(
              surface: text.substring(cursor, cursor + runLength),
              reading: '',
              definition: '',
              partOfSpeech: 'character',
              startIndex: cursor,
              endIndex: cursor + runLength,
            ),
          );
          cursor += runLength;
          continue;
        }
        tokens.add(
          Token(
            surface: char,
            reading: '',
            definition: '',
            partOfSpeech: 'character',
            startIndex: cursor,
            endIndex: cursor + 1,
          ),
        );
        cursor++;
      }
    }

    return tokens;
  }

  /// Length of the kana run that starts at [start].
  ///
  /// Skips the prolonged sound mark and iteration marks (ー, 々), which
  /// continue a kana word rather than start a new token. Punctuation
  /// and kanji end the run.
  static int kanaRunLength(String text, int start) {
    var i = start;
    while (i < text.length) {
      final c = text[i].runes.first;
      final continues =
          ScriptRanges.isKana(c) || c == 0x30FC || c == 0x3005;
      if (!continues) break;
      i++;
    }
    return i - start;
  }

  /// Chinese: longest dictionary match up to 3 characters when a
  /// dictionary is wired, single characters otherwise.
  ///
  /// Punctuation is emitted as its own token so sentence splitting
  /// can see 。！？ — dropping it used to fuse whole paragraphs into
  /// one sentence.
  Future<List<Token>> _tokenizeChinese(String text) async {
    final tokens = <Token>[];
    var cursor = 0;

    while (cursor < text.length) {
      final char = text[cursor];
      if (!ScriptRanges.containsChinese(char)) {
        tokens.add(
          Token(
            surface: char,
            reading: '',
            definition: '',
            partOfSpeech: 'punctuation',
            startIndex: cursor,
            endIndex: cursor + 1,
          ),
        );
        cursor++;
        continue;
      }

      var matched = false;
      if (db != null) {
        var maxLength = 3; // zh words are typically 1-3 characters
        if (cursor + maxLength > text.length) {
          maxLength = text.length - cursor;
        }
        final candidates = <String>[
          for (var i = maxLength; i >= 1; i--)
            text.substring(cursor, cursor + i),
        ];
        final match = await db!.longestMatch(candidates);
        if (match != null) {
          // A reading match covers [match.length] source characters, not
          // the term length — slice the surface from the source text.
          final len = match.length;
          tokens.add(
            Token(
              surface: text.substring(cursor, cursor + len),
              reading: match.reading,
              definition: match.definition,
              partOfSpeech: 'word',
              startIndex: cursor,
              endIndex: cursor + len,
              tags: match.tags,
            ),
          );
          cursor += len;
          matched = true;
        }
      }

      if (!matched) {
        // No dictionary match: an unmatched run of Han characters is
        // one unknown word, not a pile of single characters. Keeps
        // 你好 or 中文 as single surfaces so card generation and word
        // counts describe words, not letters.
        final code = char.runes.first;
        if (ScriptRanges.containsChinese(char)) {
          final runLength = hanRunLength(text, cursor);
          tokens.add(
            Token(
              surface: text.substring(cursor, cursor + runLength),
              reading: '',
              definition: '',
              partOfSpeech: 'character',
              startIndex: cursor,
              endIndex: cursor + runLength,
            ),
          );
          cursor += runLength;
          continue;
        }
        tokens.add(
          Token(
            surface: char,
            reading: '',
            definition: '',
            partOfSpeech: 'character',
            startIndex: cursor,
            endIndex: cursor + 1,
          ),
        );
        cursor++;
      }
    }
    return tokens;
  }

  /// Length of the Han run that starts at [start]. Punctuation and
  /// non-Han characters end the run.
  static int hanRunLength(String text, int start) {
    var i = start;
    while (i < text.length && ScriptRanges.containsChinese(text[i])) {
      i++;
    }
    return i - start;
  }

  List<Token> _tokenizeKorean(String text) {
    final tokens = <Token>[];
    for (var i = 0; i < text.length; i++) {
      tokens.add(
        Token(
          surface: text[i],
          reading: '',
          definition: '',
          partOfSpeech: 'character',
          startIndex: i,
          endIndex: i + 1,
        ),
      );
    }
    return tokens;
  }

  List<Token> _tokenizeEuropean(String text) {
    final tokens = <Token>[];
    final words = text.split(RegExp(r'\s+'));
    var index = 0;

    for (final word in words) {
      if (word.isNotEmpty) {
        tokens.add(
          Token(
            surface: word,
            reading: '',
            definition: '',
            partOfSpeech: 'word',
            startIndex: index,
            endIndex: index + word.length,
          ),
        );
      }
      index += word.length + 1; // +1 for space
    }
    return tokens;
  }

  /// Maps surface → sentence for the analyzed words.
  ///
  /// Gaps between tokens (whitespace in Latin-script text) render as a
  /// single space in the sentence value; CJK tokens abut with no gaps,
  /// so Japanese behavior is unchanged.
  ///
  /// Legacy shape kept for compatibility: keys are the concatenated
  /// token surfaces of a whole sentence run. New code should use
  /// [segment] + [surfaceToSentence], which key each word surface to
  /// its sentence — the shape the analyzer needs.
  Map<String, String> splitSentences(
    List<Token> tokens, {
    SentenceSplitOptions options = const SentenceSplitOptions(),
  }) {
    final sentences = splitTokensIntoSentences(tokens, options: options);
    final map = <String, String>{};
    for (final sentence in sentences) {
      // concatenated surfaces, no inter-token spaces
      final key = sentence.tokens.map((t) => t.surface).join().trim();
      if (key.isEmpty || map.containsKey(key)) continue;
      map[key] = sentence.text;
    }
    return map;
  }
}
