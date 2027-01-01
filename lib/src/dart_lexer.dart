/// A small lexer that finds every string literal in Dart source.
///
/// It understands what matters for finding asset paths: comments, raw,
/// multi-line and escaped strings, interpolation (however deeply nested),
/// adjacent strings and `+` concatenation. It is deliberately not a parser:
/// it has no opinion about the rest of the language, so it keeps working on
/// syntax that is newer than this package.
library;

/// The kind of a [DartToken].
enum DartTokenKind {
  /// An identifier or keyword.
  identifier,

  /// A single character of punctuation, or a number.
  symbol,

  /// A string literal.
  string,
}

/// A piece of a string literal.
sealed class StringPart {
  const StringPart();
}

/// Text that is known from the source.
class TextPart extends StringPart {
  /// Creates a part.
  const TextPart(this.text);

  /// The text, with escapes decoded.
  final String text;
}

/// A value that is inserted into a string.
class ValuePart extends StringPart {
  /// Creates a part.
  const ValuePart([this.name, this.qualifier]);

  /// Creates a part for the value of the expression [tokens].
  factory ValuePart.of(List<DartToken> tokens) {
    for (var i = 0; i < tokens.length; i++) {
      final isExpected = i.isEven
          ? tokens[i].isIdentifier
          : tokens[i].isSymbol('.');
      if (!isExpected) return const ValuePart();
    }
    return switch (tokens.length) {
      final n when n.isEven => const ValuePart(),
      1 => ValuePart(tokens.single.text),
      final n => ValuePart(tokens[n - 1].text, tokens[n - 3].text),
    };
  }

  /// The variable that is read: `c` for `$c` as well as for `${a.b.c}`. Null
  /// for any other expression.
  final String? name;

  /// What [name] is a member of: `b` in `${a.b.c}`.
  final String? qualifier;
}

/// A token of Dart source.
class DartToken {
  /// Creates a token.
  const DartToken(this.kind, this.text, this.offset, [this.parts = const []]);

  /// What sort of token this is.
  final DartTokenKind kind;

  /// The source text of an identifier or symbol. Empty for strings.
  final String text;

  /// Where the token starts in the source.
  final int offset;

  /// The pieces of a string literal. Empty for other tokens.
  final List<StringPart> parts;

  /// Whether this token is a string literal.
  bool get isString => kind == DartTokenKind.string;

  /// Whether this token is an identifier.
  bool get isIdentifier => kind == DartTokenKind.identifier;

  /// Whether this token is the symbol [symbol].
  bool isSymbol(String symbol) =>
      kind == DartTokenKind.symbol && text == symbol;
}

/// The result of lexing one file.
class DartTokens {
  /// Creates a result.
  const DartTokens(this.sequences, {required this.isComplete});

  /// The top-level code first, then the code of each interpolation.
  final List<List<DartToken>> sequences;

  /// False if a string, comment or interpolation never ends, which means that
  /// the file is not valid Dart and that its contents cannot be trusted.
  final bool isComplete;
}

/// Splits [source] into tokens.
DartTokens tokenizeDart(String source) => _DartLexer(source).run();

const _tab = 0x09;
const _newline = 0x0A;
const _return = 0x0D;
const _space = 0x20;
const _doubleQuote = 0x22;
const _dollar = 0x24;
const _singleQuote = 0x27;
const _star = 0x2A;
const _slash = 0x2F;
const _backslash = 0x5C;
const _openBrace = 0x7B;
const _closeBrace = 0x7D;

bool _isIdentifierStart(int c) =>
    (c >= 0x41 && c <= 0x5A) ||
    (c >= 0x61 && c <= 0x7A) ||
    c == 0x5F ||
    c == _dollar;

bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

class _DartLexer {
  _DartLexer(this._source);

  final String _source;
  final List<List<DartToken>> _sequences = [];
  int _position = 0;
  bool _complete = true;

  int _peek([int ahead = 0]) {
    final index = _position + ahead;
    return index < _source.length ? _source.codeUnitAt(index) : -1;
  }

  DartTokens run() {
    _code(nested: false);
    return DartTokens(_sequences, isComplete: _complete);
  }

  void _code({required bool nested}) {
    final tokens = <DartToken>[];
    _sequences.add(tokens);
    var depth = 0;
    while (_position < _source.length) {
      final c = _peek();
      if (c == _space || c == _newline || c == _tab || c == _return) {
        _position++;
      } else if (c == _slash && _peek(1) == _slash) {
        final end = _source.indexOf('\n', _position);
        _position = end < 0 ? _source.length : end;
      } else if (c == _slash && _peek(1) == _star) {
        _blockComment();
      } else if (c == _singleQuote || c == _doubleQuote) {
        tokens.add(_string(_position, raw: false));
      } else if (c == 0x72 /* r */ &&
          (_peek(1) == _singleQuote || _peek(1) == _doubleQuote)) {
        final start = _position++;
        tokens.add(_string(start, raw: true));
      } else if (_isIdentifierStart(c)) {
        final start = _position;
        tokens.add(
          DartToken(DartTokenKind.identifier, _identifier(dollar: true), start),
        );
      } else if (_isDigit(c)) {
        final start = _position;
        while (_isDigit(_peek()) || _isIdentifierStart(_peek())) {
          _position++;
        }
        tokens.add(
          DartToken(
            DartTokenKind.symbol,
            _source.substring(start, _position),
            start,
          ),
        );
      } else {
        if (c == _openBrace) depth++;
        if (c == _closeBrace) {
          if (nested && depth == 0) {
            _position++;
            return;
          }
          depth--;
        }
        tokens.add(
          DartToken(DartTokenKind.symbol, _source[_position], _position),
        );
        _position++;
      }
    }
    if (nested) _complete = false;
  }

  String _identifier({required bool dollar}) {
    final start = _position;
    while (_position < _source.length) {
      final c = _peek();
      if (!_isIdentifierStart(c) && !_isDigit(c)) break;
      if (c == _dollar && !dollar) break;
      _position++;
    }
    return _source.substring(start, _position);
  }

  void _blockComment() {
    var depth = 0;
    while (_position < _source.length) {
      if (_peek() == _slash && _peek(1) == _star) {
        depth++;
        _position += 2;
      } else if (_peek() == _star && _peek(1) == _slash) {
        depth--;
        _position += 2;
        if (depth == 0) return;
      } else {
        _position++;
      }
    }
    _complete = false;
  }

  DartToken _string(int start, {required bool raw}) {
    final quote = _peek();
    final isMultiline = _peek(1) == quote && _peek(2) == quote;
    _position += isMultiline ? 3 : 1;

    final parts = <StringPart>[];
    final text = StringBuffer();
    void endText() {
      if (text.isNotEmpty) parts.add(TextPart(text.toString()));
      text.clear();
    }

    while (true) {
      if (_position >= _source.length) {
        _complete = false;
        break;
      }
      final c = _peek();
      if (c == quote) {
        if (!isMultiline) {
          _position++;
          break;
        }
        if (_peek(1) == quote && _peek(2) == quote) {
          _position += 3;
          break;
        }
      }
      if (c == _newline && !isMultiline) {
        _complete = false;
        break;
      }
      if (!raw && c == _backslash) {
        _position++;
        _escape(text);
      } else if (!raw && c == _dollar && _peek(1) == _openBrace) {
        _position += 2;
        endText();
        final sequence = _sequences.length;
        _code(nested: true);
        parts.add(ValuePart.of(_sequences[sequence]));
      } else if (!raw &&
          c == _dollar &&
          _isIdentifierStart(_peek(1)) &&
          _peek(1) != _dollar) {
        final start = ++_position;
        endText();
        final name = _identifier(dollar: false);
        _sequences.add([DartToken(DartTokenKind.identifier, name, start)]);
        parts.add(ValuePart(name));
      } else {
        text.writeCharCode(c);
        _position++;
      }
    }
    endText();
    return DartToken(DartTokenKind.string, '', start, parts);
  }

  void _escape(StringBuffer text) {
    if (_position >= _source.length) return;
    final c = _source[_position++];
    switch (c) {
      case 'n':
        text.write('\n');
      case 't':
        text.write('\t');
      case 'r':
        text.write('\r');
      case 'b' || 'f' || 'v':
        text.write(' ');
      case 'x':
        _hex(text, 2);
      case 'u' when _peek() == _openBrace:
        final end = _source.indexOf('}', _position);
        if (end < 0) return;
        _writeCodePoint(text, _source.substring(_position + 1, end));
        _position = end + 1;
      case 'u':
        _hex(text, 4);
      default:
        text.write(c);
    }
  }

  void _hex(StringBuffer text, int length) {
    final end = _position + length;
    if (end > _source.length) return;
    _writeCodePoint(text, _source.substring(_position, end));
    _position = end;
  }

  void _writeCodePoint(StringBuffer text, String hex) {
    final value = int.tryParse(hex, radix: 16);
    if (value != null && value <= 0x10FFFF) text.writeCharCode(value);
  }
}
