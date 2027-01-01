import 'dart_lexer.dart';

/// A string literal, joined with everything it is concatenated to.
class DartLiteral {
  /// Creates a literal.
  const DartLiteral(
    this.offset,
    this.parts, {
    required this.isTransformed,
    required this.isKey,
    required this.variable,
    required this.isConstant,
    required this.operands,
  });

  /// Where the literal starts in the source.
  final int offset;

  /// The pieces of the string.
  final List<StringPart> parts;

  /// Whether the string is changed right away, as in `'...'.replaceAll(...)`.
  final bool isTransformed;

  /// Whether the string is a map key, as in `json['assets']`.
  final bool isKey;

  /// The name in `name = '...';` and `name => '...';`, if this is all there is
  /// to the value.
  final String? variable;

  /// Whether [variable] is declared right there as `const` or `static`.
  final bool isConstant;

  /// The variables that are added with `+`.
  final List<ValuePart> operands;

  /// The string as it can be shown to people.
  String get source {
    final text = [
      for (final part in parts)
        switch (part) {
          TextPart(:final text) => text,
          ValuePart(:final name?) => '\$$name',
          ValuePart() => r'$…',
        },
    ].join().trim();
    return text.length > 60 ? '${text.substring(0, 59)}…' : text;
  }
}

/// Finds the string literals in [tokens].
Iterable<DartLiteral> literalsIn(List<DartToken> tokens) sync* {
  var i = 0;
  while (i < tokens.length) {
    final first = tokens[i];
    if (!first.isString) {
      i++;
      continue;
    }
    final start = i;
    final parts = [...first.parts];
    final operands = <ValuePart>[];

    // `x + 'a'` and `x += 'a'` start with something else.
    DartToken? before(int n) => start >= n ? tokens[start - n] : null;
    final isAdded = before(1)?.isSymbol('+') ?? false;
    final isAppended =
        (before(1)?.isSymbol('=') ?? false) &&
        (before(2)?.isSymbol('+') ?? false);
    if (isAdded) {
      final operand = _operandBefore(tokens, start - 1);
      final value = ValuePart.of(operand);
      parts.insert(0, value);
      if (value.name != null) operands.add(value);
    } else if (isAppended) {
      parts.insert(0, const ValuePart());
    }

    var isTransformed = false;
    i++;
    while (i < tokens.length) {
      if (tokens[i].isString) {
        parts.addAll(tokens[i].parts);
        i++;
      } else if (tokens[i].isSymbol('+')) {
        final operandStart = i + 1;
        if (operandStart < tokens.length && tokens[operandStart].isString) {
          i = operandStart;
          continue;
        }
        i = _skipOperand(tokens, operandStart);
        final operand = tokens.sublist(operandStart, i);
        final value = ValuePart.of(operand);
        parts.add(value);
        if (value.name != null) operands.add(value);
        // The strings inside the operand are literals of their own.
        yield* literalsIn(operand);
      } else {
        if (tokens[i].isSymbol('.') && i + 1 < tokens.length) {
          isTransformed = tokens[i + 1].text.startsWith('replace');
        }
        break;
      }
    }

    final after = i < tokens.length ? tokens[i] : null;
    final isIndex =
        (before(1)?.isSymbol('[') ?? false) &&
        (after?.isSymbol(']') ?? false) &&
        _endsValue(before(2));
    final isMapKey =
        ((before(1)?.isSymbol('{') ?? false) ||
            (before(1)?.isSymbol(',') ?? false)) &&
        (after?.isSymbol(':') ?? false);
    final (variable, isConstant) = (after?.isSymbol(';') ?? false)
        ? _assignment(tokens, start)
        : (null, false);
    yield DartLiteral(
      first.offset,
      parts,
      isTransformed: isTransformed,
      isKey: isMapKey || isIndex,
      variable: variable,
      isConstant: isConstant,
      operands: operands,
    );
  }
}

/// The name in `name = ` or `name => ` right before the token at [end], and
/// whether it is declared there as `const` or `static`.
(String?, bool) _assignment(List<DartToken> tokens, int end) {
  var i = end - 1;
  if (i > 0 && tokens[i].isSymbol('>')) i--;
  if (i < 1 || !tokens[i].isSymbol('=')) return (null, false);
  final name = tokens[i - 1];
  if (!name.isIdentifier) return (null, false);
  for (var j = i - 2; j >= 0; j--) {
    if (const {'const', 'static'}.contains(tokens[j].text)) {
      return (name.text, true);
    }
    if (const {';', '{', '}', '(', ')', ','}.contains(tokens[j].text)) break;
  }
  return (name.text, false);
}

/// Whether a `[` after [token] is an index and not the start of a list.
bool _endsValue(DartToken? token) =>
    token != null &&
    ((token.isIdentifier && token.text != 'return' && token.text != 'in') ||
        const {')', ']', '?', '!'}.contains(token.text));

/// The `a.b` in `a.b + 'c'`, where the `+` is at [plus]. Empty if it is
/// anything more complicated.
List<DartToken> _operandBefore(List<DartToken> tokens, int plus) {
  var start = plus;
  while (start > 0 && (plus - start).isEven && tokens[start - 1].isIdentifier) {
    start--;
    if (start > 0 && tokens[start - 1].isSymbol('.')) start--;
  }
  final operand = tokens.sublist(start, plus);
  // `a + b + 'c'`, `f(x).b + 'c'` and the like are not just a variable.
  final previous = start > 0 ? tokens[start - 1] : null;
  final isWhole =
      operand.isNotEmpty &&
      operand.first.isIdentifier &&
      (previous == null ||
          const {
            '=',
            '>',
            '(',
            ',',
            ':',
            '?',
            '[',
            '{',
            ';',
          }.contains(previous.text) ||
          previous.text == 'return');
  return isWhole ? operand : const [];
}

/// Skips `name.of[a].thing(b)` or `(a ? b : c)` and returns what follows.
int _skipOperand(List<DartToken> tokens, int start) {
  const open = {'(', '[', '{'};
  const close = {')', ']', '}'};
  var i = start;
  while (i < tokens.length) {
    final token = tokens[i];
    if (open.contains(token.text)) {
      var depth = 0;
      do {
        if (open.contains(tokens[i].text)) depth++;
        if (close.contains(tokens[i].text)) depth--;
        i++;
      } while (depth > 0 && i < tokens.length);
    } else if (token.isIdentifier ||
        token.isSymbol('.') ||
        token.isSymbol('!') ||
        _number.hasMatch(token.text)) {
      i++;
    } else {
      break;
    }
  }
  return i;
}

final _number = RegExp(r'^\d');

/// Replaces constants in strings by their value, where it is certain.
///
/// In `const icons = 'assets/icons';` and `'$icons/home.png'`, the first
/// string says nothing by itself and the second one names a file. This only
/// holds if the constant has one value and is only ever used as part of a
/// string. As there is no type information, that means:
///
/// * The name occurs once as a declaration, and everywhere else inside of a
///   string.
/// * It is used in the file that declares it, or as a member of a class in that
///   file. Anything else, such as `${flag.name}`, may be a different variable.
class StringConstants {
  final Map<String, int> _occurrences = {};
  final Map<String, List<(String file, ValuePart)>> _insertions = {};
  final Map<String, List<(String file, DartLiteral)>> _declarations = {};
  final Map<String, (String file, DartLiteral)?> _values = {};
  final Map<String, Set<String>> _classes = {};
  final Set<String> _sharedFiles = {};

  /// Members that every enum has. They look like local variables in an enum.
  static const _implicit = {'name', 'index'};

  /// Learns about the names in [file], which contains [literals].
  ///
  /// Every file must be added before [resolve] is used.
  void addFile(String file, DartTokens tokens, List<DartLiteral> literals) {
    const declarations = {'class', 'enum', 'extension', 'mixin'};
    final code = tokens.sequences.first;
    for (var i = 0; i < code.length; i++) {
      // Private names are visible in all parts of a library.
      if (code[i].text == 'part') _sharedFiles.add(file);
      if (declarations.contains(code[i].text) && i + 1 < code.length) {
        (_classes[file] ??= {}).add(code[i + 1].text);
      }
    }

    void addInsertion(StringPart part) {
      if (part case ValuePart(:final name?)) {
        (_insertions[_key(file, name)] ??= []).add((file, part));
      }
    }

    for (final sequence in tokens.sequences) {
      for (final token in sequence) {
        if (token.isIdentifier) {
          final key = _key(file, token.text);
          _occurrences[key] = (_occurrences[key] ?? 0) + 1;
        }
        token.parts.forEach(addInsertion);
      }
    }
    for (final literal in literals) {
      if (literal.variable case final name? when literal.isConstant) {
        (_declarations[_key(file, name)] ??= []).add((file, literal));
      }
      literal.operands.forEach(addInsertion);
    }
  }

  String _key(String file, String name) =>
      name.startsWith('_') && !_sharedFiles.contains(file)
      ? '$file $name'
      : name;

  (String file, DartLiteral)? _valueOf(String file, String name) {
    final key = _key(file, name);
    return _values.putIfAbsent(key, () {
      final declarations = _declarations[key];
      final insertions = _insertions[key];
      if (declarations == null || insertions == null) return null;
      if (declarations.length != 1 || _implicit.contains(name)) return null;
      if (_occurrences[key] != insertions.length + 1) return null;
      final (home, _) = declarations.single;
      final isSame = insertions.every((insertion) {
        final (file, part) = insertion;
        return part.qualifier == null
            ? file == home
            : _classes[home]?.contains(part.qualifier) ?? false;
      });
      return isSame ? declarations.single : null;
    });
  }

  /// Whether [literal] is the value of a constant that [resolve] replaces
  /// wherever it is used.
  bool isInlined(String file, DartLiteral literal) {
    final name = literal.variable;
    return name != null &&
        literal.isConstant &&
        identical(_valueOf(file, name)?.$2, literal);
  }

  /// The text of [parts], where null stands for an unknown value.
  List<String?> resolve(String file, List<StringPart> parts) {
    List<String?> expand(
      String file,
      List<StringPart> parts,
      Set<String> visited,
    ) => [
      for (final part in parts)
        ...switch (part) {
          TextPart(:final text) => [text],
          ValuePart(:final name?) when !visited.contains(name) =>
            switch (_valueOf(file, name)) {
              (final file, final literal) => expand(file, literal.parts, {
                ...visited,
                name,
              }),
              null => const [null],
            },
          ValuePart() => const [null],
        },
    ];

    return expand(file, parts, const {});
  }
}
