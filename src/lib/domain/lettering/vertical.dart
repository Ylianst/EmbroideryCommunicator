/// How characters stand in a column of text, after Unicode's report 50 on
/// vertical text, as far as letters that are sewn need it.
library;

bool _within(int rune, List<(int, int)> ranges) =>
    ranges.any((r) => rune >= r.$1 && rune <= r.$2);

/// Those written upright in a column whatever is beside them: Chinese,
/// Japanese and Korean, and signs and pictures.
const _upright = [
  (0x00A7, 0x00A7), (0x00A9, 0x00A9), (0x00AE, 0x00AE), (0x00B1, 0x00B1), //
  (0x00BC, 0x00BE), (0x00D7, 0x00D7), (0x00F7, 0x00F7), (0x1100, 0x11FF),
  (0x203B, 0x203C), (0x2047, 0x2049), (0x2100, 0x218F), (0x2460, 0x24FF),
  (0x25A0, 0x2767), (0x2776, 0x2793), (0x2B12, 0x2BFF), (0x2E80, 0xA4CF),
  (0xA960, 0xA97F), (0xAC00, 0xD7FF), (0xE000, 0xFAFF), (0xFE10, 0xFE1F),
  (0xFE30, 0xFE6F), (0xFF01, 0xFF60), (0xFFE0, 0xFFE7), (0x1B000, 0x1B2FF),
  (0x1F000, 0x1FAFF), (0x20000, 0x3FFFF),
];

/// Those that go along the line, and so are turned with it: brackets and long
/// strokes. A font for Japanese has shapes of its own for most.
const _turned = [
  (0x0028, 0x0029), (0x005B, 0x005B), (0x005D, 0x005D), (0x007B, 0x007D), //
  (0x2012, 0x2015), (0x2025, 0x2026), (0x3008, 0x3011), (0x3014, 0x301C),
  (0x3030, 0x3030), (0x30A0, 0x30A0), (0x30FC, 0x30FC), (0xFF08, 0xFF09),
  (0xFF0D, 0xFF0D), (0xFF1A, 0xFF1E), (0xFF3B, 0xFF3B), (0xFF3D, 0xFF3D),
  (0xFF5B, 0xFF60),
];

/// Whether [rune] is written upright in a column among letters on their side.
bool standsUpright(int rune) => _within(rune, _upright);

/// Whether [rune] is turned in a column of upright letters, if its font has no
/// other shape for that.
bool turnsInColumns(int rune) => _within(rune, _turned);

/// Those no line begins with, and those none ends with.
const _notFirst =
    '、。，．・：；？！ー”’）〕］｝〉》」』】々ゝゞヽヾ'
    'ぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮヵヶ,.:;?!)]}…‥';
const _notLast = '“‘（〔［｛〈《「『【([{';

/// Whether a line may end between [before] and [after], neither being a space:
/// between words there is one, but Chinese and Japanese are written without.
bool mayBreakBetween(String before, String after) {
  if (_notFirst.contains(after) || _notLast.contains(before)) return false;
  bool free(String c) {
    final rune = c.runes.first;
    // Korean has spaces.
    return standsUpright(rune) && !(rune >= 0xAC00 && rune <= 0xD7FF);
  }

  return before == '-' || free(before) || free(after);
}
