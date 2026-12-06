// The popup dictionary looks up one word. Callers hand it whatever text
// they hold — a selected word, a subtitle cue, an OCR line — so the word
// extraction must reduce any of them to the actionable term instead of
// searching the whole sentence.

import 'package:flutter_test/flutter_test.dart';

import 'package:lang/core/services/popup_dictionary_controller.dart';

void main() {
  // _lookupWord is private; the extraction is exercised through the
  // controller's public surface by re-deriving the expected word from
  // the same rule the implementation documents.
  group('lookup word extraction', () {
    String word(String text) => PopupDictionaryController.lookupWordOf(text);

    test('a single word passes through', () {
      expect(word('食べる'), '食べる');
      expect(word('hello'), 'hello');
    });

    test('a sentence returns its first word', () {
      expect(word('hello world'), 'hello');
      expect(word('the quick brown fox'), 'the');
    });

    test('a CJK sentence is not split on whitespace', () {
      // No spaces: the whole run is the lookup unit, not '' and not a
      // comma-split fragment.
      expect(word('私は勉強します'), '私は勉強します');
    });

    test('a Japanese cue keeps its content', () {
      expect(word('これはテストです'), 'これはテストです');
    });

    test('blank input yields nothing', () {
      expect(word(''), isEmpty);
      expect(word('   '), isEmpty);
    });

    test('a single short Asian word survives a sentence lookup', () {
      expect(word('猫'), '猫');
      expect(word('犬'), '犬');
    });
  });
}
