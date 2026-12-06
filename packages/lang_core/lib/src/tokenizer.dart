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
        // No dictionary match at this position: an unmatched run of
        // the same script is one unknown word, not a pile of single
        // characters. Keeps ありがとう, こんにちは or 勉強 as single
        // surfaces so card generation and word counts describe words,
        // not letters — and so every word in a sentence survives the
        // tokenizer. A dictionary-less machine used to split each
        // unmatched kanji into its own token, which buried the words
        // after the first one.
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
        if (ScriptRanges.isKanji(code)) {
          final runLength = kanjiRunLength(text, cursor);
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
      final continues = ScriptRanges.isKana(c) || c == 0x30FC || c == 0x3005;
      if (!continues) break;
      i++;
    }
    return i - start;
  }

  /// Length of the kanji run that starts at [start].
  ///
  /// Mirrors [hanRunLength]: with no dictionary entry an unmatched
  /// run of kanji is one unknown word, so the whole run becomes one
  /// surface. Kana, punctuation and Latin end the run.
  static int kanjiRunLength(String text, int start) {
    var i = start;
    while (i < text.length && ScriptRanges.isKanji(text[i].runes.first)) {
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
        // Punctuation is its own token, the same way the CJK
        // tokenizers emit it: "hello, world" must yield 'hello', ',',
        // 'world' and not glue the comma onto the word. Word cards and
        // sentence splitting both key off the punctuation token.
        var runStart = 0;
        while (runStart < word.length) {
          final char = word[runStart];
          if (_isPunctuation(char)) {
            tokens.add(
              Token(
                surface: char,
                reading: '',
                definition: '',
                partOfSpeech: 'punctuation',
                startIndex: index + runStart,
                endIndex: index + runStart + 1,
              ),
            );
            runStart++;
            continue;
          }
          var runEnd = runStart;
          while (runEnd < word.length && !_isPunctuation(word[runEnd])) {
            runEnd++;
          }
          final surface = word.substring(runStart, runEnd);
          tokens.add(
            Token(
              surface: surface,
              reading: '',
              definition: '',
              partOfSpeech: 'word',
              startIndex: index + runStart,
              endIndex: index + runEnd,
            ),
          );
          runStart = runEnd;
        }
      }
      index += word.length + 1; // +1 for space
    }
    return tokens;
  }

  /// Whether [char] is punctuation rather than part of a word.
  ///
  /// A run of these becomes its own token; anything between them stays
  /// a word. Apostrophes stay inside a word ("don't"), so contract
  /// forms do not split.
  static bool _isPunctuation(String char) {
    if (char.isEmpty) return false;
    if (char == "'" || char == '\u2019') return false;
    final code = char.runes.first;
    if (_wordChars.contains(code)) return false;
    // Letters, marks, numbers and the underscore are word characters
    // in every script the app supports; anything else separates.
    if (_isLetterMarkOrDigit(code)) return false;
    return true;
  }

  static const Set<int> _wordChars = {
    0x27, // '
    0x2D, // -
  };

  static bool _isLetterMarkOrDigit(int code) =>
      (code >= 0x30 && code <= 0x39) || // 0-9
      (code >= 0x41 && code <= 0x5A) || // A-Z
      (code >= 0x61 && code <= 0x7A) || // a-z
      (code >= 0xC0 && code <= 0x24F) || // Latin-1 + Latin Extended
      (code >= 0x370 && code <= 0x3FF) || // Greek
      (code >= 0x400 && code <= 0x4FF) || // Cyrillic
      (code >= 0x590 && code <= 0x5FF) || // Hebrew
      (code >= 0x600 && code <= 0x6FF) || // Arabic
      (code >= 0x900 && code <= 0x97F) || // Devanagari
      (code >= 0xE00 && code <= 0xE7F) || // Thai
      (code >= 0x3000 && code <= 0x303F) || // CJK punctuation
      (code >= 0x2000 && code <= 0x206F) || // General punctuation
      (code >= 0x0300 && code <= 0x036F); // combining marks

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
