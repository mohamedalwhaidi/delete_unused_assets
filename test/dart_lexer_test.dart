import 'package:delete_un_used_assets/src/dart_lexer.dart';
import 'package:test/test.dart';

/// Every string in [source], with `*` for interpolated values.
List<String> strings(String source) => [
  for (final sequence in tokenizeDart(source).sequences)
    for (final token in sequence)
      if (token.isString)
        token.parts.map((part) => part is TextPart ? part.text : '*').join(),
];

void main() {
  test('finds simple, raw and multi-line strings', () {
    expect(
      strings('''f('a', "b", r'c\$d', \'\'\'e
f\'\'\', """g"h""");'''),
      ['a', 'b', r'c$d', 'e\nf', 'g"h'],
    );
  });

  test('decodes escapes', () {
    expect(strings(r"'a\'b' '\x41' '\u0042' '\u{43}' '\$d' '\\'"), [
      "a'b",
      'A',
      'B',
      'C',
      r'$d',
      r'\',
    ]);
  });

  test('ignores comments', () {
    expect(
      strings('''
// 'a'
/// 'b'
/* 'c' /* 'd' */ 'e' */
x = 'f'; // 'g'
'''),
      ['f'],
    );
  });

  test('does not take a comment marker in a string for a comment', () {
    expect(strings("f('http://a', '/*', 'b');"), ['http://a', '/*', 'b']);
  });

  test('replaces interpolation', () {
    expect(strings(r"'a/$b/${c.d}.png'"), ['a/*/*.png']);
    expect(strings(r"'$a.b'"), ['*.b']);
  });

  test('finds strings inside of interpolation', () {
    expect(strings(r"'x${a ? 'b' : '${c['d']}'}y'"), ['x*y', 'b', '*', 'd']);
  });

  test('handles braces inside of interpolation', () {
    expect(strings(r"'${() { return {'a': 1}; }()}' 'b'"), ['*', 'b', 'a']);
  });

  test('reports source that never ends', () {
    expect(tokenizeDart("'a").isComplete, isFalse);
    expect(tokenizeDart("'a\n'").isComplete, isFalse);
    expect(tokenizeDart('/* a').isComplete, isFalse);
    expect(tokenizeDart(r"'${a").isComplete, isFalse);
    expect(tokenizeDart("'''a''").isComplete, isFalse);
    expect(tokenizeDart("'a';").isComplete, isTrue);
  });
}
